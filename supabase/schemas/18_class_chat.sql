-- Class chat: teacher announcements and a class discussion. Everyone reads and writes through server functions only.
-- Who may read: approved students of the class, its staff, the school's admins and system admins.
-- Who may post an announcement or moderate: class staff, school admin, system admin. Students post discussion messages unless muted.
create table public.class_messages (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  class_id uuid not null references public.classes(id) on delete cascade,
  author_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('announcement', 'discussion')),
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now(),
  hidden_at timestamptz, hidden_by uuid references auth.users(id), hidden_reason text
);
create index class_messages_class_idx on public.class_messages (class_id, created_at desc);
create table public.class_mutes (
  class_id uuid not null references public.classes(id) on delete cascade,
  student_id uuid not null references auth.users(id) on delete cascade,
  org_id uuid not null references public.organizations(id) on delete cascade,
  muted_by uuid references auth.users(id), reason text not null, created_at timestamptz not null default now(),
  primary key (class_id, student_id)
);
alter table public.class_messages enable row level security; alter table public.class_mutes enable row level security;
revoke all on public.class_messages, public.class_mutes from public, anon, authenticated;

create function private.can_moderate(p_actor uuid, p_class uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.class_staff cs where cs.class_id = p_class and cs.user_id = p_actor)
    or private.can_certify(p_actor, p_class) $$;
create function private.can_chat(p_actor uuid, p_class uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.can_moderate(p_actor, p_class)
    or exists (select 1 from public.enrollments e where e.class_id = p_class and e.student_id = p_actor and e.status = 'approved') $$;

create function public.rpc_post_message(p_actor uuid, p_class uuid, p_kind text, p_body text) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare c public.classes; v_id uuid; v_mod boolean;
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_chat(p_actor, p_class) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_kind not in ('announcement', 'discussion') then raise exception 'bad kind' using errcode = '22023'; end if;
  if char_length(btrim(coalesce(p_body, ''))) not between 1 and 2000 then raise exception 'message must be 1 to 2000 characters' using errcode = '22023'; end if;
  v_mod := private.can_moderate(p_actor, p_class);
  if p_kind = 'announcement' and not v_mod then raise exception 'only staff post announcements' using errcode = '42501'; end if;
  if exists (select 1 from public.class_mutes m where m.class_id = p_class and m.student_id = p_actor) and not v_mod then
    raise exception 'muted' using errcode = '42501'; end if;
  if (select count(*) from public.class_messages m where m.class_id = p_class and m.author_id = p_actor and m.created_at > now() - interval '1 minute') >= 10 then
    raise exception 'slow_down' using errcode = '53400'; end if;
  insert into public.class_messages (org_id, class_id, author_id, kind, body) values (c.org_id, p_class, p_actor, p_kind, btrim(p_body)) returning id into v_id;
  return v_id;
end $$;

-- Newest first. Hidden messages lose their text for everyone except moderators. Students see other students as first name and last initial.
create function public.rpc_class_messages(p_actor uuid, p_class uuid, p_before timestamptz default null, p_limit int default 50) returns table (
  id uuid, author_id uuid, author_name text, author_is_staff boolean, kind text, body text, created_at timestamptz, hidden boolean, hidden_reason text, can_hide boolean)
language sql stable security invoker set search_path = '' as $$
  with me as (select private.can_moderate(p_actor, p_class) as mod)
  select m.id, m.author_id,
    case when (select mod from me) or staff.is_staff or m.author_id = p_actor then p.full_name
         else split_part(p.full_name, ' ', 1) || case when position(' ' in p.full_name) > 0 then ' ' || left(regexp_replace(p.full_name, '^.* ', ''), 1) || '.' else '' end end,
    staff.is_staff, m.kind,
    case when m.hidden_at is not null and not (select mod from me) then null else m.body end,
    m.created_at, m.hidden_at is not null, case when (select mod from me) then m.hidden_reason end, (select mod from me)
  from public.class_messages m join public.profiles p on p.id = m.author_id
  cross join lateral (select exists (select 1 from public.class_staff cs where cs.class_id = m.class_id and cs.user_id = m.author_id) as is_staff) staff
  where m.class_id = p_class and private.can_chat(p_actor, p_class) and (p_before is null or m.created_at < p_before)
  order by m.created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 100) $$;

