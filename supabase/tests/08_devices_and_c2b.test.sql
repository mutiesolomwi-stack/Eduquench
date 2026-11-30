do $$
declare org uuid := 'a0000000-0000-0000-0000-000000000001'; sysadm uuid := '00000000-0000-0000-0000-000000000001'; admin1 uuid := '00000000-0000-0000-0000-000000000002';
  teacher uuid := '00000000-0000-0000-0000-000000000003'; stud uuid := '00000000-0000-0000-0000-000000000004'; stud2 uuid := '00000000-0000-0000-0000-000000000005';
  stud10 uuid := '00000000-0000-0000-0000-000000000010'; outsider uuid := '00000000-0000-0000-0000-000000000008'; other_admin uuid := '00000000-0000-0000-0000-000000000007';
  cls uuid := 'c0000000-0000-0000-0000-000000000001'; ref text; ref10 text; r jsonb; ok boolean; n int; dev uuid; plan450 uuid; plan999 uuid; uid uuid; pay uuid;
  l1 bytea := extensions.digest('l1','sha256'); c1 bytea := extensions.digest('c1','sha256');
begin
  -- ---- device screen ----
  perform t.ok((select count(*) from public.rpc_my_devices(stud, extensions.digest('d1','sha256'))) = 2, 'student sees their active and pending devices');
  perform t.ok((select is_current from public.rpc_my_devices(stud, extensions.digest('d1','sha256')) where status = 'active'), 'the current device is marked');
  perform t.ok(not (select is_current from public.rpc_my_devices(stud, extensions.digest('d1','sha256')) where status = 'pending'), 'the other device is not');
  perform t.ok((select count(*) from public.rpc_my_devices(stud2, extensions.digest('d1','sha256'))) = 0, 'a student sees only their own devices');
  select device_id into dev from public.rpc_my_devices(stud, extensions.digest('d1','sha256')) where status = 'pending';
  ok := false; begin perform public.rpc_withdraw_device(stud2, dev); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'cannot withdraw someone else''s device request');
  ok := false; begin perform public.rpc_withdraw_device(stud, (select device_id from public.rpc_my_devices(stud, extensions.digest('d1','sha256')) where status = 'active')); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'the active device cannot be withdrawn by the student');
  perform public.rpc_withdraw_device(stud, dev);
  perform t.ok((select count(*) from public.rpc_my_devices(stud, extensions.digest('d1','sha256'))) = 1, 'withdrawn request disappears');
  perform t.ok(exists (select 1 from private.audit_log where action = 'device.withdrawn' and actor_id = stud), 'withdrawal is audited');

  -- ---- account references ----
  perform public.rpc_create_fee_plan(teacher, cls, 'per_session', 'C2B plan', 450, 1);
  select id into plan450 from public.fee_plans where name = 'C2B plan';
  ref := public.rpc_get_payment_ref(stud, cls);
  perform t.ok(ref ~ '^EQ[A-HJKMNP-Z2-9]{6}$', 'reference has the expected shape');
  perform t.ok(public.rpc_get_payment_ref(stud, cls) = ref, 'reference is stable');
  perform t.ok(public.rpc_get_payment_ref(stud2, cls) <> ref, 'each student has their own reference');
  perform t.ok(public.rpc_get_payment_ref(outsider, cls) is null, 'no reference for someone not enrolled');
  ref10 := public.rpc_get_payment_ref(stud10, cls);

  -- ---- validation ----
  perform t.ok(public.rpc_c2b_validate(ref, 450) = 'ok', 'valid reference and amount pass validation');
  perform t.ok(public.rpc_c2b_validate(ref, 451) = 'bad_amount', 'wrong amount fails validation');
  perform t.ok(public.rpc_c2b_validate('EQZZZZZZ', 450) = 'bad_account', 'unknown reference fails validation');

  -- ---- confirmation ----
  r := public.rpc_confirm_c2b('RCP0000001', 450, ref, '174379', true, l1, c1);
  perform t.ok(r->>'status' = 'confirmed' and (r->>'student')::uuid = stud, 'trusted payment with the right reference and amount is confirmed');
  perform t.ok(exists (select 1 from public.payments where mpesa_receipt = 'RCP0000001' and payer_id = stud and beneficiary_id = stud and amount = 450), 'payment row written');
  perform t.ok((select count(*) from public.entitlements e join public.payments p on p.id = e.payment_id where p.mpesa_receipt = 'RCP0000001') = 1, 'entitlement granted');
  perform t.ok((select count(*) from private.ledger_entries le join public.payments p on p.id = le.payment_id where p.mpesa_receipt = 'RCP0000001') = 3, 'ledger has collection, commission and school share');
  perform t.ok((select count(*) from private.access_credentials ac join public.payments p on p.id = ac.payment_id where p.mpesa_receipt = 'RCP0000001') = 1, 'access credentials issued');
  perform t.ok(public.rpc_confirm_c2b('RCP0000001', 450, ref, '174379', true, extensions.digest('l2','sha256'), c1)->>'status' = 'replay', 'a replayed receipt does nothing');
  perform t.ok((select count(*) from public.entitlements e join public.payments p on p.id = e.payment_id where p.mpesa_receipt = 'RCP0000001') = 1, 'replay did not add access');

  r := public.rpc_confirm_c2b('RCP0000002', 999, ref, '174379', true, extensions.digest('l3','sha256'), c1);
  perform t.ok(r->>'status' = 'held' and r->>'reason' = 'amount_mismatch', 'wrong amount is held, not granted');
  r := public.rpc_confirm_c2b('RCP0000003', 450, 'EQNOSUCH1', '174379', true, extensions.digest('l4','sha256'), c1);
  perform t.ok(r->>'status' = 'held' and r->>'reason' = 'unknown_reference', 'unknown reference is held');
  r := public.rpc_confirm_c2b('RCP0000004', 450, ref10, '174379', false, extensions.digest('l5','sha256'), c1);
  perform t.ok(r->>'status' = 'held' and r->>'reason' = 'untrusted_source', 'payment from an unlisted source is held');
  update public.enrollments set status = 'requested' where class_id = cls and student_id = stud10;
  r := public.rpc_confirm_c2b('RCP0000005', 450, ref10, '174379', true, extensions.digest('l6','sha256'), c1);
  perform t.ok(r->>'status' = 'held' and r->>'reason' = 'not_enrolled', 'a student no longer approved is held');
  update public.enrollments set status = 'approved' where class_id = cls and student_id = stud10;
  perform t.ok(not exists (select 1 from public.payments where mpesa_receipt in ('RCP0000002','RCP0000003','RCP0000004','RCP0000005')), 'held payments created no payment rows');
  perform t.ok(public.rpc_confirm_c2b('RCP0000002', 999, ref, '174379', true, extensions.digest('l3','sha256'), c1)->>'status' = 'replay', 'a held receipt is not held twice');

  -- ---- who sees held payments ----
  perform t.ok((select count(*) from public.rpc_open_unmatched(teacher)) = 0, 'teacher sees no held payments');
  perform t.ok((select count(*) from public.rpc_open_unmatched(stud)) = 0, 'student sees no held payments');
  perform t.ok((select count(*) from public.rpc_open_unmatched(other_admin)) = 0, 'another school''s admin sees nothing');
  perform t.ok((select count(*) from public.rpc_open_unmatched(admin1)) = 3, 'school admin sees their school''s three held payments');
  perform t.ok((select count(*) from public.rpc_open_unmatched(sysadm)) = 4, 'system admin also sees the unknown-reference one');

  -- ---- linking ----
  perform public.rpc_create_fee_plan(teacher, cls, 'per_session', 'Big plan', 999, 1);
  select id into plan999 from public.fee_plans where name = 'Big plan';
  select id into uid from private.unmatched_payments where receipt = 'RCP0000002';
  ok := false; begin perform public.rpc_link_unmatched(other_admin, uid, plan999, stud, l1, c1); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school''s admin cannot link');
  ok := false; begin perform public.rpc_link_unmatched(teacher, uid, plan999, stud, l1, c1); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a teacher cannot link');
  ok := false; begin perform public.rpc_link_unmatched(admin1, uid, plan450, stud, extensions.digest('x1','sha256'), c1); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'plan amount must equal the money received');
  ok := false; begin perform public.rpc_link_unmatched(admin1, uid, plan999, outsider, extensions.digest('x2','sha256'), c1); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'student must be approved in the plan''s class');
  perform public.rpc_link_unmatched(admin1, uid, plan999, stud, extensions.digest('x3','sha256'), c1);
  perform t.ok(exists (select 1 from public.payments where mpesa_receipt = 'RCP0000002' and beneficiary_id = stud), 'linked payment becomes a real payment');
  perform t.ok((select count(*) from public.entitlements e join public.payments p on p.id = e.payment_id where p.mpesa_receipt = 'RCP0000002') = 1, 'linking grants access');
  perform t.ok((select status from private.unmatched_payments where id = uid) = 'linked', 'held row marked linked');
  ok := false; begin perform public.rpc_link_unmatched(admin1, uid, plan999, stud, extensions.digest('x4','sha256'), c1); exception when others then ok := true; end;
  perform t.ok(ok, 'a held payment can be linked only once');
  select id into uid from private.unmatched_payments where receipt = 'RCP0000003';
  ok := false; begin perform public.rpc_link_unmatched(admin1, uid, plan450, stud, extensions.digest('x5','sha256'), c1); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a school admin cannot claim unknown-reference money');
  perform public.rpc_link_unmatched(sysadm, uid, plan450, stud2, extensions.digest('x6','sha256'), c1);
  perform t.ok((select org_id from private.unmatched_payments where id = uid) = org, 'system admin linking assigns the school');

  -- ---- refund flag ----
  select id into uid from private.unmatched_payments where receipt = 'RCP0000004';
  ok := false; begin perform public.rpc_mark_unmatched_refund(admin1, uid, ''); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'refund flag needs a note');
  ok := false; begin perform public.rpc_mark_unmatched_refund(teacher, uid, 'wrong source'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'teacher cannot flag a refund');
  perform public.rpc_mark_unmatched_refund(admin1, uid, 'paid from unlisted source, refund');
  perform t.ok((select status from private.unmatched_payments where id = uid) = 'refund_needed', 'refund flagged');
  perform t.ok((select count(*) from public.rpc_open_unmatched(admin1)) = 1, 'resolved payments leave the open list');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
