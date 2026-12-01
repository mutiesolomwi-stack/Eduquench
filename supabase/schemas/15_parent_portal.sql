-- Parent / guardian portal. A parent sees a child only through a link the school admin issued (that is the confirmation),
-- and only for children under 18. All reads go through these server-only functions.

create table private.guardian_invites (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  student_id uuid not null references auth.users(id) on delete cascade,
  token_hash bytea not null unique,
  created_by uuid not null references auth.users(id),
  expires_at timestamptz not null,
  redeemed_by uuid references auth.users(id),
  redeemed_at timestamptz,
  created_at timestamptz not null default now()
);
alter table private.guardian_invites enable row level security;
grant all on private.guardian_invites to service_role;

create function private.can_link_guardian(p_actor uuid, p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.memberships m where m.user_id = p_actor and m.status = 'active'
    and (m.role = 'system_admin' or (m.role = 'school_admin' and m.org_id = p_org))) $$;

-- School admin issues a 7-day link for one child. Adults (18+) cannot be linked: their records are their own.
create function public.rpc_create_guardian_invite(p_actor uuid, p_student uuid, p_token_hash bytea) returns void
language plpgsql security invoker set search_path = '' as $$
declare v_org uuid; v_minor boolean;
begin
  select m.org_id into v_org from public.memberships m where m.user_id = p_student and m.role = 'student' and m.status = 'active' and m.org_id is not null
    and private.can_link_guardian(p_actor, m.org_id) limit 1;
  if v_org is null then raise exception 'not allowed' using errcode = '42501'; end if;
  select is_minor into v_minor from public.profiles where id = p_student;
  if v_minor is distinct from true then raise exception 'only children under 18 can be linked to a parent' using errcode = '22023'; end if;
  if (select count(*) from public.guardian_links where student_id = p_student and confirmed_at is not null) >= 4 then
    raise exception 'a child can have at most four linked guardians' using errcode = '22023'; end if;
  insert into private.guardian_invites (org_id, student_id, token_hash, expires_at, created_by) values (v_org, p_student, p_token_hash, now() + interval '7 days', p_actor);
  perform private.write_audit(v_org, p_actor, 'guardian.invited', 'student', p_student::text, null, null, null, 'school_admin');
end $$;

-- Name of the child, shown to the parent before they accept (first name only).
create function public.rpc_guardian_invite_info(p_token_hash bytea) returns jsonb
language sql security invoker set search_path = '' as $$
  select jsonb_build_object('child', split_part(p.full_name, ' ', 1), 'school', o.name)
  from private.guardian_invites i join public.profiles p on p.id = i.student_id join public.organizations o on o.id = i.org_id
  where i.token_hash = p_token_hash and i.redeemed_at is null and i.expires_at > now() $$;

-- Parent opens the link: needs a profile and a verified phone. Creates the parent membership and the confirmed link.
create function public.rpc_redeem_guardian_invite(p_user uuid, p_token_hash bytea) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare i private.guardian_invites; v_verified timestamptz;
begin
  select * into i from private.guardian_invites where token_hash = p_token_hash and redeemed_at is null and expires_at > now() for update;
  if not found then return null; end if;
  if i.student_id = p_user then raise exception 'cannot link yourself' using errcode = '42501'; end if;
  select phone_verified_at into v_verified from public.profiles where id = p_user;
  if not found then raise exception 'profile_required' using errcode = '22023'; end if;
  if v_verified is null then raise exception 'phone_unverified' using errcode = '22023'; end if;
  if (select count(*) from public.guardian_links where student_id = i.student_id and confirmed_at is not null) >= 4 then
    raise exception 'a child can have at most four linked guardians' using errcode = '22023'; end if;
  insert into public.memberships (user_id, org_id, role, status) values (p_user, i.org_id, 'parent', 'active') on conflict (user_id, org_id, role) do nothing;
  insert into public.guardian_links (org_id, guardian_id, student_id, confirmed_by, confirmed_at) values (i.org_id, p_user, i.student_id, i.created_by, now())
    on conflict (guardian_id, student_id) do update set confirmed_by = excluded.confirmed_by, confirmed_at = now();
  update private.guardian_invites set redeemed_by = p_user, redeemed_at = now() where id = i.id;
  perform private.write_audit(i.org_id, p_user, 'guardian.linked', 'student', i.student_id::text, null, jsonb_build_object('confirmed_by', i.created_by), null, 'parent');
  return i.student_id;
end $$;

-- Admin view: every child of the school's admin with their linked parents, and a way to remove a link.
create function public.rpc_guardians_for_admin(p_actor uuid) returns table (
  student_id uuid, student_name text, admission_no text, is_minor boolean, link_id uuid, guardian_name text, guardian_phone text)
