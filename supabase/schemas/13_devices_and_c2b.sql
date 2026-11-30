-- Student device screen and Paybill (C2B) payments. Server-only like the rest.

-- ---------- student view of their own devices ----------
create function public.rpc_my_devices(p_user uuid, p_current bytea) returns table (device_id uuid, label text, status text, created_at timestamptz, is_current boolean)
language sql security invoker set search_path = '' as $$
  select d.id, d.label, d.status, d.created_at, d.token_hash = p_current from private.devices d
  where d.user_id = p_user and d.status in ('active', 'pending') order by d.status, d.created_at desc $$;

-- A student can withdraw a pending request (for example it was a borrowed phone). The active device can only be swapped by a teacher.
create function public.rpc_withdraw_device(p_user uuid, p_device uuid) returns void
language plpgsql security invoker set search_path = '' as $$
declare v_org uuid;
begin
  update private.devices set status = 'revoked' where id = p_device and user_id = p_user and status = 'pending';
  if not found then raise exception 'no such pending device' using errcode = '42501'; end if;
  select org_id into v_org from public.memberships where user_id = p_user and role = 'student' and org_id is not null limit 1;
  perform private.write_audit(v_org, p_user, 'device.withdrawn', 'device', p_device::text, null, null, null, 'student');
end $$;

-- ---------- Paybill account references ----------
create table private.payment_refs (
  ref text primary key check (ref ~ '^EQ[A-HJKMNP-Z2-9]{6}$'),
  org_id uuid not null references public.organizations(id) on delete cascade,
  class_id uuid not null references public.classes(id) on delete cascade,
  student_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (class_id, student_id)
);
alter table private.payment_refs enable row level security;
grant all on private.payment_refs to service_role;

create function private.new_payment_ref() returns text language plpgsql set search_path = '' as $$
declare alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; b bytea; r text := 'EQ'; i int;
begin
  b := extensions.gen_random_bytes(6);
  for i in 0..5 loop r := r || substr(alphabet, (get_byte(b, i) % 31) + 1, 1); end loop;
  return r;
end $$;

-- The student's account number for paying one class from the M-Pesa menu. Only approved students get one.
create function public.rpc_get_payment_ref(p_student uuid, p_class uuid) returns text
language plpgsql security invoker set search_path = '' as $$
declare e public.enrollments; v text; n int := 0;
begin
  select * into e from public.enrollments where class_id = p_class and student_id = p_student and status = 'approved';
  if not found then return null; end if;
  select ref into v from private.payment_refs where class_id = p_class and student_id = p_student;
  if v is not null then return v; end if;
  loop
    begin
      insert into private.payment_refs (ref, org_id, class_id, student_id) values (private.new_payment_ref(), e.org_id, p_class, p_student) returning ref into v;
      return v;
    exception when unique_violation then
      select ref into v from private.payment_refs where class_id = p_class and student_id = p_student;
      if v is not null then return v; end if;
      n := n + 1; if n > 10 then raise exception 'could not allocate a reference'; end if;
    end;
  end loop;
end $$;

-- ---------- held payments ----------
create table private.unmatched_payments (
  id uuid primary key default gen_random_uuid(),
  org_id uuid references public.organizations(id) on delete cascade,
  receipt text not null unique,
  amount numeric(12,2) not null check (amount > 0),
  bill_ref text,
  class_id uuid references public.classes(id),
  student_id uuid references auth.users(id),
  reason text not null check (reason in ('unknown_reference', 'amount_mismatch', 'not_enrolled', 'untrusted_source')),
  shortcode text,
  received_at timestamptz not null default now(),
  status text not null default 'open' check (status in ('open', 'linked', 'refund_needed')),
  resolved_by uuid references auth.users(id),
  resolved_at timestamptz,
  note text,
  payment_id uuid references public.payments(id)
);
create index unmatched_open_idx on private.unmatched_payments (received_at) where status = 'open';
alter table private.unmatched_payments enable row level security;
grant all on private.unmatched_payments to service_role;

