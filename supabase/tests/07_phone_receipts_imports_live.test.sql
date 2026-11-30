do $$
declare org uuid := 'a0000000-0000-0000-0000-000000000001'; admin1 uuid := '00000000-0000-0000-0000-000000000002';
  teacher uuid := '00000000-0000-0000-0000-000000000003'; stud uuid := '00000000-0000-0000-0000-000000000004';
  stud2 uuid := '00000000-0000-0000-0000-000000000005'; other_admin uuid := '00000000-0000-0000-0000-000000000007';
  cls uuid := 'c0000000-0000-0000-0000-000000000001'; ses uuid := '50000000-0000-0000-0000-000000000001';
  newu uuid := '00000000-0000-0000-0000-000000000021'; r jsonb; s text; ok boolean; n int; pay uuid; ent uuid;
  h1 bytea := extensions.digest('code-1', 'sha256'); h2 bytea := extensions.digest('code-2', 'sha256');
begin
  -- ---- phone one-time code ----
  insert into auth.users (id, email) values (newu, 'otp@x.test');
  perform public.rpc_complete_profile(newu, 'Otp User', '+254700111222', 'otp@x.test', null, null, false, null, null);
  perform t.ok((select phone_verified_at from public.profiles where id = newu) is null, 'a new profile starts unverified');
  r := public.rpc_start_phone_otp(newu, h1);
  perform t.ok(r->>'status' = 'sent' and r->>'phone' = '+254700111222', 'code is sent to the profile phone');
  perform t.ok(public.rpc_start_phone_otp(newu, h2)->>'status' = 'cooldown', 'a second code within a minute is refused');
  perform t.ok(public.rpc_verify_phone_otp(newu, h2) = 'wrong', 'wrong code is rejected');
  perform t.ok(public.rpc_verify_phone_otp(newu, h2) = 'wrong' and public.rpc_verify_phone_otp(newu, h2) = 'wrong' and public.rpc_verify_phone_otp(newu, h2) = 'wrong', 'wrong codes are counted');
  perform t.ok(public.rpc_verify_phone_otp(newu, h2) = 'locked', 'five wrong tries lock the code');
  perform t.ok(public.rpc_verify_phone_otp(newu, h1) = 'locked', 'even the right code is refused once locked');
  update private.phone_otps set created_at = now() - interval '2 minutes' where user_id = newu;
  r := public.rpc_start_phone_otp(newu, h1);
  perform t.ok(r->>'status' = 'sent', 'a new code can be requested after the cooldown');
  perform t.ok((select count(*) from private.phone_otps where user_id = newu and consumed_at is null) = 1, 'asking again kills the older code');
  update private.phone_otps set created_at = now() - interval '2 minutes' where user_id = newu;
  perform t.ok(public.rpc_start_phone_otp(newu, h1)->>'status' = 'sent', 'third code in the hour is allowed');
  update private.phone_otps set created_at = now() - interval '2 minutes' where user_id = newu;
  perform t.ok(public.rpc_start_phone_otp(newu, h1)->>'status' = 'limit', 'a fourth code in the hour is refused');
  perform t.ok(public.rpc_verify_phone_otp(newu, h1) = 'ok', 'the right code verifies the phone');
  perform t.ok((select phone_verified_at from public.profiles where id = newu) is not null, 'profile is marked verified');
  perform t.ok(public.rpc_verify_phone_otp(newu, h1) = 'none', 'a code works only once');
  perform t.ok(public.rpc_start_phone_otp(newu, h1)->>'status' = 'already_verified', 'verified phones are not texted again');
  perform public.rpc_complete_profile(newu, 'Otp User', '+254700111222', 'otp@x.test', null, null, false, null, null);
  perform t.ok((select phone_verified_at from public.profiles where id = newu) is not null, 'saving the same phone keeps it verified');
  perform public.rpc_complete_profile(newu, 'Otp User', '+254700333444', 'otp@x.test', null, null, false, null, null);
  perform t.ok((select phone_verified_at from public.profiles where id = newu) is null, 'changing the phone clears verification');
  -- expiry
  delete from private.phone_otps where user_id = newu;
  perform public.rpc_start_phone_otp(newu, h2);
  update private.phone_otps set expires_at = now() - interval '1 second' where user_id = newu and consumed_at is null;
  perform t.ok(public.rpc_verify_phone_otp(newu, h2) = 'expired', 'an old code expires');
  -- the stored value is a hash only
  perform t.ok(not exists (select 1 from private.phone_otps where code_hash = convert_to('code-1', 'utf8')), 'codes are stored as hashes');

  -- ---- pasted receipt lookup ----
  perform public.rpc_create_fee_plan(teacher, cls, 'per_session', 'Lookup plan', 300, 1);
  insert into private.payment_intents (org_id, payer_id, beneficiary_id, fee_plan_id, phone, amount, checkout_request_id)
    select org, stud, stud, id, '254712345678', 300, 'ws_CO_lookup' from public.fee_plans where name = 'Lookup plan';
  pay := public.rpc_confirm_payment((select id from private.payment_intents where checkout_request_id = 'ws_CO_lookup'), 'QWE1234ABC', 300, '254712345678',
    extensions.digest('lk', 'sha256'), extensions.digest('lc', 'sha256'));
  perform t.ok(pay is not null, 'fixture payment confirmed');
  r := public.rpc_lookup_receipt(stud, 'QWE1234ABC');
  perform t.ok((r->>'found')::boolean and (r->>'amount')::numeric = 300 and (r->>'for_self')::boolean, 'payer sees their own payment');
  perform t.ok(not (public.rpc_lookup_receipt(stud2, 'QWE1234ABC')->>'found')::boolean, 'someone else''s receipt looks like not found');
  perform t.ok(not (public.rpc_lookup_receipt(stud, 'ZZZ9999ZZZ')->>'found')::boolean, 'unknown receipt is not found');
  ok := false; begin perform public.rpc_lookup_receipt(stud, 'bad receipt'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'malformed receipt is refused');
  perform t.ok((select count(*) from public.entitlements e where e.payment_id = (select id from public.payments where mpesa_receipt = 'QWE1234ABC')) = 1, 'lookup created no extra entitlement');
  for n in 1..8 loop perform public.rpc_lookup_receipt(stud, 'ZZZ9999ZZZ'); end loop;
  ok := false; begin perform public.rpc_lookup_receipt(stud, 'ZZZ9999ZZZ'); exception when others then ok := sqlerrm = 'too_many_lookups'; end;
  perform t.ok(ok, 'lookups are rate limited to 10 an hour');

  -- ---- bulk invitation queue ----
  ok := false; begin perform public.rpc_queue_message(stud, cls, 'email', 'a@b.co', 'Join', 'body', 'k1'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'student cannot queue invitations');
  ok := false; begin perform public.rpc_queue_message(other_admin, cls, 'email', 'a@b.co', 'Join', 'body', 'k1'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school''s admin cannot queue invitations');
  perform t.ok(public.rpc_queue_message(teacher, cls, 'email', 'new1@x.test', 'Join', 'body', 'inv:1'), 'teacher queues an email invitation');
  perform t.ok(public.rpc_queue_message(teacher, cls, 'sms', '+254700000001', 'Join', 'body', 'inv:2'), 'teacher queues an SMS invitation');
  perform t.ok(not public.rpc_queue_message(teacher, cls, 'email', 'new1@x.test', 'Join', 'body', 'inv:1'), 'the same invitation is not queued twice');
  ok := false; begin perform public.rpc_queue_message(teacher, cls, 'email', 'not-an-email', 'Join', 'body', 'inv:3'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'bad email refused');
  ok := false; begin perform public.rpc_queue_message(teacher, cls, 'sms', '0700000001', 'Join', 'body', 'inv:4'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'bad phone refused');
  perform t.ok((select count(*) from public.rpc_claim_outbox(50) where channel = 'sms' and notification_id is null) = 1, 'worker can claim a message with no notification row');

  -- ---- Google connection and meeting link ----
  perform public.rpc_save_integration(teacher, 'google', 'v1.enc.token', 'teach@x.test');
  perform t.ok(public.rpc_get_integration(teacher, 'google')->>'token' = 'v1.enc.token', 'integration token round trips');
  perform public.rpc_save_integration(teacher, 'google', 'v1.enc.token2', 'teach@x.test');
  perform t.ok(public.rpc_get_integration(teacher, 'google')->>'token' = 'v1.enc.token2', 'reconnecting replaces the token');
  perform t.ok(public.rpc_get_integration(stud, 'google') is null, 'no integration for someone who never connected');
  ok := false; begin perform public.rpc_set_meeting(stud, ses, 'https://meet.google.com/aaa-bbbb-ccc', 'evt1'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'student cannot set a meeting link');
  ok := false; begin perform public.rpc_set_meeting(teacher, ses, 'http://meet.google.com/x', 'evt1'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'meeting link must be https');
  perform public.rpc_set_meeting(teacher, ses, 'https://meet.google.com/aaa-bbbb-ccc', 'evt1');
  perform t.ok(public.rpc_meeting_url(ses) = 'https://meet.google.com/aaa-bbbb-ccc', 'teacher sets the meeting link');
  perform public.rpc_delete_integration(teacher, 'google');
  perform t.ok(public.rpc_get_integration(teacher, 'google') is null, 'disconnect removes the token');

  -- ---- live roster ----
  ok := false; begin perform * from public.rpc_live_roster(stud, ses); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'student cannot read the roster');
  ok := false; begin perform * from public.rpc_live_roster(other_admin, ses); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school cannot read the roster');
  perform t.ok((select count(*) from public.rpc_live_roster(teacher, ses) where student_id = stud) = 1, 'teacher sees enrolled students');
  perform t.ok(not exists (select 1 from public.rpc_live_roster(teacher, ses) r2 where r2.student_id = other_admin), 'roster lists only enrolled students');

  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;

