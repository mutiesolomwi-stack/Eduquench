do $$
declare admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  s4 uuid := '00000000-0000-0000-0000-000000000004'; s5 uuid := '00000000-0000-0000-0000-000000000005'; s9 uuid := '00000000-0000-0000-0000-000000000009';
  o_admin uuid := '00000000-0000-0000-0000-000000000007'; o_stud uuid := '00000000-0000-0000-0000-000000000008';
  cls uuid := 'c0000000-0000-0000-0000-000000000001'; ok boolean; n int;
begin
  update public.enrollments set status = 'approved' where class_id = cls and student_id in (s4, s9);
  update public.enrollments set status = 'requested' where class_id = cls and student_id = s5;

  ok := false; begin perform public.rpc_dm_send(s5, cls, s5, 'hi'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'an unapproved student cannot message the class staff');
  ok := false; begin perform public.rpc_dm_send(s9, cls, s4, 'hi'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a student cannot write into another student''s thread');
  ok := false; begin perform public.rpc_dm_send(o_admin, cls, s4, 'hi'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school''s admin cannot write');
  ok := false; begin perform public.rpc_dm_send(s4, cls, s4, '  '); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'empty message refused');
  ok := false; begin perform public.rpc_dm_send(teacher, cls, s5, 'hello'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'staff cannot start a thread with someone who is not an approved student');

  perform public.rpc_dm_send(s4, cls, s4, 'Sir, I missed Tuesday because of a power cut.');
  perform t.ok((select count(*) from public.rpc_dm_thread(s4, cls, s4)) = 1, 'the student sees their own message');
  perform t.ok((select count(*) from public.rpc_dm_thread(teacher, cls, s4)) = 1, 'class staff see it');
  perform t.ok((select count(*) from public.rpc_dm_thread(admin1, cls, s4)) = 1, 'the school admin can read it');
  perform t.ok((select count(*) from public.rpc_dm_thread(s9, cls, s4)) = 0, 'other students cannot read it');
  perform t.ok((select count(*) from public.rpc_dm_thread(o_admin, cls, s4)) = 0 and (select count(*) from public.rpc_dm_thread(o_stud, cls, s4)) = 0, 'another school cannot read it');
  perform t.ok((select count(*) from public.rpc_dm_thread(s4, cls, s9)) = 0, 'a student cannot ask for someone else''s thread');

  perform t.ok((select unread from public.rpc_dm_threads(teacher, cls) where student_id = s4) = 1, 'staff see one unread');
  perform t.ok((select unread from public.rpc_my_dm_unread(teacher) where class_id = cls) = 1, 'unread total for staff');
  perform public.rpc_dm_mark_read(teacher, cls, s4);
  perform t.ok((select unread from public.rpc_dm_threads(teacher, cls) where student_id = s4) = 0, 'reading clears it for that reader');
  perform t.ok((select unread from public.rpc_dm_threads(admin1, cls) where student_id = s4) = 1, 'other readers still see it unread');

  perform public.rpc_dm_send(teacher, cls, s4, 'No problem, catch up with the notes.');
  perform t.ok((select unread from public.rpc_my_dm_unread(s4) where class_id = cls) = 1, 'the student sees one unread reply');
  perform t.ok((select from_staff from public.rpc_dm_thread(s4, cls, s4) order by created_at desc limit 1), 'replies are marked as from staff');
  perform public.rpc_dm_mark_read(s4, cls, s4);
  perform t.ok((select unread from public.rpc_my_dm_unread(s4) where class_id = cls) = 0, 'reading clears the student''s unread');
  ok := false; begin perform public.rpc_dm_mark_read(s9, cls, s4); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'others cannot mark a thread read');

  perform t.ok((select count(*) from public.rpc_dm_threads(s4, cls)) = 0 and (select count(*) from public.rpc_dm_threads(o_admin, cls)) = 0, 'students and other schools get no thread list');
  perform t.ok((select count(*) from public.rpc_dm_threads(teacher, cls)) = (select count(*) from public.enrollments where class_id = cls and status = 'approved'), 'staff list every approved student');
  perform t.ok((select count(*) from public.rpc_dm_audience(s4, cls, s4)) >= 1 and not exists (select 1 from public.rpc_dm_audience(s4, cls, s4) u where u = s4), 'a student message nudges staff, not the author');
  perform t.ok(exists (select 1 from public.rpc_dm_audience(teacher, cls, s4) u where u = s4), 'a staff reply nudges the student');
  perform t.ok((select count(*) from public.rpc_dm_audience(s9, cls, s4)) = 0, 'outsiders get no audience');

  for n in 1..9 loop perform public.rpc_dm_send(s4, cls, s4, 'msg ' || n); end loop;   -- 1 earlier + 9 = 10 in the last minute for this author
  ok := false; begin perform public.rpc_dm_send(s4, cls, s4, 'one too many'); exception when others then ok := sqlstate = '53400'; end;
  perform t.ok(ok, 'more than 10 messages a minute is slowed down');
end $$;
