-- Automatic refund payout through Daraja B2C. The money-moving safeguards live here, in the database:
--   * only an approved refund, only by a system admin, only when no earlier attempt is still open;
--   * one attempt at a time (payout_state 'sending'); a failed attempt can be retried;
--   * an attempt with no answer becomes 'unknown' and is NEVER re-sent automatically: an admin checks the M-Pesa statement first;
--   * the result callback marks a refund paid only from a trusted source and only when the amount matches.
alter table private.refunds
  add column payout_state text check (payout_state in ('sending', 'succeeded', 'failed', 'unknown')),
  add column payout_attempts int not null default 0,
  add column payout_conversation_id text unique,
  add column payout_started_at timestamptz,
  add column payout_failure text;

-- The one place a refund becomes paid (used by the manual button and by the B2C result).
create function private.finish_refund(p_refund uuid, p_reference text, p_actor uuid, p_source text) returns void
language plpgsql security definer set search_path = '' as $$
declare r private.refunds; p public.payments; v_total numeric;
begin
  select * into r from private.refunds where id = p_refund for update;
  select * into p from public.payments where id = r.payment_id for update;
  update private.refunds set status = 'paid', paid_reference = upper(p_reference), paid_at = now() where id = p_refund;
  insert into private.ledger_entries (org_id, payment_id, kind, amount) values (r.org_id, r.payment_id, 'reversal', -r.amount);
  select coalesce(sum(amount), 0) into v_total from private.refunds where payment_id = r.payment_id and status = 'paid';
  if v_total >= p.amount then
    update public.payments set state = 'refunded' where id = p.id;
    update public.entitlements set status = 'revoked' where payment_id = p.id;
  end if;
  perform private.write_audit(r.org_id, p_actor, 'refund.paid', 'refund', p_refund::text, null,
    jsonb_build_object('amount', r.amount, 'reference', upper(p_reference), 'full', v_total >= p.amount, 'via', p_source), null, p_source);
end $$;

create or replace function public.rpc_refund_mark_paid(p_actor uuid, p_refund uuid, p_reference text) returns void
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds;
begin
  if p_reference is null or p_reference !~ '^[A-Za-z0-9]{8,20}$' then raise exception 'payout reference must be 8 to 20 letters or digits' using errcode = '22023'; end if;
  select * into r from private.refunds where id = p_refund for update;
  if not found then raise exception 'no such refund' using errcode = '22023'; end if;
  if not private.is_sys_admin(p_actor) then raise exception 'only a system admin records payouts' using errcode = '42501'; end if;
  if r.status <> 'approved' then raise exception 'refund is not approved' using errcode = '22023'; end if;
  if r.payout_state = 'sending' then raise exception 'an automatic payout is in progress' using errcode = '22023'; end if;
  perform private.finish_refund(p_refund, p_reference, p_actor, 'refund');
end $$;

-- Step 1: claim the refund for one attempt. Returns what the server needs to call Daraja. The phone never leaves the database otherwise.
create function public.rpc_refund_payout_begin(p_actor uuid, p_refund uuid, p_conversation text) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds; v_phone text;
begin
  if p_conversation is null or p_conversation !~ '^[A-Za-z0-9-]{16,64}$' then raise exception 'bad conversation id' using errcode = '22023'; end if;
  select * into r from private.refunds where id = p_refund for update;
  if not found then raise exception 'no such refund' using errcode = '22023'; end if;
  if not private.is_sys_admin(p_actor) then raise exception 'only a system admin sends payouts' using errcode = '42501'; end if;
  if r.status <> 'approved' then raise exception 'refund is not approved' using errcode = '22023'; end if;
  if r.payout_state in ('sending', 'unknown', 'succeeded') then raise exception 'payout_open' using errcode = '55000'; end if;
  select i.phone into v_phone from private.payment_intents i join public.payments pp on pp.intent_id = i.id where pp.id = r.payment_id;
  if v_phone is null or v_phone !~ '^2547[0-9]{8}$|^2541[0-9]{8}$' then raise exception 'no valid payout phone' using errcode = '22023'; end if;
  update private.refunds set payout_state = 'sending', payout_attempts = payout_attempts + 1, payout_conversation_id = p_conversation,
    payout_started_at = now(), payout_failure = null where id = p_refund;
  perform private.write_audit(r.org_id, p_actor, 'refund.payout_started', 'refund', p_refund::text, null,
    jsonb_build_object('amount', r.amount, 'attempt', r.payout_attempts + 1, 'conversation', p_conversation), null, 'refund');
  return jsonb_build_object('amount', r.amount, 'phone', v_phone);
