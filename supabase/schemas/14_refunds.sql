-- Refund workflow: request -> teacher first approval -> system admin final approval -> marked paid out.
-- Payout itself is manual (M-Pesa reversal or transfer by the system admin); the reference is recorded here.

alter table private.refunds add column note text, add column paid_reference text, add column paid_at timestamptz, add column decided_at timestamptz;
create unique index refunds_one_open_per_payment on private.refunds (payment_id) where status in ('requested', 'teacher_approved', 'approved');
create unique index refunds_paid_reference_uniq on private.refunds (paid_reference) where paid_reference is not null;
alter table private.refunds enable row level security;
grant all on private.refunds to service_role;

alter table private.unmatched_payments drop constraint unmatched_payments_status_check;
alter table private.unmatched_payments add constraint unmatched_payments_status_check check (status in ('open', 'linked', 'refund_needed', 'refunded'));
alter table private.unmatched_payments add column paid_reference text;

create function private.is_class_teacher(p_actor uuid, p_class uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.class_staff cs where cs.class_id = p_class and cs.user_id = p_actor and cs.role = 'teacher') $$;
create function private.is_sys_admin(p_actor uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.memberships m where m.user_id = p_actor and m.status = 'active' and m.role = 'system_admin') $$;

-- Who may ask: the payer or student, a teacher of the class, the school's admin, or a system admin.
create function public.rpc_request_refund(p_actor uuid, p_payment uuid, p_amount numeric, p_reason text) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare p public.payments; v_class uuid; v_taken numeric; v_id uuid; v_teacher boolean;
begin
  if p_reason is null or char_length(btrim(p_reason)) < 3 then raise exception 'reason required' using errcode = '22023'; end if;
  select * into p from public.payments where id = p_payment for update;
  if not found then raise exception 'no such payment' using errcode = '22023'; end if;
  select class_id into v_class from public.fee_plans where id = p.fee_plan_id;
  v_teacher := v_class is not null and private.is_class_teacher(p_actor, v_class);
  if not (p_actor in (p.payer_id, p.beneficiary_id) or v_teacher or private.is_sys_admin(p_actor)
          or exists (select 1 from public.memberships m where m.user_id = p_actor and m.status = 'active' and m.role = 'school_admin' and m.org_id = p.org_id)) then
    raise exception 'not allowed' using errcode = '42501'; end if;
  if p.state <> 'matched' then raise exception 'payment is not refundable' using errcode = '22023'; end if;
  if exists (select 1 from private.refunds where payment_id = p.id and status in ('requested', 'teacher_approved', 'approved')) then
    raise exception 'a refund is already open for this payment' using errcode = '23505'; end if;
  select coalesce(sum(amount), 0) into v_taken from private.refunds where payment_id = p.id and status in ('requested', 'teacher_approved', 'approved', 'paid');
  if p_amount is null or p_amount <= 0 or p_amount > p.amount - v_taken then raise exception 'amount exceeds what is left to refund' using errcode = '22023'; end if;
  begin
    insert into private.refunds (org_id, payment_id, amount, reason, requested_by, teacher_approved_by, status)
    values (p.org_id, p.id, p_amount, btrim(p_reason), p_actor, case when v_teacher then p_actor end, case when v_teacher then 'teacher_approved' else 'requested' end)
    returning id into v_id;
  exception when unique_violation then raise exception 'a refund is already open for this payment' using errcode = '23505'; end;
  perform private.write_audit(p.org_id, p_actor, 'refund.requested', 'refund', v_id::text, null, jsonb_build_object('payment', p.id, 'amount', p_amount, 'teacher_requested', v_teacher), btrim(p_reason), 'refund');
  return v_id;
end $$;