-- One place that turns a verified payment into ledger rows, entitlement and credentials (the STK path keeps its own tested function).
create function private.settle_payment(p_org uuid, p_payer uuid, p_beneficiary uuid, p_plan uuid, p_receipt text, p_amount numeric,
  p_link bytea, p_code bytea, p_actor uuid, p_source text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare f public.fee_plans; v_pay uuid; v_ent uuid; v_pct numeric; v_comm numeric; v_valid timestamptz;
begin
  select * into f from public.fee_plans where id = p_plan;
  insert into public.payments (org_id, payer_id, beneficiary_id, fee_plan_id, mpesa_receipt, amount)
  values (p_org, p_payer, p_beneficiary, f.id, p_receipt, p_amount) returning id into v_pay;
  select coalesce((select percent from private.commission_rules where org_id = p_org order by effective_from desc limit 1),
                  (select percent from private.commission_rules where org_id is null order by effective_from desc limit 1), 0) into v_pct;
  v_comm := round(p_amount * v_pct / 100, 2);
  insert into private.ledger_entries (org_id, payment_id, kind, amount) values
    (p_org, v_pay, 'collection', p_amount), (p_org, v_pay, 'commission', v_comm), (p_org, v_pay, 'school_share', p_amount - v_comm);
  v_valid := case f.kind when 'monthly' then now() + interval '31 days' when 'instalment' then now() + interval '31 days' else null end;
  insert into public.entitlements (org_id, class_id, student_id, payment_id, sessions_remaining, valid_until)
  values (p_org, f.class_id, p_beneficiary, v_pay, f.sessions_covered, v_valid) returning id into v_ent;
  insert into private.access_credentials (entitlement_id, payment_id, link_token_hash, code_hash) values (v_ent, v_pay, p_link, p_code);
  perform private.write_audit(p_org, coalesce(p_actor, p_payer), 'payment.confirmed', 'payment', v_pay::text, null,
    jsonb_build_object('amount', p_amount, 'beneficiary', p_beneficiary, 'entitlement', v_ent, 'channel', 'paybill'), null, p_source);
  return v_ent;
end $$;

-- Safaricom validation step: refuse payments we could never match (wrong account number or wrong amount).
create function public.rpc_c2b_validate(p_ref text, p_amount numeric) returns text
language sql security invoker set search_path = '' as $$
  select case
    when r.ref is null then 'bad_account'
    when not exists (select 1 from public.fee_plans f where f.class_id = r.class_id and f.active and f.amount = p_amount) then 'bad_amount'
    else 'ok' end
  from (select 1) x left join private.payment_refs r on r.ref = p_ref $$;

-- Confirmation: grants access only when source is trusted, the reference is known, the student is still approved and the amount equals
-- an active fee of that class. Anything else is held for an admin; money is never silently lost and access is never silently granted.
create function public.rpc_confirm_c2b(p_receipt text, p_amount numeric, p_ref text, p_shortcode text, p_trusted boolean, p_link bytea, p_code bytea) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare r private.payment_refs; v_plan uuid; v_ent uuid; v_reason text;
begin
  if exists (select 1 from public.payments where mpesa_receipt = p_receipt) or exists (select 1 from private.unmatched_payments where receipt = p_receipt) then
    return jsonb_build_object('status', 'replay'); end if;
  select * into r from private.payment_refs where ref = p_ref;
  if not found then v_reason := 'unknown_reference';
  elsif not p_trusted then v_reason := 'untrusted_source';
  elsif not exists (select 1 from public.enrollments where class_id = r.class_id and student_id = r.student_id and status = 'approved') then v_reason := 'not_enrolled';
  else
    select id into v_plan from public.fee_plans where class_id = r.class_id and active and amount = p_amount order by kind, name limit 1;
    if v_plan is null then v_reason := 'amount_mismatch'; end if;
  end if;
  if v_reason is not null then
    insert into private.unmatched_payments (org_id, receipt, amount, bill_ref, class_id, student_id, reason, shortcode)
    values (r.org_id, p_receipt, p_amount, left(p_ref, 40), r.class_id, r.student_id, v_reason, left(p_shortcode, 20));
    perform private.write_audit(r.org_id, null, 'payment.held', 'unmatched_payment', p_receipt, null,
      jsonb_build_object('reason', v_reason, 'amount', p_amount), null, 'daraja');
    return jsonb_build_object('status', 'held', 'reason', v_reason, 'org', r.org_id, 'student', r.student_id);
  end if;
  v_ent := private.settle_payment(r.org_id, r.student_id, r.student_id, v_plan, p_receipt, p_amount, p_link, p_code, null, 'daraja');
  return jsonb_build_object('status', 'confirmed', 'org', r.org_id, 'student', r.student_id, 'entitlement', v_ent);
end $$;

-- ---------- admin handling of held payments ----------
create function private.can_resolve_payment(p_actor uuid, p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.memberships m where m.user_id = p_actor and m.status = 'active'
    and (m.role = 'system_admin' or (p_org is not null and m.role = 'school_admin' and m.org_id = p_org))) $$;

create function public.rpc_open_unmatched(p_actor uuid) returns table (
  id uuid, org_id uuid, receipt text, amount numeric, reason text, bill_ref text, class_id uuid, class_name text, student_id uuid, student_name text, received_at timestamptz)
language sql security invoker set search_path = '' as $$
  select u.id, u.org_id, u.receipt, u.amount, u.reason, u.bill_ref, u.class_id, c.name, u.student_id, p.full_name, u.received_at
  from private.unmatched_payments u left join public.classes c on c.id = u.class_id left join public.profiles p on p.id = u.student_id
  where u.status = 'open' and private.can_resolve_payment(p_actor, u.org_id) order by u.received_at $$;

create function public.rpc_link_unmatched(p_actor uuid, p_id uuid, p_plan uuid, p_student uuid, p_link bytea, p_code bytea) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare u private.unmatched_payments; f public.fee_plans; v_ent uuid;
begin
  select * into u from private.unmatched_payments where id = p_id and status = 'open' for update;
  if not found then raise exception 'no such open payment'; end if;
  select * into f from public.fee_plans where id = p_plan and active;
  if not found then raise exception 'no such fee plan' using errcode = '22023'; end if;
  if not private.can_resolve_payment(p_actor, f.org_id) or (u.org_id is not null and u.org_id <> f.org_id)
     or (u.org_id is null and not private.can_resolve_payment(p_actor, null)) then   -- unknown-reference money is a system-admin matter
    raise exception 'not allowed' using errcode = '42501'; end if;
  if f.amount <> u.amount then raise exception 'amount does not match the fee plan' using errcode = '22023'; end if;
  if not exists (select 1 from public.enrollments where class_id = f.class_id and student_id = p_student and status = 'approved') then
    raise exception 'student is not approved in that class' using errcode = '22023'; end if;
  v_ent := private.settle_payment(f.org_id, p_student, p_student, f.id, u.receipt, u.amount, p_link, p_code, p_actor, 'admin');
  update private.unmatched_payments set status = 'linked', resolved_by = p_actor, resolved_at = now(), org_id = f.org_id,
    payment_id = (select id from public.payments where mpesa_receipt = u.receipt) where id = p_id;
  perform private.write_audit(f.org_id, p_actor, 'payment.unmatched_linked', 'unmatched_payment', u.receipt, null,
    jsonb_build_object('student', p_student, 'plan', p_plan), null, 'admin');
  return v_ent;
end $$;

create function public.rpc_mark_unmatched_refund(p_actor uuid, p_id uuid, p_note text) returns void
language plpgsql security invoker set search_path = '' as $$
declare u private.unmatched_payments;
begin
  if p_note is null or char_length(btrim(p_note)) < 3 then raise exception 'note required' using errcode = '22023'; end if;
  select * into u from private.unmatched_payments where id = p_id and status = 'open' for update;
  if not found then raise exception 'no such open payment'; end if;
  if not private.can_resolve_payment(p_actor, u.org_id) then raise exception 'not allowed' using errcode = '42501'; end if;
  update private.unmatched_payments set status = 'refund_needed', resolved_by = p_actor, resolved_at = now(), note = btrim(p_note) where id = p_id;
  perform private.write_audit(u.org_id, p_actor, 'payment.unmatched_refund_flagged', 'unmatched_payment', u.receipt, null, jsonb_build_object('amount', u.amount), btrim(p_note), 'admin');
end $$;

revoke execute on function private.settle_payment(uuid, uuid, uuid, uuid, text, numeric, bytea, bytea, uuid, text), private.can_resolve_payment(uuid, uuid), private.new_payment_ref() from public, anon, authenticated;
grant execute on function private.settle_payment(uuid, uuid, uuid, uuid, text, numeric, bytea, bytea, uuid, text), private.can_resolve_payment(uuid, uuid), private.new_payment_ref() to service_role;
do $$ declare f text; begin
  foreach f in array array[
    'public.rpc_my_devices(uuid, bytea)', 'public.rpc_withdraw_device(uuid, uuid)', 'public.rpc_get_payment_ref(uuid, uuid)',
    'public.rpc_c2b_validate(text, numeric)', 'public.rpc_confirm_c2b(text, numeric, text, text, boolean, bytea, bytea)',
    'public.rpc_open_unmatched(uuid)', 'public.rpc_link_unmatched(uuid, uuid, uuid, uuid, bytea, bytea)', 'public.rpc_mark_unmatched_refund(uuid, uuid, text)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
