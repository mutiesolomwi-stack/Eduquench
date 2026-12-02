do $$
declare org uuid := 'a0000000-0000-0000-0000-000000000001'; sysadm uuid := '00000000-0000-0000-0000-000000000001'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  admin1 uuid := '00000000-0000-0000-0000-000000000002'; stud uuid := '00000000-0000-0000-0000-000000000004'; cls uuid := 'c0000000-0000-0000-0000-000000000001';
  rfA uuid; rfB uuid; rfC uuid; payA uuid; payB uuid; payC uuid; ok boolean; j jsonb; res text;
begin
  perform public.rpc_create_fee_plan(teacher, cls, 'per_session', 'Payout plan', 500, 1);
  -- three payments with a payout phone
  insert into private.payment_intents (org_id, payer_id, beneficiary_id, fee_plan_id, phone, amount, checkout_request_id)
    select org, stud, stud, id, '254712345678', 500, 'ws_CO_po' || n from public.fee_plans, generate_series(1, 3) n where name = 'Payout plan';
  perform public.rpc_confirm_payment((select id from private.payment_intents where checkout_request_id = 'ws_CO_po1'), 'PAYOUTAAA1', 500, '254712345678', extensions.digest('pa1', 'sha256'), extensions.digest('pc1', 'sha256'));
  perform public.rpc_confirm_payment((select id from private.payment_intents where checkout_request_id = 'ws_CO_po2'), 'PAYOUTBBB2', 500, '254712345678', extensions.digest('pa2', 'sha256'), extensions.digest('pc2', 'sha256'));
  perform public.rpc_confirm_payment((select id from private.payment_intents where checkout_request_id = 'ws_CO_po3'), 'PAYOUTCCC3', 500, '254712345678', extensions.digest('pa3', 'sha256'), extensions.digest('pc3', 'sha256'));
  select id into payA from public.payments where mpesa_receipt = 'PAYOUTAAA1'; select id into payB from public.payments where mpesa_receipt = 'PAYOUTBBB2'; select id into payC from public.payments where mpesa_receipt = 'PAYOUTCCC3';
  rfA := public.rpc_request_refund(teacher, payA, 500, 'double payment'); rfB := public.rpc_request_refund(teacher, payB, 200, 'partial'); rfC := public.rpc_request_refund(teacher, payC, 500, 'wrong class');

  ok := false; begin perform public.rpc_refund_payout_begin(sysadm, rfA, 'conv-aaaaaaaaaaaaaaaa'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'cannot pay out a refund that is not fully approved');
  perform public.rpc_refund_final_decide(sysadm, rfA, true, null); perform public.rpc_refund_final_decide(sysadm, rfB, true, null); perform public.rpc_refund_final_decide(sysadm, rfC, true, null);

  ok := false; begin perform public.rpc_refund_payout_begin(admin1, rfA, 'conv-aaaaaaaaaaaaaaaa'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a school admin cannot start a payout');
  ok := false; begin perform public.rpc_refund_payout_begin(teacher, rfA, 'conv-aaaaaaaaaaaaaaaa'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a teacher cannot start a payout');
  ok := false; begin perform public.rpc_refund_payout_begin(sysadm, rfA, 'x'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a malformed conversation id is refused');

  -- ---- success ----
  j := public.rpc_refund_payout_begin(sysadm, rfA, 'conv-aaaaaaaaaaaaaaaa');
  perform t.ok((j->>'amount')::numeric = 500 and j->>'phone' = '254712345678', 'begin returns the amount and the payer''s phone');
  perform t.ok((select payout_state from private.refunds where id = rfA) = 'sending', 'state is sending');
  ok := false; begin perform public.rpc_refund_payout_begin(sysadm, rfA, 'conv-aaaaaaaaaaaaaaab'); exception when others then ok := sqlstate = '55000'; end;
  perform t.ok(ok, 'a second attempt while one is open is refused');
  ok := false; begin perform public.rpc_refund_mark_paid(sysadm, rfA, 'MANUAL12345'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'manual mark-paid is blocked while an automatic payout is in progress');
  perform t.ok(public.rpc_refund_payout_result('conv-nope-nope-nope-1', true, 'SLK1234567', 500, '0', 'ok', true) = 'unknown_conversation', 'an unknown conversation is ignored');
  res := public.rpc_refund_payout_result('conv-aaaaaaaaaaaaaaaa', true, 'SLK1234567', 500, '0', 'ok', false);
  perform t.ok(res = 'untrusted' and (select status from private.refunds where id = rfA) = 'approved' and (select payout_state from private.refunds where id = rfA) = 'unknown', 'a result from an unlisted address does not pay anything and holds the refund');
  perform public.rpc_refund_payout_reset(sysadm, rfA, 'checked the statement, nothing was sent');
  j := public.rpc_refund_payout_begin(sysadm, rfA, 'conv-aaaaaaaaaaaaaaac');
  perform t.ok((select payout_attempts from private.refunds where id = rfA) = 2, 'second attempt counted');
  res := public.rpc_refund_payout_result('conv-aaaaaaaaaaaaaaac', true, 'SLK1234567', 499, '0', 'ok', true);
  perform t.ok(res = 'mismatch' and (select status from private.refunds where id = rfA) = 'approved', 'a result with the wrong amount does not pay and holds the refund');
  perform public.rpc_refund_payout_reset(sysadm, rfA, 'wrong amount reported; statement shows nothing sent');
  j := public.rpc_refund_payout_begin(sysadm, rfA, 'conv-aaaaaaaaaaaaaaad');
  res := public.rpc_refund_payout_result('conv-aaaaaaaaaaaaaaad', true, 'SLK1234567', 500, '0', 'ok', true);
  perform t.ok(res = 'paid', 'a trusted, matching result pays');
  perform t.ok((select status from private.refunds where id = rfA) = 'paid' and (select paid_reference from private.refunds where id = rfA) = 'SLK1234567' and (select payout_state from private.refunds where id = rfA) = 'succeeded', 'refund is paid with the M-Pesa receipt');
  perform t.ok((select state from public.payments where id = payA) = 'refunded' and (select status from public.entitlements where payment_id = payA) = 'revoked', 'full refund revokes access');
  perform t.ok((select sum(amount) from private.ledger_entries where payment_id = payA and kind = 'reversal') = -500, 'ledger reversal written');
  res := public.rpc_refund_payout_result('conv-aaaaaaaaaaaaaaad', true, 'SLK1234567', 500, '0', 'ok', true);
  perform t.ok(res = 'replay', 'a repeated callback changes nothing');
  perform t.ok((select count(*) from private.ledger_entries where payment_id = payA and kind = 'reversal') = 1, 'no second ledger entry from the repeat');
  perform t.ok(exists (select 1 from private.audit_log where action = 'refund.payout_duplicate' and entity_id = rfA::text), 'a repeat success is flagged in the audit log');

  -- ---- failure and retry ----
  j := public.rpc_refund_payout_begin(sysadm, rfB, 'conv-bbbbbbbbbbbbbbbb');
  res := public.rpc_refund_payout_result('conv-bbbbbbbbbbbbbbbb', false, null, null, '2001', 'The initiator information is invalid.', true);
  perform t.ok(res = 'failed' and (select payout_state from private.refunds where id = rfB) = 'failed' and (select status from private.refunds where id = rfB) = 'approved', 'a failed result leaves the refund approved and retryable');
  perform t.ok((select payout_failure from private.refunds where id = rfB) like '2001%', 'the failure reason is kept');
  perform t.ok((select failure from public.rpc_refund_payouts(sysadm) where refund_id = rfB) like '2001%' and (select count(*) from public.rpc_refund_payouts(admin1)) = 0, 'only system admins see payout states');
  j := public.rpc_refund_payout_begin(sysadm, rfB, 'conv-bbbbbbbbbbbbbbbc');
  perform public.rpc_refund_payout_rejected(sysadm, rfB, 'Daraja said no');
  perform t.ok((select payout_state from private.refunds where id = rfB) = 'failed', 'a refused request is a failure');
  j := public.rpc_refund_payout_begin(sysadm, rfB, 'conv-bbbbbbbbbbbbbbbd');
  perform t.ok((select payout_attempts from private.refunds where id = rfB) = 3, 'retries are counted');

  -- ---- no answer ----
  res := public.rpc_refund_payout_timeout('conv-bbbbbbbbbbbbbbbd');
  perform t.ok(res = 'unknown' and (select payout_state from private.refunds where id = rfB) = 'unknown', format('a timeout holds the refund as unknown (got %s / %s)', res, (select payout_state from private.refunds where id = rfB)));
  ok := false; begin perform public.rpc_refund_payout_begin(sysadm, rfB, 'conv-bbbbbbbbbbbbbbbe'); exception when others then ok := sqlstate = '55000'; end;
  perform t.ok(ok, 'an unknown payout is never re-sent automatically');
  ok := false; begin perform public.rpc_refund_payout_reset(sysadm, rfB, ' '); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'resetting needs a reason');
  ok := false; begin perform public.rpc_refund_payout_reset(admin1, rfB, 'x'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'only a system admin can reset');
  res := public.rpc_refund_payout_result('conv-bbbbbbbbbbbbbbbd', true, 'SLK7654321', 200, '0', 'ok', true);
  perform t.ok(res = 'paid' and (select status from private.refunds where id = rfB) = 'paid', 'a late success after a timeout still settles it');
  perform t.ok((select state from public.payments where id = payB) = 'matched', 'a partial refund keeps the payment active');

  -- manual record after an unknown outcome is allowed, and a late callback then flags a possible double payment
  j := public.rpc_refund_payout_begin(sysadm, rfC, 'conv-cccccccccccccccc');
  perform public.rpc_refund_payout_uncertain(sysadm, rfC);
  perform t.ok((select payout_state from private.refunds where id = rfC) = 'unknown', 'a network error while sending holds the refund');
  perform public.rpc_refund_mark_paid(sysadm, rfC, 'MANUAL98765');
  perform t.ok((select status from private.refunds where id = rfC) = 'paid', 'an admin can record the payout by hand after finding it on the statement');
  res := public.rpc_refund_payout_result('conv-cccccccccccccccc', true, 'SLK0000999', 500, '0', 'ok', true);
  perform t.ok(res = 'replay'
    and exists (select 1 from private.audit_log where action = 'refund.payout_duplicate' and entity_id = rfC::text), 'a late automatic success after a manual record is flagged as a possible double payment');
  ok := false; begin perform public.rpc_refund_payout_begin(sysadm, rfC, 'conv-cccccccccccccccd'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a paid refund cannot be paid out again');

  perform t.ok((select count(*) from public.rpc_refund_parties('conv-aaaaaaaaaaaaaaad')) >= 1 and (select count(*) from public.rpc_refund_parties('conv-cccccccccccccccd')) = 0, 'parties are listed only for a settled payout');
  perform t.ok((select count(*) from private.audit_log where action in ('refund.payout_started')) >= 6 and exists (select 1 from private.audit_log where action = 'refund.payout_failed') and exists (select 1 from private.audit_log where action = 'refund.payout_reset'), 'every step is audited');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
