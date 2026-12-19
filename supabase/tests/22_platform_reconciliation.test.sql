do $$
declare admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003'; s4 uuid := '00000000-0000-0000-0000-000000000004'; s9 uuid := '00000000-0000-0000-0000-000000000009';
  s5 uuid := '00000000-0000-0000-0000-000000000005'; o_admin uuid := '00000000-0000-0000-0000-000000000007';
  org uuid := 'a0000000-0000-0000-0000-000000000001'; cls uuid := 'c0000000-0000-0000-0000-000000000001';
  e4 uuid; e9 uuid; sess uuid; sess2 uuid; sess3 uuid; live uuid; r jsonb; ok boolean; n int; p2 uuid; p3 uuid; fl uuid; st text; conf text; t0 timestamptz;
  nm9 text;
begin
  update public.enrollments set status = 'approved' where class_id = cls and student_id in (s4, s9);
  update public.enrollments set status = 'requested' where class_id = cls and student_id = s5;
  select id into e4 from public.enrollments where class_id = cls and student_id = s4; select id into e9 from public.enrollments where class_id = cls and student_id = s9;
  update public.profiles set email = 'amina@example.com' where id = s4; update public.profiles set email = 'other9@example.com' where id = s9;
  select full_name into nm9 from public.profiles where id = s9;
  t0 := now() - interval '3 hours';

  insert into public.sessions (org_id, class_id, title, starts_at, ends_at, status) values (org, cls, 'Live one', now(), now() + interval '1 hour', 'live') returning id into live;
  ok := false; begin perform public.rpc_platform_store(live, '[]'::jsonb); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a session that has not ended cannot be reconciled');

  -- Session 1: one hour, s4 present in Eduquench (join + a heartbeat every 5 minutes), s9 absent.
  insert into public.sessions (org_id, class_id, title, starts_at, ends_at, status, meeting_url, meeting_organizer)
    values (org, cls, 'Maths 1', t0, t0 + interval '1 hour', 'ended', 'https://meet.google.com/abc-defg-hij', teacher) returning id into sess;
  insert into public.attendance_events (org_id, session_id, enrollment_id, student_id, type, occurred_at)
    select org, sess, e4, s4, case when g = 0 then 'join' else 'heartbeat' end::public.event_type, t0 + make_interval(mins => g * 5) from generate_series(0, 12) g;
  r := public.rpc_platform_store(sess, jsonb_build_array(
    jsonb_build_object('id', 'p1', 'kind', 'signed_in', 'user', 'users/111', 'name', 'Amina O', 'email', 'Amina@Example.com', 'joined', t0, 'left', t0 + interval '1 hour', 'seconds', 3600),
    jsonb_build_object('id', 'p2', 'kind', 'signed_in', 'user', 'users/222', 'name', 'Mystery', 'joined', t0 + interval '2 minutes', 'left', t0 + interval '52 minutes', 'seconds', 3000),
    jsonb_build_object('id', 'p3', 'kind', 'signed_in', 'user', 'users/333', 'name', nm9, 'joined', t0, 'left', t0 + interval '1 hour', 'seconds', 3600),
    jsonb_build_object('id', 'p4', 'kind', 'anonymous', 'name', 'Guest', 'joined', t0, 'left', t0 + interval '10 minutes', 'seconds', 600)));
  perform t.ok((r->>'participants')::int = 4 and (r->>'matched')::int = 1, format('four stored, one matched by email (got %s)', r));
  perform t.ok((select match_method from public.platform_participants where session_id = sess and external_id = 'p1') = 'email' and
               (select enrollment_id from public.platform_participants where session_id = sess and external_id = 'p1') = e4, 'the email match is case-insensitive and goes to the right enrollment');
  perform t.ok((select enrollment_id from public.platform_participants where session_id = sess and external_id = 'p3') is null, 'a participant whose display name equals a student''s name is NOT matched by name');
  perform t.ok((select count(*) from public.attendance_events where session_id = sess and enrollment_id = e4 and type in ('platform_join', 'platform_leave')) = 2, 'platform join and leave events written');
  select confidence::text, computed_status::text into conf, st from public.attendance_records where session_id = sess and enrollment_id = e4;
  perform t.ok(conf = 'high' and st = 'verified_present', format('platform data lifts confidence, status unchanged (%s, %s)', conf, st));
  perform t.ok(not exists (select 1 from public.reconciliation_flags where session_id = sess), 'agreeing data raises no flag; an absent student with no platform match raises none');
  -- storing the same list again changes nothing
  perform public.rpc_platform_store(sess, jsonb_build_array(jsonb_build_object('id', 'p1', 'kind', 'signed_in', 'user', 'users/111', 'email', 'amina@example.com', 'joined', t0, 'left', t0 + interval '1 hour', 'seconds', 3600)));
  perform t.ok((select count(*) from public.platform_participants where session_id = sess) = 4 and (select count(*) from public.attendance_events where session_id = sess and enrollment_id = e4 and type = 'platform_join') = 1, 'storing again is idempotent');

  -- Teacher matching
  select id into p2 from public.platform_participants where session_id = sess and external_id = 'p2';
  perform t.ok((select count(*) from public.rpc_platform_unmatched(teacher, sess)) = 3 and (select count(*) from public.rpc_platform_unmatched(s4, sess)) = 0 and (select count(*) from public.rpc_platform_unmatched(o_admin, sess)) = 0, 'only class staff see the unmatched list');
  ok := false; begin perform public.rpc_platform_match(s4, p2, s9, true); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a student cannot match participants');
  ok := false; begin perform public.rpc_platform_match(o_admin, p2, s9, true); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school cannot match participants');
  ok := false; begin perform public.rpc_platform_match(teacher, p2, s5, true); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'cannot match to a student who is not approved in this class');
  r := public.rpc_platform_match(teacher, p2, s9, true);
  perform t.ok((select match_method from public.platform_participants where id = p2) = 'teacher' and exists (select 1 from public.platform_identities where platform_user = 'users/222' and student_id = s9), 'teacher match is recorded and the Google account remembered');
  ok := false; begin perform public.rpc_platform_match(teacher, p2, s4, false); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a participant can only be matched once');
  -- s9 now has 3000 s on the platform (>= 75%) but no Eduquench evidence: flagged, record waits for review
  select id into fl from public.reconciliation_flags where session_id = sess and enrollment_id = e9 and resolved_at is null;
  perform t.ok(fl is not null and (select kind from public.reconciliation_flags where id = fl) = 'platform_only', 'platform shows presence that Eduquench never saw: flagged platform_only');
  perform t.ok((select computed_status::text from public.attendance_records where session_id = sess and enrollment_id = e9) = 'pending_review', 'the record waits as pending_review');
  perform t.ok((select count(*) from public.rpc_reconciliation_flags(teacher)) >= 1 and (select count(*) from public.rpc_reconciliation_flags(s4)) = 0 and (select count(*) from public.rpc_reconciliation_flags(o_admin)) = 0, 'only staff see flags');
  ok := false; begin perform public.rpc_reconciliation_resolve(s4, fl, 'I say it is fine'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a student cannot resolve a flag');
  ok := false; begin perform public.rpc_reconciliation_resolve(teacher, fl, 'x'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'resolving needs a note');
  perform public.rpc_reconciliation_resolve(teacher, fl, 'Student was on a school tablet without Eduquench open');
  perform t.ok((select computed_status::text from public.attendance_records where session_id = sess and enrollment_id = e9) = 'absent', 'after resolving, the computed status is back to what the evidence says (the teacher can then override it)');
  perform t.ok(exists (select 1 from private.audit_log where action = 'platform.flag_resolved' and entity_id = fl::text) and exists (select 1 from private.audit_log where action = 'platform.matched'), 'matching and resolving are audited');
  ok := false; begin perform public.rpc_reconciliation_resolve(teacher, fl, 'again please'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a resolved flag cannot be resolved twice');

  -- Session 2: remembered account matches without email; s4 has Eduquench evidence but nobody matched to them
  insert into public.sessions (org_id, class_id, title, starts_at, ends_at, status) values (org, cls, 'Maths 2', t0 + interval '1 day', t0 + interval '1 day 1 hour', 'ended') returning id into sess2;
  insert into public.attendance_events (org_id, session_id, enrollment_id, student_id, type, occurred_at)
    select org, sess2, e4, s4, case when g = 0 then 'join' else 'heartbeat' end::public.event_type, t0 + interval '1 day' + make_interval(mins => g * 5) from generate_series(0, 12) g;
  r := public.rpc_platform_store(sess2, jsonb_build_array(jsonb_build_object('id', 'q1', 'kind', 'signed_in', 'user', 'users/222', 'name', 'Mystery', 'joined', t0 + interval '1 day', 'left', t0 + interval '1 day 1 hour', 'seconds', 3500)));
  perform t.ok((select match_method from public.platform_participants where session_id = sess2) = 'linked_account', 'a remembered Google account matches by itself next time');
  select id into fl from public.reconciliation_flags where session_id = sess2 and enrollment_id = e4 and resolved_at is null;
  perform t.ok(fl is not null and (select kind from public.reconciliation_flags where id = fl) = 'not_in_meeting', 'Eduquench evidence but no one in the meeting matched to this student: flagged not_in_meeting');
  perform t.ok((select computed_status::text from public.attendance_records where session_id = sess2 and enrollment_id = e4) = 'pending_review', 'and held for review');
  insert into public.platform_participants (org_id, session_id, external_id, kind, display_name, joined_at, left_at, seconds_present)
    values (org, sess2, 'q2', 'signed_in', 'Amina phone', t0 + interval '1 day', t0 + interval '1 day 1 hour', 3400) returning id into p3;
  perform public.rpc_platform_match(teacher, p3, s4, false);
  perform t.ok(exists (select 1 from public.reconciliation_flags where id = fl and resolved_at is not null and resolution like 'A matching participant%'), 'matching the student later withdraws the not_in_meeting flag');
  perform t.ok((select computed_status::text from public.attendance_records where session_id = sess2 and enrollment_id = e4) = 'verified_present', 'and the record is back to verified_present');

  -- Session 3: matched but only 10 minutes on the platform
  insert into public.sessions (org_id, class_id, title, starts_at, ends_at, status) values (org, cls, 'Maths 3', t0 + interval '2 days', t0 + interval '2 days 1 hour', 'ended') returning id into sess3;
  insert into public.attendance_events (org_id, session_id, enrollment_id, student_id, type, occurred_at)
    select org, sess3, e4, s4, case when g = 0 then 'join' else 'heartbeat' end::public.event_type, t0 + interval '2 days' + make_interval(mins => g * 5) from generate_series(0, 12) g;
  perform public.rpc_platform_store(sess3, jsonb_build_array(jsonb_build_object('id', 'r1', 'kind', 'signed_in', 'user', 'users/111', 'email', 'amina@example.com', 'joined', t0 + interval '2 days', 'left', t0 + interval '2 days 10 minutes', 'seconds', 600)));
  perform t.ok((select kind from public.reconciliation_flags where session_id = sess3 and enrollment_id = e4 and resolved_at is null) = 'short_stay', 'verified in Eduquench but 10 of 60 minutes on the platform: flagged short_stay');
  perform t.ok(not exists (select 1 from public.reconciliation_flags where session_id = sess3 and enrollment_id = e9), 'a matched-nobody student who was absent anyway is not flagged');

  -- No one matched at all: no judgement is made (matching probably does not work for this meeting)
  insert into public.sessions (org_id, class_id, title, starts_at, ends_at, status) values (org, cls, 'Maths 4', t0 + interval '3 days', t0 + interval '3 days 1 hour', 'ended') returning id into sess3;
  insert into public.attendance_events (org_id, session_id, enrollment_id, student_id, type, occurred_at)
    select org, sess3, e4, s4, case when g = 0 then 'join' else 'heartbeat' end::public.event_type, t0 + interval '3 days' + make_interval(mins => g * 5) from generate_series(0, 12) g;
  r := public.rpc_platform_store(sess3, jsonb_build_array(jsonb_build_object('id', 'z1', 'kind', 'anonymous', 'name', 'Guest', 'joined', t0 + interval '3 days', 'left', t0 + interval '3 days 5 minutes', 'seconds', 300)));
  perform t.ok((r->>'matching_worked')::boolean = false and not exists (select 1 from public.reconciliation_flags where session_id = sess3), 'when nobody could be matched, no student is flagged');

  -- Job support
  update public.sessions set status = 'ended', ends_at = now() - interval '30 minutes', starts_at = now() - interval '90 minutes', meeting_url = 'https://meet.google.com/xyz-abcd-efg', meeting_organizer = teacher where id = sess3;
  delete from public.platform_syncs;
  perform t.ok(exists (select 1 from public.rpc_sessions_to_reconcile(20) where session_id = sess3), 'a recently ended Meet session is due');
  update public.sessions set starts_at = now() - interval '5 days 1 hour', ends_at = now() - interval '5 days' where id = sess;
  perform t.ok(not exists (select 1 from public.rpc_sessions_to_reconcile(20) where session_id = sess), 'sessions older than three days are not');
  perform public.rpc_platform_sync_result(sess3, 'done');
  perform t.ok(not exists (select 1 from public.rpc_sessions_to_reconcile(20) where session_id = sess3), 'a finished sync is not due again');
  delete from public.platform_syncs; perform public.rpc_platform_sync_result(sess3, 'no_data', 'nothing yet');
  perform t.ok((select state from public.platform_syncs where session_id = sess3) = 'pending' and not exists (select 1 from public.rpc_sessions_to_reconcile(20) where session_id = sess3), 'no data yet: try again later, not now');
  update public.platform_syncs set next_at = now() - interval '1 minute' where session_id = sess3;
  perform t.ok(exists (select 1 from public.rpc_sessions_to_reconcile(20) where session_id = sess3), 'and it is due again when the wait is over');
  perform public.rpc_platform_sync_result(sess3, 'needs_reconnect', 'scope');
  perform t.ok((select state from public.platform_syncs where session_id = sess3) = 'needs_reconnect' and not exists (select 1 from public.rpc_sessions_to_reconcile(20) where session_id = sess3), 'a teacher who must reconnect Google stops the retries');
  delete from public.platform_syncs; for n in 1..8 loop perform public.rpc_platform_sync_result(sess3, 'retry', 'down'); end loop;
  perform t.ok((select state from public.platform_syncs where session_id = sess3) = 'error', 'eight failures end as error');

  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
