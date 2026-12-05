-- Virus scanning of chat files. When scanning is switched on, a new file starts as 'pending' and nobody can open it (not even the uploader)
-- until a scan says 'clean'. 'infected' files are never served and their bytes are deleted by the app. A file the scanner cannot
-- judge after many tries becomes 'error' and stays blocked. With scanning off, files are 'skipped' and behave exactly as before.
alter table public.class_files
  add column scan_state text not null default 'skipped' check (scan_state in ('skipped', 'pending', 'clean', 'infected', 'error')),
  add column scan_ref text check (char_length(scan_ref) <= 200),
  add column scan_attempts int not null default 0,
  add column scan_next_at timestamptz,
  add column scanned_at timestamptz;
create index class_files_scan_idx on public.class_files (created_at) where scan_state = 'pending';

drop function public.rpc_register_file(uuid, uuid, text, text, int, text);
create function public.rpc_register_file(p_actor uuid, p_class uuid, p_name text, p_mime text, p_size int, p_path text, p_scan boolean default false) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare c public.classes; v_id uuid; v_mod boolean;
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_chat(p_actor, p_class) then raise exception 'not allowed' using errcode = '42501'; end if;
  v_mod := private.can_moderate(p_actor, p_class);
  if exists (select 1 from public.class_mutes m where m.class_id = p_class and m.student_id = p_actor) and not v_mod then raise exception 'muted' using errcode = '42501'; end if;
  if p_path is null or p_path !~ ('^' || c.org_id::text || '/' || p_class::text || '/[0-9a-f-]{36}\.(png|jpg|webp|pdf)$') then raise exception 'bad path' using errcode = '22023'; end if;
  if (select count(*) from public.class_files f where f.uploader_id = p_actor and f.created_at > now() - interval '1 hour') >= 10 then raise exception 'slow_down' using errcode = '53400'; end if;
  insert into public.class_files (org_id, class_id, uploader_id, name, mime, size_bytes, path, scan_state)
  values (c.org_id, p_class, p_actor, left(btrim(p_name), 120), p_mime, p_size, p_path, case when p_scan then 'pending' else 'skipped' end) returning id into v_id;
  return v_id;
end $$;

-- Only scanned-clean (or never-scanned) files can be opened.
create or replace function public.rpc_file_for_download(p_actor uuid, p_file uuid) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object('path', f.path, 'name', f.name, 'mime', f.mime)
  from public.class_files f left join public.class_messages m on m.attachment_id = f.id
  where f.id = p_file and f.scan_state in ('skipped', 'clean') and private.can_chat(p_actor, f.class_id)
    and ((m.id is not null and (m.hidden_at is null or private.can_moderate(p_actor, f.class_id))) or (m.id is null and f.uploader_id = p_actor)) $$;

-- The list now says what the scan found, so the page can show "checking" or "removed" instead of a dead link.
drop function public.rpc_class_message_files(uuid, uuid, uuid[]);
create function public.rpc_class_message_files(p_actor uuid, p_class uuid, p_ids uuid[]) returns table (message_id uuid, file_id uuid, name text, mime text, size_bytes int, scan_state text)
language sql stable security invoker set search_path = '' as $$
  select m.id, f.id, f.name, f.mime, f.size_bytes, f.scan_state
  from public.class_messages m join public.class_files f on f.id = m.attachment_id
  where m.class_id = p_class and m.id = any (p_ids) and private.can_chat(p_actor, p_class)
    and (m.hidden_at is null or private.can_moderate(p_actor, p_class)) $$;

-- Scanner work list: pending files that are due.
create function public.rpc_files_to_scan(p_limit int default 3) returns table (id uuid, path text, name text, scan_ref text, scan_attempts int)
language sql stable security invoker set search_path = '' as $$
  select f.id, f.path, f.name, f.scan_ref, f.scan_attempts from public.class_files f
  where f.scan_state = 'pending' and (f.scan_next_at is null or f.scan_next_at <= clock_timestamp())
  order by f.created_at limit least(greatest(coalesce(p_limit, 3), 1), 20) $$;

create function public.rpc_file_scan_ref(p_id uuid, p_ref text) returns void
language sql security invoker set search_path = '' as $$
  update public.class_files set scan_ref = left(p_ref, 200) where id = p_id and scan_state = 'pending' $$;

-- One verdict per scan step. clean / infected end the scan. wait: the scanner is still working (check again soon).
-- retry: the scanner or the network failed (back off). Too many waits or retries end as 'error', which stays blocked.
create function public.rpc_file_scan_result(p_id uuid, p_verdict text, p_detail text default null) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare f public.class_files; n int; lim int;
begin
  if p_verdict not in ('clean', 'infected', 'wait', 'retry') then raise exception 'bad verdict' using errcode = '22023'; end if;
  select * into f from public.class_files where id = p_id for update;
  if not found or f.scan_state <> 'pending' then return null; end if;
  if p_verdict = 'clean' then
    update public.class_files set scan_state = 'clean', scanned_at = clock_timestamp() where id = p_id;
    return jsonb_build_object('state', 'clean');
  elsif p_verdict = 'infected' then
    update public.class_files set scan_state = 'infected', scanned_at = clock_timestamp() where id = p_id;
    perform private.write_audit(f.org_id, null, 'file.infected', 'class_file', p_id::text, null,
      jsonb_build_object('name', f.name, 'mime', f.mime, 'uploader', f.uploader_id, 'class', f.class_id), left(p_detail, 200), 'scanner');
    return jsonb_build_object('state', 'infected', 'path', f.path, 'uploader_id', f.uploader_id, 'org_id', f.org_id, 'class_id', f.class_id, 'name', f.name);
  end if;
  n := f.scan_attempts + 1;
  lim := case when p_verdict = 'wait' then 40 else 12 end;
  if n >= lim then
    update public.class_files set scan_state = 'error', scan_attempts = n, scanned_at = clock_timestamp() where id = p_id;
    perform private.write_audit(f.org_id, null, 'file.scan_failed', 'class_file', p_id::text, null, jsonb_build_object('name', f.name, 'attempts', n), left(p_detail, 200), 'scanner');
    return jsonb_build_object('state', 'error');
  end if;
  update public.class_files set scan_attempts = n,
    scan_next_at = clock_timestamp() + make_interval(secs => case when p_verdict = 'wait' then 30 else least(3600, 60 * 2 ^ n) end) where id = p_id;
  return jsonb_build_object('state', 'pending');
end $$;

do $$ declare f text; begin
  foreach f in array array['public.rpc_register_file(uuid, uuid, text, text, int, text, boolean)', 'public.rpc_file_for_download(uuid, uuid)',
    'public.rpc_class_message_files(uuid, uuid, uuid[])', 'public.rpc_files_to_scan(int)', 'public.rpc_file_scan_ref(uuid, text)', 'public.rpc_file_scan_result(uuid, text, text)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