end $$;

-- Step 1b: Daraja refused the request outright (no money moved).
create function public.rpc_refund_payout_rejected(p_actor uuid, p_refund uuid, p_reason text) returns void
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds;
begin
  select * into r from private.refunds where id = p_refund for update;
  if not found or not private.is_sys_admin(p_actor) or r.payout_state <> 'sending' then raise exception 'not allowed' using errcode = '42501'; end if;
  update private.refunds set payout_state = 'failed', payout_failure = left(coalesce(p_reason, 'request refused'), 200) where id = p_refund;
  perform private.write_audit(r.org_id, p_actor, 'refund.payout_failed', 'refund', p_refund::text, null, jsonb_build_object('stage', 'request', 'reason', left(coalesce(p_reason, ''), 200)), null, 'refund');
end $$;

-- Step 1c: the request could not be confirmed as sent or refused (network error): money may or may not move. Hold, never auto-resend.
create function public.rpc_refund_payout_uncertain(p_actor uuid, p_refund uuid) returns void
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds;
begin
  select * into r from private.refunds where id = p_refund for update;
  if not found or not private.is_sys_admin(p_actor) or r.payout_state <> 'sending' then raise exception 'not allowed' using errcode = '42501'; end if;
  update private.refunds set payout_state = 'unknown' where id = p_refund;
  perform private.write_audit(r.org_id, p_actor, 'refund.payout_unknown', 'refund', p_refund::text, null, jsonb_build_object('stage', 'request'), null, 'refund');
end $$;

-- Step 2: Daraja's result callback. p_trusted = the call came from a listed Safaricom address. Returns what happened.
create function public.rpc_refund_payout_result(p_conversation text, p_ok boolean, p_receipt text, p_amount numeric, p_code text, p_desc text, p_trusted boolean) returns text
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds;
begin
  select * into r from private.refunds where payout_conversation_id = p_conversation for update;
  if not found then return 'unknown_conversation'; end if;
  if r.status = 'paid' then
    if p_ok then perform private.write_audit(r.org_id, null, 'refund.payout_duplicate', 'refund', r.id::text, null,
      jsonb_build_object('receipt', p_receipt, 'recorded', r.paid_reference), 'a payout result arrived for a refund already recorded as paid: check the M-Pesa statement for a double payment', 'daraja'); end if;
    return 'replay';
  end if;
  if r.payout_state not in ('sending', 'unknown') then return 'ignored'; end if;
  if not p_trusted then
    update private.refunds set payout_state = 'unknown' where id = r.id;
    perform private.write_audit(r.org_id, null, 'refund.payout_untrusted', 'refund', r.id::text, null, jsonb_build_object('ok', p_ok), 'result came from an unlisted address', 'daraja');
    return 'untrusted';
  end if;
  if p_ok then
    if p_receipt is null or p_receipt !~ '^[A-Za-z0-9]{8,20}$' or p_amount is null or p_amount <> r.amount then
      update private.refunds set payout_state = 'unknown', payout_failure = 'result did not match the refund' where id = r.id;
      perform private.write_audit(r.org_id, null, 'refund.payout_mismatch', 'refund', r.id::text, null, jsonb_build_object('receipt', p_receipt, 'amount', p_amount, 'expected', r.amount), null, 'daraja');
      return 'mismatch';
    end if;
    update private.refunds set payout_state = 'succeeded' where id = r.id;
    perform private.finish_refund(r.id, p_receipt, null, 'daraja');
    return 'paid';
  end if;
  update private.refunds set payout_state = 'failed', payout_failure = left(coalesce(nullif(p_code, '') || ': ', '') || coalesce(p_desc, ''), 200) where id = r.id;
  perform private.write_audit(r.org_id, null, 'refund.payout_failed', 'refund', r.id::text, null, jsonb_build_object('code', p_code, 'desc', left(coalesce(p_desc, ''), 200)), null, 'daraja');
  return 'failed';
