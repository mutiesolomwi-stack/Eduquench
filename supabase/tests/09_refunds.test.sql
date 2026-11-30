do $$
declare sysadm uuid := '00000000-0000-0000-0000-000000000001'; sys2 uuid := '00000000-0000-0000-0000-000000000030';
  admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  stud uuid := '00000000-0000-0000-0000-000000000004'; stud2 uuid := '00000000-0000-0000-0000-000000000005'; other_admin uuid := '00000000-0000-0000-0000-000000000007';
  pay1 uuid; pay2 uuid; rf uuid; rf2 uuid; ok boolean; n int; unm uuid;
begin
  insert into auth.users (id, email) values (sys2, 'sys2@x.test');
  insert into public.memberships (user_id, org_id, role) values (sys2, null, 'system_admin');
  select id into pay1 from public.payments where mpesa_receipt = 'RCP0000001';   -- 450, from test 08
  select id into pay2 from public.payments where mpesa_receipt = 'RCP0000002';   -- 999, linked in test 08
  perform t.ok(pay1 is not null and pay2 is not null, 'payments from the earlier test exist');

  -- ---- requesting ----
  ok := false; begin perform public.rpc_request_refund(stud, pay1, 100, 'x'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a refund needs a reason');
  ok := false; begin perform public.rpc_request_refund(stud, pay1, 451, 'paid twice'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'cannot refund more than was paid');
  ok := false; begin perform public.rpc_request_refund(stud2, pay1, 450, 'not mine'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another student cannot request a refund of this payment');
  ok := false; begin perform public.rpc_request_refund(other_admin, pay1, 450, 'not my school'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school''s admin cannot request it');
  rf := public.rpc_request_refund(stud, pay1, 450, 'enrolled in the wrong class');
  perform t.ok((select status from private.refunds where id = rf) = 'requested', 'student request waits for the teacher');
  ok := false; begin perform public.rpc_request_refund(admin1, pay1, 450, 'again'); exception when unique_violation then ok := true; end;
  perform t.ok(ok, 'only one open refund per payment');

  -- ---- who sees it, and which buttons ----
  perform t.ok((select count(*) from public.rpc_refunds_for(stud)) = 1, 'the student sees their refund');
  perform t.ok((select count(*) from public.rpc_refunds_for(stud2)) = 0, 'another student sees none');
  perform t.ok((select count(*) from public.rpc_refunds_for(other_admin)) = 0, 'another school sees none');
  perform t.ok((select count(*) from public.rpc_refunds_for(admin1)) = 1, 'school admin sees their school''s refund');
  perform t.ok((select can_teacher_decide from public.rpc_refunds_for(teacher)), 'teacher can decide the first step');
  perform t.ok(not (select can_teacher_decide from public.rpc_refunds_for(stud)), 'student cannot');
  perform t.ok(not (select can_final_decide from public.rpc_refunds_for(sysadm)), 'final approval is not offered before the teacher');
  perform t.ok((select payout_phone from public.rpc_refunds_for(stud)) is null, 'payout phone is hidden from non-system admins');

  -- ---- order of approvals ----
  ok := false; begin perform public.rpc_refund_final_decide(sysadm, rf, true, null); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'final approval cannot skip the teacher');
  ok := false; begin perform public.rpc_refund_teacher_decide(admin1, rf, true, null); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a school admin cannot give the teacher approval');
  ok := false; begin perform public.rpc_refund_teacher_decide(teacher, rf, false, ''); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a rejection needs a note');
  perform public.rpc_refund_teacher_decide(teacher, rf, true, null);
  perform t.ok((select status from private.refunds where id = rf) = 'teacher_approved', 'teacher approval recorded');
  ok := false; begin perform public.rpc_refund_teacher_decide(teacher, rf, true, null); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'the teacher step cannot be repeated');
  ok := false; begin perform public.rpc_refund_final_decide(teacher, rf, true, null); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a teacher cannot give final approval');
  ok := false; begin perform public.rpc_refund_mark_paid(sysadm, rf, 'ABCDEFGH12'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'cannot pay out before final approval');
  perform t.ok((select can_final_decide from public.rpc_refunds_for(sysadm)), 'system admin is now offered final approval');
  perform public.rpc_refund_final_decide(sysadm, rf, true, null);
  perform t.ok((select status from private.refunds where id = rf) = 'approved', 'final approval recorded');

  -- ---- payout ----
  ok := false; begin perform public.rpc_refund_mark_paid(admin1, rf, 'ABCDEFGH12'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'only a system admin records the payout');
  ok := false; begin perform public.rpc_refund_mark_paid(sysadm, rf, 'short'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'payout reference is validated');
  perform public.rpc_refund_mark_paid(sysadm, rf, 'abcdefgh12');
  perform t.ok((select status from private.refunds where id = rf) = 'paid' and (select paid_reference from private.refunds where id = rf) = 'ABCDEFGH12', 'paid with a normalised reference');
  perform t.ok((select state from public.payments where id = pay1) = 'refunded', 'a full refund marks the payment refunded');
  perform t.ok((select status from public.entitlements where payment_id = pay1) = 'revoked', 'a full refund revokes access');
  perform t.ok((select sum(amount) from private.ledger_entries where payment_id = pay1 and kind = 'reversal') = -450, 'ledger gets a reversal entry');
  ok := false; begin perform public.rpc_refund_mark_paid(sysadm, rf, 'ABCDEFGH13'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a refund is paid once');
  ok := false; begin perform public.rpc_request_refund(stud, pay1, 10, 'again after refund'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a refunded payment cannot be refunded again');

  -- ---- separation of duties and partial refunds ----
  rf := public.rpc_request_refund(sys2, pay2, 100, 'partial: duplicate session');
  perform public.rpc_refund_teacher_decide(teacher, rf, true, null);
  ok := false; begin perform public.rpc_refund_final_decide(sys2, rf, true, null); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'the requester cannot give final approval to their own request');
  perform public.rpc_refund_final_decide(sysadm, rf, true, null);
  perform public.rpc_refund_mark_paid(sysadm, rf, 'PARTIAL0001');
  perform t.ok((select state from public.payments where id = pay2) = 'matched' and (select status from public.entitlements where payment_id = pay2) = 'active', 'a partial refund keeps access');
  ok := false; begin perform public.rpc_request_refund(stud, pay2, 900, 'too much'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'the refunded part is not available again (999 - 100 = 899)');
  rf2 := public.rpc_request_refund(teacher, pay2, 899, 'teacher refunds the rest');
  perform t.ok((select status from private.refunds where id = rf2) = 'teacher_approved', 'a teacher''s own request counts as the first approval');
  ok := false; begin perform public.rpc_refund_final_decide(sysadm, rf2, false, ''); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'final rejection needs a note');
  perform public.rpc_refund_final_decide(sysadm, rf2, false, 'student attended most sessions');
  perform t.ok((select status from private.refunds where id = rf2) = 'rejected', 'final rejection recorded');
  perform t.ok(public.rpc_request_refund(stud, pay2, 899, 'asking again') is not null, 'a rejected refund can be asked for again');

  -- ---- held Paybill money flagged for refund ----
  perform t.ok((select count(*) from public.rpc_refund_owed(sysadm)) = 1, 'system admin sees held money owed back');
  perform t.ok((select count(*) from public.rpc_refund_owed(admin1)) = 0, 'school admin does not');
  select id into unm from private.unmatched_payments where status = 'refund_needed';
  ok := false; begin perform public.rpc_unmatched_mark_refunded(admin1, unm, 'ABCDEFGH99'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'only a system admin records that held money was paid back');
  perform public.rpc_unmatched_mark_refunded(sysadm, unm, 'ABCDEFGH99');
  perform t.ok((select status from private.unmatched_payments where id = unm) = 'refunded', 'held money marked refunded');
  perform t.ok((select count(*) from public.rpc_refund_owed(sysadm)) = 0, 'nothing owed any more');

  perform t.ok((select count(*) from private.audit_log where action like 'refund.%') >= 8, 'every step is audited');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
