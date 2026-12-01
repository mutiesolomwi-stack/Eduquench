do $$
declare admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  s4 uuid := '00000000-0000-0000-0000-000000000004'; s5 uuid := '00000000-0000-0000-0000-000000000005'; s9 uuid := '00000000-0000-0000-0000-000000000060';
  other_admin uuid := '00000000-0000-0000-0000-000000000007'; cls uuid := 'c0000000-0000-0000-0000-000000000001';
  adult uuid := '00000000-0000-0000-0000-000000000042'; ok boolean; id1 uuid; r jsonb; n int;
begin
  insert into auth.users (id, email) values (s9, 'nosessions@x.test');
  insert into public.profiles (id, full_name) values (s9, 'New Learner');
  insert into public.memberships (user_id, org_id, role) values (s9, 'a0000000-0000-0000-0000-000000000001', 'student');
  insert into public.enrollments (org_id, class_id, student_id, status) values ('a0000000-0000-0000-0000-000000000001', cls, s9, 'approved');
  update public.attendance_records set effective_status = 'verified_present' where student_id = s4;
  update public.attendance_records set effective_status = 'absent' where student_id = s5;
  perform t.ok((select pct from private.class_attendance(cls, s4)) = 100, 'student with all sessions present has 100 percent');
  perform t.ok((select pct from private.class_attendance(cls, s5)) = 0, format('absent student has 0 percent (got %s)', (select row(a.*)::text from private.class_attendance(cls, s5) a)));
  perform t.ok((select total from private.class_attendance(cls, s9)) = 0, 'no records means total 0');

  ok := false; begin perform public.rpc_issue_certificate(other_admin, cls, s4, 75, 'AAAAAAAAAAAA'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school cannot certify');
  ok := false; begin perform public.rpc_issue_certificate(s4, cls, s4, 75, 'AAAAAAAAAAAA'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a student cannot certify themselves');
  ok := false; begin perform public.rpc_issue_certificate(teacher, cls, s5, 75, 'BBBBBBBBBBBB'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'student below the required rate is refused');
  ok := false; begin perform public.rpc_issue_certificate(teacher, cls, s9, 75, 'CCCCCCCCCCCC'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'student with no sessions is refused');
  ok := false; begin perform public.rpc_issue_certificate(teacher, cls, s4, 20, 'DDDDDDDDDDDD'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'required rate must be 50 to 100');
  ok := false; begin perform public.rpc_issue_certificate(teacher, cls, s4, 75, 'short'); exception when check_violation then ok := true; end;
  perform t.ok(ok, 'badly formed code is refused');

  id1 := public.rpc_issue_certificate(teacher, cls, s4, 75, 'KQ7M2XW9HT4P');
  perform t.ok(id1 is not null, 'teacher issues to an eligible student');
  ok := false; begin perform public.rpc_issue_certificate(admin1, cls, s4, 75, 'KQ7M2XW9HT4R'); exception when unique_violation then ok := true; end;
  perform t.ok(ok, 'only one live certificate per student and class');

  r := public.rpc_verify_certificate('kq7m2xw9ht4p');
  perform t.ok((r->>'valid')::boolean and r->>'class' = 'Grade 9 Maths' and r->>'school' = 'School One', 'code verifies, case-insensitively');
  perform t.ok(r->>'name' = 'Amina O.', format('under-18 name is shortened (got %s)', r->>'name'));
  perform t.ok(not (r ? 'student_id') and not (r ? 'phone') and not (r ? 'email'), 'nothing else about the learner is returned');
  perform t.ok(public.rpc_verify_certificate('ZZZZZZZZZZZZ') is null, 'unknown code verifies as nothing');
  update public.profiles set is_minor = false where id = s4;
  perform t.ok(public.rpc_verify_certificate('KQ7M2XW9HT4P')->>'name' = 'Amina Otieno', 'adults show their full name');
  update public.profiles set is_minor = true where id = s4;

  perform t.ok((select count(*) from public.rpc_my_certificates(s4)) = 1 and (select count(*) from public.rpc_my_certificates(s5)) = 0, 'a student sees only their own');
  perform t.ok((select count(*) from public.rpc_class_certificates(teacher, cls) where cert_id is not null) = 1, 'teacher list shows the issued one');
  perform t.ok((select count(*) from public.rpc_class_certificates(s5, cls)) = 0, 'a student gets no class list');
  perform t.ok((select count(*) from public.rpc_class_certificates(other_admin, cls)) = 0, 'another school gets no class list');
  perform t.ok(public.rpc_certificate_for_pdf(s4, id1) is not null and public.rpc_certificate_for_pdf(teacher, id1) is not null, 'owner and teacher can fetch the PDF data');
  perform t.ok(public.rpc_certificate_for_pdf(s5, id1) is null and public.rpc_certificate_for_pdf(other_admin, id1) is null, 'others cannot');

  ok := false; begin perform public.rpc_revoke_certificate(s5, id1, 'x'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'only certifiers can revoke');
  ok := false; begin perform public.rpc_revoke_certificate(teacher, id1, ' '); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'revoking needs a reason');
  perform public.rpc_revoke_certificate(teacher, id1, 'issued by mistake');
  perform t.ok(not (public.rpc_verify_certificate('KQ7M2XW9HT4P')->>'valid')::boolean, 'revoked certificate shows as not valid');
  perform t.ok((select count(*) from public.rpc_my_certificates(s4)) = 0 and public.rpc_certificate_for_pdf(s4, id1) is null, 'revoked certificate leaves the student list and PDF');
  perform t.ok(public.rpc_issue_certificate(teacher, cls, s4, 75, 'KQ7M2XW9HT4S') is not null, 'a new one can be issued after revoking');
  perform t.ok(public.rpc_verify_certificate(null) is null, 'null code verifies as nothing');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
  perform t.ok((select count(*) from private.audit_log where action in ('certificate.issued','certificate.revoked')) = 3, 'issue and revoke are audited');
end $$;