-- First approval: a teacher of the class.
create function public.rpc_refund_teacher_decide(p_actor uuid, p_refund uuid, p_approve boolean, p_note text) returns void
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds; v_class uuid;
begin
  select * into r from private.refunds where id = p_refund for update;
  if not found then raise exception 'no such refund' using errcode = '22023'; end if;
  if r.status <> 'requested' then raise exception 'refund is not waiting for the teacher' using errcode = '22023'; end if;
  select f.class_id into v_class from public.payments p join public.fee_plans f on f.id = p.fee_plan_id where p.id = r.payment_id;
  if v_class is null or not private.is_class_teacher(p_actor, v_class) then raise exception 'only a teacher of this class can decide' using errcode = '42501'; end if;
  if p_actor = r.requested_by then raise exception 'cannot approve your own request' using errcode = '42501'; end if;
  if not p_approve and (p_note is null or char_length(btrim(p_note)) < 3) then raise exception 'a rejection needs a note' using errcode = '22023'; end if;
  update private.refunds set status = case when p_approve then 'teacher_approved' else 'rejected' end, teacher_approved_by = case when p_approve then p_actor end,
    note = nullif(btrim(coalesce(p_note, '')), ''), decided_at = case when p_approve then null else now() end where id = p_refund;
  perform private.write_audit(r.org_id, p_actor, case when p_approve then 'refund.teacher_approved' else 'refund.rejected' end, 'refund', p_refund::text, null, jsonb_build_object('stage', 'teacher'), p_note, 'refund');
end $$;

-- Final approval: system admin, who must be a different person from the requester and the first approver.
create function public.rpc_refund_final_decide(p_actor uuid, p_refund uuid, p_approve boolean, p_note text) returns void
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds;
begin
  select * into r from private.refunds where id = p_refund for update;
  if not found then raise exception 'no such refund' using errcode = '22023'; end if;
  if not private.is_sys_admin(p_actor) then raise exception 'only a system admin gives final approval' using errcode = '42501'; end if;
  if r.status <> 'teacher_approved' then raise exception 'refund is not waiting for final approval' using errcode = '22023'; end if;
  if p_actor = r.requested_by or p_actor = r.teacher_approved_by then raise exception 'final approval must come from someone else' using errcode = '42501'; end if;
  if not p_approve and (p_note is null or char_length(btrim(p_note)) < 3) then raise exception 'a rejection needs a note' using errcode = '22023'; end if;
  update private.refunds set status = case when p_approve then 'approved' else 'rejected' end, final_approved_by = case when p_approve then p_actor end,
    note = coalesce(nullif(btrim(coalesce(p_note, '')), ''), note), decided_at = now() where id = p_refund;
  perform private.write_audit(r.org_id, p_actor, case when p_approve then 'refund.final_approved' else 'refund.rejected' end, 'refund', p_refund::text, null, jsonb_build_object('stage', 'final'), p_note, 'refund');
end $$;

-- After the money has been sent back by hand. Writes the reversal, and on a full refund marks the payment refunded and revokes access.
create function public.rpc_refund_mark_paid(p_actor uuid, p_refund uuid, p_reference text) returns void
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds; p public.payments; v_total numeric;
begin
  if p_reference is null or p_reference !~ '^[A-Za-z0-9]{8,20}$' then raise exception 'payout reference must be 8 to 20 letters or digits' using errcode = '22023'; end if;
  select * into r from private.refunds where id = p_refund for update;
  if not found then raise exception 'no such refund' using errcode = '22023'; end if;
  if not private.is_sys_admin(p_actor) then raise exception 'only a system admin records payouts' using errcode = '42501'; end if;
  if r.status <> 'approved' then raise exception 'refund is not approved' using errcode = '22023'; end if;
  select * into p from public.payments where id = r.payment_id for update;
  update private.refunds set status = 'paid', paid_reference = upper(p_reference), paid_at = now() where id = p_refund;
  insert into private.ledger_entries (org_id, payment_id, kind, amount) values (r.org_id, r.payment_id, 'reversal', -r.amount);
  select coalesce(sum(amount), 0) into v_total from private.refunds where payment_id = r.payment_id and status = 'paid';
  if v_total >= p.amount then
    update public.payments set state = 'refunded' where id = p.id;
    update public.entitlements set status = 'revoked' where payment_id = p.id;
  end if;
  perform private.write_audit(r.org_id, p_actor, 'refund.paid', 'refund', p_refund::text, null,
    jsonb_build_object('amount', r.amount, 'reference', upper(p_reference), 'full', v_total >= p.amount), null, 'refund');
end $$;

