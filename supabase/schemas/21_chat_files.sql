-- Chat file attachments. The bytes live in a private Storage bucket that only the server (service role) can touch; this schema holds the
-- metadata and decides who may open a file. A file opens only for people who may read that class chat, and not once its message is hidden
-- (moderators still can). Type and size are checked here as well as in the app: pictures and PDFs only, 4 MB at most.
do $$ begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets (id, name, public) values ('chat-files', 'chat-files', false) on conflict (id) do nothing;
  end if;
end $$;

create table public.class_files (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  class_id uuid not null references public.classes(id) on delete cascade,
  uploader_id uuid not null references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 120),
  mime text not null check (mime in ('image/png', 'image/jpeg', 'image/webp', 'application/pdf')),
  size_bytes int not null check (size_bytes between 1 and 4194304),
  path text not null unique,
  created_at timestamptz not null default now()
);
create index class_files_class_idx on public.class_files (class_id);
alter table public.class_files enable row level security;
revoke all on public.class_files from public, anon, authenticated;
alter table public.class_messages add column attachment_id uuid references public.class_files(id) on delete set null;
create unique index class_messages_attachment_uniq on public.class_messages (attachment_id) where attachment_id is not null;

-- Step 1: after the server has stored the bytes, register them. Nothing is visible to anyone until a message carries the file.
create function public.rpc_register_file(p_actor uuid, p_class uuid, p_name text, p_mime text, p_size int, p_path text) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare c public.classes; v_id uuid; v_mod boolean;
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_chat(p_actor, p_class) then raise exception 'not allowed' using errcode = '42501'; end if;
  v_mod := private.can_moderate(p_actor, p_class);
  if exists (select 1 from public.class_mutes m where m.class_id = p_class and m.student_id = p_actor) and not v_mod then raise exception 'muted' using errcode = '42501'; end if;
  if p_path is null or p_path !~ ('^' || c.org_id::text || '/' || p_class::text || '/[0-9a-f-]{36}\.(png|jpg|webp|pdf)$') then raise exception 'bad path' using errcode = '22023'; end if;
  if (select count(*) from public.class_files f where f.uploader_id = p_actor and f.created_at > now() - interval '1 hour') >= 10 then raise exception 'slow_down' using errcode = '53400'; end if;
  insert into public.class_files (org_id, class_id, uploader_id, name, mime, size_bytes, path) values (c.org_id, p_class, p_actor, left(btrim(p_name), 120), p_mime, p_size, p_path) returning id into v_id;
  return v_id;
end $$;

-- Step 2: post a message, optionally carrying one registered file. Replaces the 4-argument version; old calls still work.
drop function public.rpc_post_message(uuid, uuid, text, text);
create function public.rpc_post_message(p_actor uuid, p_class uuid, p_kind text, p_body text, p_file uuid default null) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare c public.classes; v_id uuid; v_mod boolean; v_body text := btrim(coalesce(p_body, ''));
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_chat(p_actor, p_class) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_kind not in ('announcement', 'discussion') then raise exception 'bad kind' using errcode = '22023'; end if;
  if p_file is not null and v_body = '' then v_body := 'Shared a file'; end if;
  if char_length(v_body) not between 1 and 2000 then raise exception 'message must be 1 to 2000 characters' using errcode = '22023'; end if;
  v_mod := private.can_moderate(p_actor, p_class);
  if p_kind = 'announcement' and not v_mod then raise exception 'only staff post announcements' using errcode = '42501'; end if;
  if exists (select 1 from public.class_mutes m where m.class_id = p_class and m.student_id = p_actor) and not v_mod then raise exception 'muted' using errcode = '42501'; end if;
  if (select count(*) from public.class_messages m where m.class_id = p_class and m.author_id = p_actor and m.created_at > now() - interval '1 minute') >= 10 then
    raise exception 'slow_down' using errcode = '53400'; end if;
  if p_file is not null and not exists (select 1 from public.class_files f where f.id = p_file and f.class_id = p_class and f.uploader_id = p_actor
      and not exists (select 1 from public.class_messages x where x.attachment_id = f.id)) then
    raise exception 'file not available' using errcode = '22023'; end if;
  insert into public.class_messages (org_id, class_id, author_id, kind, body, attachment_id) values (c.org_id, p_class, p_actor, p_kind, v_body, p_file) returning id into v_id;
  return v_id;
end $$;

-- The files for a page of messages. Hidden messages show their file to moderators only.
create function public.rpc_class_message_files(p_actor uuid, p_class uuid, p_ids uuid[]) returns table (message_id uuid, file_id uuid, name text, mime text, size_bytes int)
language sql stable security invoker set search_path = '' as $$
  select m.id, f.id, f.name, f.mime, f.size_bytes
  from public.class_messages m join public.class_files f on f.id = m.attachment_id
  where m.class_id = p_class and m.id = any (p_ids) and private.can_chat(p_actor, p_class)
    and (m.hidden_at is null or private.can_moderate(p_actor, p_class)) $$;

-- Where to fetch the bytes from. Null when this person may not open the file.
create function public.rpc_file_for_download(p_actor uuid, p_file uuid) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object('path', f.path, 'name', f.name, 'mime', f.mime)
  from public.class_files f left join public.class_messages m on m.attachment_id = f.id
  where f.id = p_file and private.can_chat(p_actor, f.class_id)
    and ((m.id is not null and (m.hidden_at is null or private.can_moderate(p_actor, f.class_id))) or (m.id is null and f.uploader_id = p_actor)) $$;

-- Housekeeping: files that never got a message (the sender changed their mind or the post failed).
create function public.rpc_orphan_files(p_limit int default 200) returns table (id uuid, path text)
language sql stable security invoker set search_path = '' as $$
  select f.id, f.path from public.class_files f
  where f.created_at < now() - interval '1 day' and not exists (select 1 from public.class_messages m where m.attachment_id = f.id)
  order by f.created_at limit least(greatest(coalesce(p_limit, 200), 1), 500) $$;
create function public.rpc_forget_file(p_id uuid) returns void
language sql security invoker set search_path = '' as $$
  delete from public.class_files f where f.id = p_id and not exists (select 1 from public.class_messages m where m.attachment_id = f.id) $$;

do $$ declare f text; begin
  foreach f in array array['public.rpc_register_file(uuid, uuid, text, text, int, text)', 'public.rpc_post_message(uuid, uuid, text, text, uuid)',
    'public.rpc_class_message_files(uuid, uuid, uuid[])', 'public.rpc_file_for_download(uuid, uuid)', 'public.rpc_orphan_files(int)', 'public.rpc_forget_file(uuid)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