language sql security invoker set search_path = '' as $$
  select s.id, s.full_name, s.admission_no, s.is_minor, g.id, gp.full_name, gp.phone
  from public.memberships m join public.profiles s on s.id = m.user_id
  left join public.guardian_links g on g.student_id = s.id and g.confirmed_at is not null
  left join public.profiles gp on gp.id = g.guardian_id
  where m.role = 'student' and m.status = 'active' and m.org_id is not null and private.can_link_guardian(p_actor, m.org_id)
  order by s.full_name, gp.full_name limit 2000 $$;

create function public.rpc_revoke_guardian(p_actor uuid, p_link uuid) returns void
language plpgsql security invoker set search_path = '' as $$
declare g public.guardian_links;
begin
  select * into g from public.guardian_links where id = p_link for update;
  if not found then raise exception 'no such link' using errcode = '22023'; end if;
  if not private.can_link_guardian(p_actor, g.org_id) then raise exception 'not allowed' using errcode = '42501'; end if;
  delete from public.guardian_links where id = p_link;
  perform private.write_audit(g.org_id, p_actor, 'guardian.unlinked', 'student', g.student_id::text, null, jsonb_build_object('guardian', g.guardian_id), null, 'school_admin');
end $$;

-- The parent's children (only still-minor, confirmed links).
create function public.rpc_my_children(p_guardian uuid) returns table (student_id uuid, full_name text, school text)
language sql security invoker set search_path = '' as $$
  select p.id, p.full_name, o.name from public.guardian_links g join public.profiles p on p.id = g.student_id
  join public.organizations o on o.id = g.org_id
  where g.guardian_id = p_guardian and g.confirmed_at is not null and p.is_minor order by p.full_name $$;

-- Read-only picture of one child. Returns null unless the caller is a confirmed guardian of a child under 18.
create function public.rpc_child_overview(p_guardian uuid, p_student uuid) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare v_name text; r jsonb;
begin
  select p.full_name into v_name from public.guardian_links g join public.profiles p on p.id = g.student_id
  where g.guardian_id = p_guardian and g.student_id = p_student and g.confirmed_at is not null and p.is_minor;
  if v_name is null then return null; end if;
  select jsonb_build_object(
    'name', v_name,
    'classes', coalesce((select jsonb_agg(c order by c->>'name') from (
        select jsonb_build_object('name', cl.name, 'total', count(*),
          'attended', count(*) filter (where ar.effective_status in ('verified_present','late','left_early','excused')),
          'pct', round(100.0 * count(*) filter (where ar.effective_status in ('verified_present','late','left_early','excused')) / count(*))) c
        from public.attendance_records ar join public.sessions s on s.id = ar.session_id join public.classes cl on cl.id = s.class_id
        where ar.student_id = p_student group by cl.id, cl.name) x), '[]'::jsonb),
    'recent', coalesce((select jsonb_agg(jsonb_build_object('title', x.title, 'class', x.class_name, 'starts_at', x.starts_at, 'status', x.status) order by x.starts_at desc) from (
        select s.title, cl.name as class_name, s.starts_at, ar.effective_status as status
        from public.attendance_records ar join public.sessions s on s.id = ar.session_id join public.classes cl on cl.id = s.class_id
        where ar.student_id = p_student order by s.starts_at desc limit 20) x), '[]'::jsonb),
    'upcoming', coalesce((select jsonb_agg(jsonb_build_object('title', s.title, 'class', cl.name, 'starts_at', s.starts_at) order by s.starts_at) from (
        select s2.* from public.sessions s2 join public.enrollments e on e.class_id = s2.class_id and e.student_id = p_student and e.status = 'approved'
        where s2.starts_at > now() and s2.status <> 'cancelled' order by s2.starts_at limit 5) s join public.classes cl on cl.id = s.class_id), '[]'::jsonb),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('receipt', pay.mpesa_receipt, 'amount', pay.amount, 'paid_at', pay.paid_at, 'state', pay.state, 'class', cl.name) order by pay.paid_at desc) from (
        select * from public.payments where beneficiary_id = p_student order by paid_at desc limit 20) pay
        left join public.fee_plans f on f.id = pay.fee_plan_id left join public.classes cl on cl.id = f.class_id), '[]'::jsonb)
  ) into r;
  return r;
end $$;

revoke execute on function private.can_link_guardian(uuid, uuid) from public, anon, authenticated;
grant execute on function private.can_link_guardian(uuid, uuid) to service_role;
do $$ declare f text; begin
  foreach f in array array[
    'public.rpc_create_guardian_invite(uuid, uuid, bytea)', 'public.rpc_guardian_invite_info(bytea)', 'public.rpc_redeem_guardian_invite(uuid, bytea)',
    'public.rpc_guardians_for_admin(uuid)', 'public.rpc_revoke_guardian(uuid, uuid)', 'public.rpc_my_children(uuid)', 'public.rpc_child_overview(uuid, uuid)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