-- Held Paybill money flagged "needs refund" is paid back the same way.
create function public.rpc_unmatched_mark_refunded(p_actor uuid, p_id uuid, p_reference text) returns void
language plpgsql security invoker set search_path = '' as $$
declare u private.unmatched_payments;
begin
  if p_reference is null or p_reference !~ '^[A-Za-z0-9]{8,20}$' then raise exception 'payout reference must be 8 to 20 letters or digits' using errcode = '22023'; end if;
  if not private.is_sys_admin(p_actor) then raise exception 'only a system admin records payouts' using errcode = '42501'; end if;
  select * into u from private.unmatched_payments where id = p_id and status = 'refund_needed' for update;
  if not found then raise exception 'no such payment awaiting refund' using errcode = '22023'; end if;
  update private.unmatched_payments set status = 'refunded', paid_reference = upper(p_reference), resolved_at = now() where id = p_id;
  perform private.write_audit(u.org_id, p_actor, 'payment.unmatched_refunded', 'unmatched_payment', u.receipt, null, jsonb_build_object('amount', u.amount, 'reference', upper(p_reference)), null, 'refund');
end $$;

create function public.rpc_refund_owed(p_actor uuid) returns table (id uuid, receipt text, amount numeric, note text, bill_ref text, org_id uuid)
language sql security invoker set search_path = '' as $$
  select u.id, u.receipt, u.amount, u.note, u.bill_ref, u.org_id from private.unmatched_payments u
  where u.status = 'refund_needed' and private.is_sys_admin(p_actor) order by u.resolved_at $$;

-- What each person may see, with flags for the buttons they may press. Payout phone only for system admins.
create function public.rpc_refunds_for(p_actor uuid) returns table (
  id uuid, org_id uuid, payment_id uuid, receipt text, amount numeric, payment_amount numeric, reason text, status text, note text,
  class_name text, student_name text, requested_by uuid, created_at timestamptz, paid_reference text, payout_phone text,
  can_teacher_decide boolean, can_final_decide boolean, can_mark_paid boolean)
language sql security invoker set search_path = '' as $$
  with base as (
    select r.*, p.mpesa_receipt, p.amount pamount, p.payer_id, p.beneficiary_id, f.class_id, c.name cname, pr.full_name sname,
           private.is_sys_admin(p_actor) sysadm, (f.class_id is not null and private.is_class_teacher(p_actor, f.class_id)) teach
    from private.refunds r join public.payments p on p.id = r.payment_id
    left join public.fee_plans f on f.id = p.fee_plan_id left join public.classes c on c.id = f.class_id left join public.profiles pr on pr.id = p.beneficiary_id)
  select b.id, b.org_id, b.payment_id, b.mpesa_receipt, b.amount, b.pamount, b.reason, b.status, b.note, b.cname, b.sname, b.requested_by, b.created_at, b.paid_reference,
    case when b.sysadm then (select i.phone from private.payment_intents i join public.payments pp on pp.intent_id = i.id where pp.id = b.payment_id) end,
    b.status = 'requested' and b.teach and b.requested_by <> p_actor,
    b.status = 'teacher_approved' and b.sysadm and b.requested_by <> p_actor and coalesce(b.teacher_approved_by, p_actor) <> p_actor,
    b.status = 'approved' and b.sysadm
  from base b
  where b.sysadm or b.teach or p_actor in (b.payer_id, b.beneficiary_id, b.requested_by)
     or exists (select 1 from public.memberships m where m.user_id = p_actor and m.status = 'active' and m.role = 'school_admin' and m.org_id = b.org_id)
  order by b.created_at desc limit 200 $$;

revoke execute on function private.is_class_teacher(uuid, uuid), private.is_sys_admin(uuid) from public, anon, authenticated;
grant execute on function private.is_class_teacher(uuid, uuid), private.is_sys_admin(uuid) to service_role;
do $$ declare f text; begin
  foreach f in array array[
    'public.rpc_request_refund(uuid, uuid, numeric, text)', 'public.rpc_refund_teacher_decide(uuid, uuid, boolean, text)',
    'public.rpc_refund_final_decide(uuid, uuid, boolean, text)', 'public.rpc_refund_mark_paid(uuid, uuid, text)',
    'public.rpc_unmatched_mark_refunded(uuid, uuid, text)', 'public.rpc_refund_owed(uuid)', 'public.rpc_refunds_for(uuid)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
