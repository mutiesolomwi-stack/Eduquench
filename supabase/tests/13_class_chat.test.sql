do $$
declare admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  s4 uuid := '00000000-0000-0000-0000-000000000004'; s5 uuid := '00000000-0000-0000-0000-000000000005'; s9 uuid := '00000000-0000-0000-0000-000000000009';
  o_admin uuid := '00000000-0000-0000-0000-000000000007'; o_stud uuid := '00000000-0000-0000-0000-000000000008'; sysadm uuid := '00000000-0000-0000-0000-000000000001';
  cls uuid := 'c0000000-0000-0000-0000-000000000001'; ok boolean; a uuid; d uuid; m uuid; n int;
begin
  -- s5 may be unapproved by earlier tests; make the roles explicit
  update public.enrollments set status = 'approved' where class_id = cls and student_id in (s4, s9);
  update public.enrollments set status = 'requested' where class_id = cls and student_id = s5;

  ok := false; begin perform public.rpc_post_message(o_stud, cls, 'discussion', 'hi'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a student of another school cannot post');
  ok := false; begin perform public.rpc_post_message(s5, cls, 'discussion', 'hi'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a student whose request is not approved cannot post');
  ok := false; begin perform public.rpc_post_message(s4, cls, 'announcement', 'Homework!'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'students cannot post announcements');
  ok := false; begin perform public.rpc_post_message(s4, cls, 'discussion', '   '); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'empty message refused');
  ok := false; begin perform public.rpc_post_message(s4, cls, 'discussion', repeat('x', 2001)); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'over-long message refused');
  ok := false; begin perform public.rpc_post_message(s4, cls, 'shout', 'x'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'unknown kind refused');

  a := public.rpc_post_message(teacher, cls, 'announcement', 'Bring your calculators on Monday.');
  d := public.rpc_post_message(s4, cls, 'discussion', 'Is chapter 3 included?');
  perform t.ok(a is not null and d is not null, 'teacher posts an announcement, student posts a question');
  perform t.ok(public.rpc_post_message(admin1, cls, 'announcement', 'School closes early Friday.') is not null, 'school admin may post');

  perform t.ok((select count(*) from public.rpc_class_messages(s4, cls)) = 3, 'an approved student reads the class chat');
  perform t.ok((select count(*) from public.rpc_class_messages(s5, cls)) = 0, 'an unapproved student reads nothing');
  perform t.ok((select count(*) from public.rpc_class_messages(o_stud, cls)) = 0 and (select count(*) from public.rpc_class_messages(o_admin, cls)) = 0, 'another school reads nothing');
  perform t.ok((select author_name from public.rpc_class_messages(s9, cls) where id = d) = 'Amina O.', 'other students see first name and last initial');
  perform t.ok((select author_name from public.rpc_class_messages(teacher, cls) where id = d) = 'Amina Otieno', 'staff see the full name');
  perform t.ok((select author_is_staff from public.rpc_class_messages(s4, cls) where id = a), 'staff messages are marked');
  perform t.ok(not (select can_hide from public.rpc_class_messages(s4, cls) limit 1) and (select can_hide from public.rpc_class_messages(teacher, cls) limit 1), 'only moderators get the hide button');
  perform t.ok((select count(*) from public.rpc_class_messages(s4, cls, now() - interval '1 hour')) = 0, 'paging by time works');
  perform t.ok((select count(*) from public.rpc_class_messages(s4, cls, null, 1)) = 1, 'limit works');

  -- moderation
  ok := false; begin perform public.rpc_hide_message(s9, d, 'rude'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'students cannot hide messages');
  ok := false; begin perform public.rpc_hide_message(o_admin, d, 'rude'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school cannot hide messages');
  ok := false; begin perform public.rpc_hide_message(teacher, d, ''); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'hiding needs a reason');
  perform public.rpc_hide_message(teacher, d, 'off topic');
  perform t.ok((select body from public.rpc_class_messages(s9, cls) where id = d) is null and (select hidden from public.rpc_class_messages(s9, cls) where id = d), 'hidden text is gone for students');
  perform t.ok((select body from public.rpc_class_messages(teacher, cls) where id = d) = 'Is chapter 3 included?' and (select hidden_reason from public.rpc_class_messages(teacher, cls) where id = d) = 'off topic', 'moderators still see it with the reason');
  perform t.ok((select hidden_reason from public.rpc_class_messages(s4, cls) where id = d) is null, 'students never see the reason');

  ok := false; begin perform public.rpc_mute_student(s9, cls, s4, 'x'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'students cannot mute');
  ok := false; begin perform public.rpc_mute_student(teacher, cls, teacher, 'x'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'staff cannot be muted');
  ok := false; begin perform public.rpc_mute_student(teacher, cls, o_stud, 'x'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'only students of the class can be muted');
  ok := false; begin perform public.rpc_mute_student(teacher, cls, s4, ''); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'muting needs a reason');
  perform public.rpc_mute_student(teacher, cls, s4, 'spamming');
  ok := false; begin perform public.rpc_post_message(s4, cls, 'discussion', 'hello?'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a muted student cannot post');
  perform t.ok((select count(*) from public.rpc_class_messages(s4, cls)) >= 1, 'a muted student can still read');
  perform t.ok((select count(*) from public.rpc_class_mutes(teacher, cls)) = 1 and (select count(*) from public.rpc_class_mutes(s9, cls)) = 0, 'only moderators list mutes');
  perform public.rpc_unmute_student(admin1, cls, s4);
  perform t.ok(public.rpc_post_message(s4, cls, 'discussion', 'Thanks, understood.') is not null, 'unmuted student posts again');

  -- rate limit: 10 a minute per author per class
  for n in 1..10 loop perform public.rpc_post_message(s9, cls, 'discussion', 'msg ' || n); end loop;
  ok := false; begin perform public.rpc_post_message(s9, cls, 'discussion', 'one too many'); exception when others then ok := sqlstate = '53400'; end;
  perform t.ok(ok, 'more than 10 messages a minute is slowed down');
  perform t.ok(public.rpc_post_message(teacher, cls, 'discussion', 'staff are not limited by students'' counts') is not null, 'the limit is per author');

  perform t.ok((select count(*) from public.rpc_my_chat_classes(s4)) = (select count(*) from public.enrollments where student_id = s4 and status = 'approved') and (select count(*) from public.rpc_my_chat_classes(s5)) = 0 and (select count(*) from public.rpc_my_chat_classes(teacher)) >= 1, format('chat index lists only your classes (%s/%s/%s)', (select count(*) from public.rpc_my_chat_classes(s4)), (select count(*) from public.rpc_my_chat_classes(s5)), (select count(*) from public.rpc_my_chat_classes(teacher))));
  perform t.ok((select can_moderate from public.rpc_my_chat_classes(teacher) where class_id = cls) and not (select can_moderate from public.rpc_my_chat_classes(s4) where class_id = cls), 'only staff are flagged as moderators in the chat index');
  perform t.ok((select count(*) from public.rpc_class_audience(s4, cls)) >= 2 and not exists (select 1 from public.rpc_class_audience(s4, cls) u where u = s4), 'audience excludes the author');
  perform t.ok((select count(*) from public.rpc_class_audience(o_stud, cls)) = 0, 'outsiders get no audience list');
  perform t.ok(sysadm is not null and (select count(*) from public.rpc_class_messages(sysadm, cls)) > 0, 'system admin can read');
  perform t.ok((select count(*) from private.audit_log where action in ('chat.message_hidden', 'chat.student_muted', 'chat.student_unmuted')) = 3, 'moderation is audited');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
