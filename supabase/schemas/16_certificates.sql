-- Certificates with a public verification code. A teacher (or the school admin) issues one to a student who met the
-- attendance rate; anyone holding the code or the QR can check it, and sees only first name, class, school and date.
-- The code is meant to be shown (printed on the certificate), so it is stored as is. It is 12 random characters.
create table public.certificates (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  class_id uuid not null references public.classes(id) on delete cascade,
  student_id uuid not null references auth.users(id) on delete cascade,
  code text not null unique check (code ~ '^[A-HJ-NP-Z2-9]{12}$'),
  student_name text not null, class_name text not null,
  attended int not null, total int not null, attendance_pct int not null check (attendance_pct between 0 and 100),
  issued_by uuid references auth.users(id), issued_at timestamptz not null default now(),
  revoked_at timestamptz, revoked_reason text
);
create unique index certificates_one_live on public.certificates (class_id, student_id) where revoked_at is null;
create index certificates_student_idx on public.certificates (student_id);
alter table public.certificates enable row level security;
revoke all on public.certificates from public, anon, authenticated;   -- reads and writes go only through the server functions

create function private.can_certify(p_actor uuid, p_class uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_class_teacher(p_actor, p_class) or private.is_sys_admin(p_actor)
    or exists (select 1 from public.classes c join public.memberships m on m.org_id = c.org_id
               where c.id = p_class and m.user_id = p_actor and m.status = 'active' and m.role = 'school_admin') $$;

-- Attendance of one student in one class: counted over the sessions that have a record for them.
create function private.class_attendance(p_class uuid, p_student uuid, out attended int, out total int, out pct int)
language sql stable security definer set search_path = '' as $$
  select (count(*) filter (where ar.effective_status in ('verified_present','late','left_early','excused')))::int, count(*)::int,
         coalesce(round(100.0 * count(*) filter (where ar.effective_status in ('verified_present','late','left_early','excused')) / nullif(count(*), 0)), 0)::int
  from public.attendance_records ar join public.sessions s on s.id = ar.session_id
  where s.class_id = p_class and ar.student_id = p_student $$;

create function public.rpc_issue_certificate(p_actor uuid, p_class uuid, p_student uuid, p_min_pct int, p_code text) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare c public.classes; a record; v_name text; v_id uuid;
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_certify(p_actor, p_class) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_min_pct is null or p_min_pct < 50 or p_min_pct > 100 then raise exception 'required rate must be 50 to 100' using errcode = '22023'; end if;
  if not exists (select 1 from public.enrollments e where e.class_id = p_class and e.student_id = p_student and e.status = 'approved') then
    raise exception 'student is not approved in this class' using errcode = '22023'; end if;
  select * into a from private.class_attendance(p_class, p_student);
  if a.total = 0 or a.pct < p_min_pct then raise exception 'not_eligible' using errcode = '22023'; end if;
  select full_name into v_name from public.profiles where id = p_student;
  begin
    insert into public.certificates (org_id, class_id, student_id, code, student_name, class_name, attended, total, attendance_pct, issued_by)
    values (c.org_id, p_class, p_student, p_code, v_name, c.name, a.attended, a.total, a.pct, p_actor) returning id into v_id;
  exception when unique_violation then raise exception 'already issued' using errcode = '23505'; end;
  perform private.write_audit(c.org_id, p_actor, 'certificate.issued', 'certificate', v_id::text, null,
    jsonb_build_object('student', p_student, 'class', p_class, 'pct', a.pct, 'required', p_min_pct), null, 'certificates');
  return v_id;
end $$;

create function public.rpc_revoke_certificate(p_actor uuid, p_id uuid, p_reason text) returns void
language plpgsql security invoker set search_path = '' as $$
declare c public.certificates;
begin
  select * into c from public.certificates where id = p_id for update;
  if not found or not private.can_certify(p_actor, c.class_id) then raise exception 'not allowed' using errcode = '42501'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'a reason is required' using errcode = '22023'; end if;
  if c.revoked_at is not null then return; end if;
  update public.certificates set revoked_at = now(), revoked_reason = btrim(p_reason) where id = p_id;
  perform private.write_audit(c.org_id, p_actor, 'certificate.revoked', 'certificate', p_id::text, null, jsonb_build_object('student', c.student_id), btrim(p_reason), 'certificates');
end $$;

-- Public check. Learners under 18 appear as first name and last initial. Nothing else about the learner is returned.
create function public.rpc_verify_certificate(p_code text) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object('valid', c.revoked_at is null,
    'name', case when coalesce(p.is_minor, true) then split_part(c.student_name, ' ', 1) || ' ' || left(nullif(regexp_replace(c.student_name, '^.* ', ''), split_part(c.student_name, ' ', 1)), 1) || case when position(' ' in c.student_name) > 0 then '.' else '' end
                  else c.student_name end,
    'class', c.class_name, 'school', o.name, 'issued_on', c.issued_at::date, 'attendance_pct', c.attendance_pct)
  from public.certificates c join public.organizations o on o.id = c.org_id left join public.profiles p on p.id = c.student_id
  where c.code = upper(btrim(p_code)) $$;

create function public.rpc_my_certificates(p_student uuid) returns table (id uuid, code text, class_name text, school text, issued_at timestamptz, attendance_pct int)
language sql stable security invoker set search_path = '' as $$
  select c.id, c.code, c.class_name, o.name, c.issued_at, c.attendance_pct
  from public.certificates c join public.organizations o on o.id = c.org_id where c.student_id = p_student and c.revoked_at is null order by c.issued_at desc $$;

-- Teacher view: every approved student of the class with their rate and any certificate.
create function public.rpc_class_certificates(p_actor uuid, p_class uuid) returns table (
  student_id uuid, student_name text, attended int, total int, pct int, cert_id uuid, code text, issued_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select e.student_id, p.full_name, a.attended, a.total, a.pct, c.id, c.code, c.issued_at
  from public.enrollments e join public.profiles p on p.id = e.student_id
  cross join lateral private.class_attendance(e.class_id, e.student_id) a
  left join public.certificates c on c.class_id = e.class_id and c.student_id = e.student_id and c.revoked_at is null
  where e.class_id = p_class and e.status = 'approved' and private.can_certify(p_actor, p_class)
  order by p.full_name limit 1000 $$;

-- For the PDF download: the owner or someone who may certify the class.
create function public.rpc_certificate_for_pdf(p_actor uuid, p_id uuid) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object('code', c.code, 'name', c.student_name, 'class', c.class_name, 'school', o.name, 'issued_on', c.issued_at::date, 'attendance_pct', c.attendance_pct)
  from public.certificates c join public.organizations o on o.id = c.org_id
  where c.id = p_id and c.revoked_at is null and (c.student_id = p_actor or private.can_certify(p_actor, c.class_id)) $$;

do $$ declare f text; begin
  foreach f in array array['private.can_certify(uuid, uuid)', 'private.class_attendance(uuid, uuid)', 'public.rpc_issue_certificate(uuid, uuid, uuid, int, text)',
    'public.rpc_revoke_certificate(uuid, uuid, text)', 'public.rpc_verify_certificate(text)', 'public.rpc_my_certificates(uuid)',
    'public.rpc_class_certificates(uuid, uuid)', 'public.rpc_certificate_for_pdf(uuid, uuid)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
