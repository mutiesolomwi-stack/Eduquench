-- Private messages between one student and the staff of a class. A thread is (class, student): the student writes to the class
-- teachers and any staff member can reply. School admins and system admins can read threads too (safeguarding for under-18s),
-- and the screens say so. Nobody else can read them, including other students.
create table public.class_dms (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  class_id uuid not null references public.classes(id) on delete cascade,
  student_id uuid not null references auth.users(id) on delete cascade,
  author_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default clock_timestamp()
);
create index class_dms_thread_idx on public.class_dms (class_id, student_id, created_at desc);
create table public.class_dm_reads (
  class_id uuid not null references public.classes(id) on delete cascade,
  student_id uuid not null references auth.users(id) on delete cascade,
  reader_id uuid not null references auth.users(id) on delete cascade,
  read_at timestamptz not null default clock_timestamp(),
  primary key (class_id, student_id, reader_id)
);
alter table public.class_dms enable row level security; alter table public.class_dm_reads enable row level security;
revoke all on public.class_dms, public.class_dm_reads from public, anon, authenticated;

-- May this person see the thread of this student in this class?
create function private.can_dm(p_actor uuid, p_class uuid, p_student uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.can_moderate(p_actor, p_class)
    or (p_actor = p_student and exists (select 1 from public.enrollments e where e.class_id = p_class and e.student_id = p_student and e.status = 'approved')) $$;

create function public.rpc_dm_send(p_actor uuid, p_class uuid, p_student uuid, p_body text) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare c public.classes; v_id uuid;
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_dm(p_actor, p_class, p_student) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not exists (select 1 from public.enrollments e where e.class_id = p_class and e.student_id = p_student and e.status = 'approved') then
    raise exception 'not an approved student of this class' using errcode = '22023'; end if;
  if char_length(btrim(coalesce(p_body, ''))) not between 1 and 2000 then raise exception 'message must be 1 to 2000 characters' using errcode = '22023'; end if;
  if (select count(*) from public.class_dms d where d.author_id = p_actor and d.created_at > now() - interval '1 minute') >= 10 then
    raise exception 'slow_down' using errcode = '53400'; end if;
  insert into public.class_dms (org_id, class_id, student_id, author_id, body) values (c.org_id, p_class, p_student, p_actor, btrim(p_body)) returning id into v_id;
  insert into public.class_dm_reads (class_id, student_id, reader_id) values (p_class, p_student, p_actor)
    on conflict (class_id, student_id, reader_id) do update set read_at = clock_timestamp();
  return v_id;
end $$;

-- Oldest first, the latest 100.
create function public.rpc_dm_thread(p_actor uuid, p_class uuid, p_student uuid) returns table (
  id uuid, author_id uuid, author_name text, from_staff boolean, body text, created_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select * from (
    select d.id, d.author_id, p.full_name, (d.author_id <> d.student_id), d.body, d.created_at
    from public.class_dms d join public.profiles p on p.id = d.author_id
    where d.class_id = p_class and d.student_id = p_student and private.can_dm(p_actor, p_class, p_student)
    order by d.created_at desc limit 100) x order by created_at $$;

create function public.rpc_dm_mark_read(p_actor uuid, p_class uuid, p_student uuid) returns void
language plpgsql security invoker set search_path = '' as $$
begin
  if not private.can_dm(p_actor, p_class, p_student) then raise exception 'not allowed' using errcode = '42501'; end if;
  insert into public.class_dm_reads (class_id, student_id, reader_id) values (p_class, p_student, p_actor)
    on conflict (class_id, student_id, reader_id) do update set read_at = clock_timestamp();
end $$;

-- Staff list: every approved student with the latest message and how many of the student's messages this reader has not seen.
create function public.rpc_dm_threads(p_actor uuid, p_class uuid) returns table (student_id uuid, student_name text, last_at timestamptz, last_body text, unread int)
language sql stable security invoker set search_path = '' as $$
  select e.student_id, p.full_name, l.created_at, left(l.body, 80),
    (select count(*)::int from public.class_dms d where d.class_id = e.class_id and d.student_id = e.student_id and d.author_id = d.student_id
       and d.created_at > coalesce((select r.read_at from public.class_dm_reads r where r.class_id = e.class_id and r.student_id = e.student_id and r.reader_id = p_actor), 'epoch'))
  from public.enrollments e join public.profiles p on p.id = e.student_id
  left join lateral (select d.created_at, d.body from public.class_dms d where d.class_id = e.class_id and d.student_id = e.student_id order by d.created_at desc limit 1) l on true
  where e.class_id = p_class and e.status = 'approved' and private.can_moderate(p_actor, p_class)
  order by l.created_at desc nulls last, p.full_name limit 1000 $$;

-- A student's unread replies per class (and for staff: unread student messages per class).
create function public.rpc_my_dm_unread(p_actor uuid) returns table (class_id uuid, unread int)
language sql stable security invoker set search_path = '' as $$
  select c.id, (
    select count(*)::int from public.class_dms d
    where d.class_id = c.id
      and ((private.can_moderate(p_actor, c.id) and d.author_id = d.student_id)
        or (d.student_id = p_actor and d.author_id <> d.student_id))
      and d.created_at > coalesce((select r.read_at from public.class_dm_reads r where r.class_id = d.class_id and r.student_id = d.student_id and r.reader_id = p_actor), 'epoch'))
  from public.classes c where private.can_chat(p_actor, c.id) $$;

-- Who to nudge: the student when staff write, the class staff when the student writes.
create function public.rpc_dm_audience(p_actor uuid, p_class uuid, p_student uuid) returns setof uuid
language sql stable security invoker set search_path = '' as $$
  select u from (select p_student u union select cs.user_id from public.class_staff cs where cs.class_id = p_class) a
  where u <> p_actor and private.can_dm(p_actor, p_class, p_student) $$;

do $$ declare f text; begin
  foreach f in array array['private.can_dm(uuid, uuid, uuid)', 'public.rpc_dm_send(uuid, uuid, uuid, text)', 'public.rpc_dm_thread(uuid, uuid, uuid)',
    'public.rpc_dm_mark_read(uuid, uuid, uuid)', 'public.rpc_dm_threads(uuid, uuid)', 'public.rpc_my_dm_unread(uuid)', 'public.rpc_dm_audience(uuid, uuid, uuid)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
