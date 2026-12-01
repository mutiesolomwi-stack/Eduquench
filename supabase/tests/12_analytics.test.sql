do $$
declare admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003'; other_admin uuid := '00000000-0000-0000-0000-000000000007';
  sysadm uuid := '00000000-0000-0000-0000-000000000001'; s5 uuid := '00000000-0000-0000-0000-000000000005';
  org uuid := 'a0000000-0000-0000-0000-000000000001'; org2 uuid := 'a0000000-0000-0000-0000-000000000002'; r jsonb;
begin
  perform t.ok(public.rpc_school_analytics(teacher, org) is null, 'a teacher gets no analytics');
  perform t.ok(public.rpc_school_analytics(s5, org) is null, 'a student gets no analytics');
  perform t.ok(public.rpc_school_analytics(other_admin, org) is null, 'another school''s admin gets none');
  r := public.rpc_school_analytics(admin1, org);
  perform t.ok(r is not null, 'school admin gets analytics');
  perform t.ok((r->>'students')::int = (select count(distinct student_id) from public.enrollments where org_id = org and status = 'approved') and (r->>'classes')::int = (select count(*) from public.classes where org_id = org), 'counts are for this school only');
  perform t.ok(jsonb_array_length(r->'by_class') = (select count(*) from public.classes where org_id = org) and exists (select 1 from jsonb_array_elements(r->'by_class') x where x->>'name' = 'Grade 9 Maths'), 'one row per class of this school');
  perform t.ok(not (r::text like '%Form 2 Physics%'), 'other school''s class never appears');
  perform t.ok(jsonb_typeof(r->'weekly') = 'array' and jsonb_typeof(r->'monthly_money') = 'array' and jsonb_typeof(r->'at_risk') = 'array', 'lists are arrays');
  perform t.ok(public.rpc_school_analytics(sysadm, org2) is not null, 'a system admin can read any school');

  -- a learner with 1 of 4 sessions shows up as at risk
  insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000070', 'risk@x.test');
  insert into public.profiles (id, full_name) values ('00000000-0000-0000-0000-000000000070', 'Risky Learner');
  insert into public.memberships (user_id, org_id, role) values ('00000000-0000-0000-0000-000000000070', org, 'student');
  insert into public.enrollments (org_id, class_id, student_id, status) values (org, 'c0000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000070', 'approved');
  insert into public.sessions (id, org_id, class_id, title, starts_at, ends_at, status)
    select ('50000000-0000-0000-0000-0000000001' || lpad(i::text, 2, '0'))::uuid, org, 'c0000000-0000-0000-0000-000000000001', 'Risk ' || i, now() - (i || ' days')::interval, now() - (i || ' days')::interval + interval '1 hour', 'ended'
    from generate_series(1, 4) i;
  insert into public.attendance_records (org_id, session_id, enrollment_id, student_id, computed_status, effective_status)
    select org, ('50000000-0000-0000-0000-0000000001' || lpad(i::text, 2, '0'))::uuid, e.id, e.student_id, 'absent', case when i = 1 then 'verified_present' else 'absent' end::public.attendance_status
    from generate_series(1, 4) i, public.enrollments e where e.student_id = '00000000-0000-0000-0000-000000000070';
  r := public.rpc_school_analytics(admin1, org);
  perform t.ok(exists (select 1 from jsonb_array_elements(r->'at_risk') x where x->>'student' = 'Risky Learner' and (x->>'pct')::int = 25), 'learner at 25 percent is listed as at risk');
  perform t.ok(jsonb_array_length(r->'weekly') >= 1, 'weekly trend has data');
  perform t.ok((r->>'sessions_held')::int >= 4, 'sessions held counts ended sessions');
end $$;