-- ---- realtime channel authorisation ----
do $$
declare stud uuid := '00000000-0000-0000-0000-000000000004'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  other_admin uuid := '00000000-0000-0000-0000-000000000007'; ses uuid := '50000000-0000-0000-0000-000000000001'; n int;
begin
  insert into realtime.messages (topic, extension) values ('student:' || stud, 'broadcast'), ('student:' || teacher, 'broadcast'),
    ('session:' || ses, 'broadcast'), ('session:not-a-uuid', 'broadcast'), ('other:x', 'broadcast'), ('student:' || stud, 'presence');
  perform set_config('request.jwt.claim.sub', stud::text, true); set local role authenticated;
  perform set_config('realtime.topic', 'student:' || stud, true);
  select count(*) into n from realtime.messages where topic = 'student:' || stud and extension = 'broadcast'; reset role;
  perform t.ok(n = 1, 'student reads their own channel');
  perform set_config('request.jwt.claim.sub', stud::text, true); set local role authenticated;
  perform set_config('realtime.topic', 'student:' || teacher, true);
  select count(*) into n from realtime.messages where topic = current_setting('realtime.topic') and extension = 'broadcast'; reset role;
  perform t.ok(n = 0, 'student cannot read another user''s channel');
  perform set_config('request.jwt.claim.sub', stud::text, true); set local role authenticated;
  perform set_config('realtime.topic', 'session:' || ses, true);
  select count(*) into n from realtime.messages where topic = current_setting('realtime.topic') and extension = 'broadcast'; reset role;
  perform t.ok(n = 0, 'student cannot read a session channel');
  perform set_config('request.jwt.claim.sub', teacher::text, true); set local role authenticated;
  perform set_config('realtime.topic', 'session:' || ses, true);
  select count(*) into n from realtime.messages where topic = current_setting('realtime.topic') and extension = 'broadcast'; reset role;
  perform t.ok(n = 1, 'class teacher reads the session channel');
  perform set_config('request.jwt.claim.sub', other_admin::text, true); set local role authenticated;
  perform set_config('realtime.topic', 'session:' || ses, true);
  select count(*) into n from realtime.messages where topic = current_setting('realtime.topic') and extension = 'broadcast'; reset role;
  perform t.ok(n = 0, 'another school''s admin cannot read the session channel');
  perform set_config('request.jwt.claim.sub', teacher::text, true); set local role authenticated;
  perform set_config('realtime.topic', 'session:not-a-uuid', true);
  select count(*) into n from realtime.messages where topic = current_setting('realtime.topic') and extension = 'broadcast'; reset role;
  perform t.ok(n = 0, 'a malformed session topic is refused, not an error');
  perform set_config('request.jwt.claim.sub', stud::text, true); set local role authenticated;
  begin insert into realtime.messages (topic, extension) values ('student:' || stud, 'broadcast'); reset role; raise exception 'FAIL: client inserted';
  exception when insufficient_privilege then reset role; end;
  perform t.ok(true, 'clients cannot broadcast');
end $$;