end $$;

-- Step 2b: Daraja's queue-timeout callback: no answer. Hold for a manual check.
create function public.rpc_refund_payout_timeout(p_conversation text) returns text
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds;
begin
  select * into r from private.refunds where payout_conversation_id = p_conversation for update;
  if not found then return 'unknown_conversation'; end if;
  if r.payout_state <> 'sending' then return 'ignored'; end if;
  update private.refunds set payout_state = 'unknown' where id = r.id;
  perform private.write_audit(r.org_id, null, 'refund.payout_unknown', 'refund', r.id::text, null, jsonb_build_object('stage', 'timeout'), null, 'daraja');
  return 'unknown';
end $$;

-- After checking the M-Pesa statement and finding NO payment, a system admin lets the refund be sent again. A reason is required.
create function public.rpc_refund_payout_reset(p_actor uuid, p_refund uuid, p_reason text) returns void
language plpgsql security invoker set search_path = '' as $$
declare r private.refunds;
begin
  select * into r from private.refunds where id = p_refund for update;
  if not found or not private.is_sys_admin(p_actor) then raise exception 'not allowed' using errcode = '42501'; end if;
  if r.status <> 'approved' or r.payout_state is distinct from 'unknown' then raise exception 'only an unconfirmed payout can be reset' using errcode = '22023'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'a reason is required' using errcode = '22023'; end if;
  update private.refunds set payout_state = 'failed', payout_failure = 'reset by admin after checking the statement' where id = p_refund;
  perform private.write_audit(r.org_id, p_actor, 'refund.payout_reset', 'refund', p_refund::text, null, jsonb_build_object('attempt', r.payout_attempts), btrim(p_reason), 'refund');
end $$;

-- Payout state for the refunds screen (system admins only).
create function public.rpc_refund_payouts(p_actor uuid) returns table (refund_id uuid, payout_state text, attempts int, failure text)
language sql stable security invoker set search_path = '' as $$
  select r.id, r.payout_state, r.payout_attempts, r.payout_failure from private.refunds r where private.is_sys_admin(p_actor) and r.payout_state is not null $$;

revoke execute on function private.finish_refund(uuid, text, uuid, text) from public, anon, authenticated;
grant execute on function private.finish_refund(uuid, text, uuid, text) to service_role;
do $$ declare f text; begin
  foreach f in array array['public.rpc_refund_payout_begin(uuid, uuid, text)', 'public.rpc_refund_payout_rejected(uuid, uuid, text)', 'public.rpc_refund_payout_uncertain(uuid, uuid)',
    'public.rpc_refund_payout_result(text, boolean, text, numeric, text, text, boolean)', 'public.rpc_refund_payout_timeout(text)',
    'public.rpc_refund_payout_reset(uuid, uuid, text)', 'public.rpc_refund_payouts(uuid)', 'public.rpc_refund_mark_paid(uuid, uuid, text)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;

-- Who to tell when an automatic payout settles: the requester, the payer and the beneficiary of the payment.
create function public.rpc_refund_parties(p_conversation text) returns table (org_id uuid, user_id uuid, receipt text, amount numeric)
language sql stable security invoker set search_path = '' as $$
  select r.org_id, u, p.mpesa_receipt, r.amount from private.refunds r join public.payments p on p.id = r.payment_id
  cross join lateral (values (r.requested_by), (p.payer_id), (p.beneficiary_id)) v(u)
  where r.payout_conversation_id = p_conversation and r.status = 'paid' group by r.org_id, u, p.mpesa_receipt, r.amount $$;
revoke execute on function public.rpc_refund_parties(text) from public, anon, authenticated;
grant execute on function public.rpc_refund_parties(text) to service_role;