create function public.rpc_hide_message(p_actor uuid, p_message uuid, p_reason text) returns void
language plpgsql security invoker set search_path = '' as $$
declare m public.class_messages;
begin
  select * into m from public.class_messages where id = p_message for update;
  if not found or not private.can_moderate(p_actor, m.class_id) then raise exception 'not allowed' using errcode = '42501'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'a reason is required' using errcode = '22023'; end if;
  if m.hidden_at is not null then return; end if;
  update public.class_messages set hidden_at = now(), hidden_by = p_actor, hidden_reason = btrim(p_reason) where id = p_message;
  perform private.write_audit(m.org_id, p_actor, 'chat.message_hidden', 'class_message', p_message::text, null, jsonb_build_object('class', m.class_id, 'author', m.author_id), btrim(p_reason), 'chat');
end $$;

create function public.rpc_mute_student(p_actor uuid, p_class uuid, p_student uuid, p_reason text) returns void
language plpgsql security invoker set search_path = '' as $$
declare c public.classes;
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_moderate(p_actor, p_class) then raise exception 'not allowed' using errcode = '42501'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'a reason is required' using errcode = '22023'; end if;
  if private.can_moderate(p_student, p_class) then raise exception 'staff cannot be muted' using errcode = '22023'; end if;
  if not exists (select 1 from public.enrollments e where e.class_id = p_class and e.student_id = p_student) then raise exception 'not a student of this class' using errcode = '22023'; end if;
  insert into public.class_mutes (class_id, student_id, org_id, muted_by, reason) values (p_class, p_student, c.org_id, p_actor, btrim(p_reason))
    on conflict (class_id, student_id) do update set muted_by = p_actor, reason = btrim(p_reason), created_at = now();
  perform private.write_audit(c.org_id, p_actor, 'chat.student_muted', 'student', p_student::text, null, jsonb_build_object('class', p_class), btrim(p_reason), 'chat');
end $$;

create function public.rpc_unmute_student(p_actor uuid, p_class uuid, p_student uuid) returns void
language plpgsql security invoker set search_path = '' as $$
declare c public.classes;
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_moderate(p_actor, p_class) then raise exception 'not allowed' using errcode = '42501'; end if;
  delete from public.class_mutes where class_id = p_class and student_id = p_student;
  if found then
    perform private.write_audit(c.org_id, p_actor, 'chat.student_unmuted', 'student', p_student::text, null, jsonb_build_object('class', p_class), null, 'chat'); end if;
end $$;

-- Who is muted, for the moderator's screen.
create function public.rpc_class_mutes(p_actor uuid, p_class uuid) returns table (student_id uuid, student_name text, reason text)
language sql stable security invoker set search_path = '' as $$
  select m.student_id, p.full_name, m.reason from public.class_mutes m join public.profiles p on p.id = m.student_id
  where m.class_id = p_class and private.can_moderate(p_actor, p_class) order by p.full_name $$;

-- Classes this person can chat in, with the number of messages in the last 7 days.
create function public.rpc_my_chat_classes(p_actor uuid) returns table (class_id uuid, class_name text, recent int, can_moderate boolean)
language sql stable security invoker set search_path = '' as $$
  select c.id, c.name, (select count(*)::int from public.class_messages m where m.class_id = c.id and m.hidden_at is null and m.created_at > now() - interval '7 days'),
    private.can_moderate(p_actor, c.id)
  from public.classes c where private.can_chat(p_actor, c.id)
    and (exists (select 1 from public.class_staff cs where cs.class_id = c.id and cs.user_id = p_actor)
      or exists (select 1 from public.enrollments e where e.class_id = c.id and e.student_id = p_actor and e.status = 'approved'))
  order by c.name $$;

-- People to nudge when something is posted: approved students and staff of the class, except the author.
create function public.rpc_class_audience(p_actor uuid, p_class uuid) returns setof uuid
language sql stable security invoker set search_path = '' as $$
  select u from (select e.student_id u from public.enrollments e where e.class_id = p_class and e.status = 'approved'
                 union select cs.user_id from public.class_staff cs where cs.class_id = p_class) a
  where u <> p_actor and private.can_chat(p_actor, p_class) $$;

do $$ declare f text; begin
  foreach f in array array['private.can_moderate(uuid, uuid)', 'private.can_chat(uuid, uuid)', 'public.rpc_post_message(uuid, uuid, text, text)',
    'public.rpc_class_messages(uuid, uuid, timestamptz, int)', 'public.rpc_hide_message(uuid, uuid, text)', 'public.rpc_mute_student(uuid, uuid, uuid, text)',
    'public.rpc_unmute_student(uuid, uuid, uuid)', 'public.rpc_class_mutes(uuid, uuid)', 'public.rpc_my_chat_classes(uuid)', 'public.rpc_class_audience(uuid, uuid)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
