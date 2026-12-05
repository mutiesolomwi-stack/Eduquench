do $$
declare admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003'; s4 uuid := '00000000-0000-0000-0000-000000000004';
  cls uuid := 'c0000000-0000-0000-0000-000000000001'; n0 int; n1 int; key text;
begin
  update public.enrollments set status = 'approved' where class_id = cls and student_id = s4;
  key := cls::text || ':' || s4::text;
  delete from public.class_dms where class_id = cls and student_id = s4;
  perform public.rpc_dm_send(s4, cls, s4, 'Sir, I have a question');
  perform t.ok(not exists (select 1 from public.class_staff where class_id = cls and user_id = admin1), 'fixture: the admin is not class staff');

  select count(*) into n0 from private.audit_log where action = 'dm.admin_read';
  perform public.rpc_dm_mark_read(teacher, cls, s4); perform public.rpc_dm_mark_read(s4, cls, s4);
  select count(*) into n1 from private.audit_log where action = 'dm.admin_read';
  perform t.ok(n1 = n0, 'class teachers and the student are not logged');

  perform public.rpc_dm_mark_read(admin1, cls, s4);
  select count(*) into n1 from private.audit_log where action = 'dm.admin_read' and actor_id = admin1 and entity_id = key;
  perform t.ok(n1 = 1, 'an admin opening the thread is logged');
  perform public.rpc_dm_mark_read(admin1, cls, s4); perform public.rpc_dm_mark_read(admin1, cls, s4);
  select count(*) into n1 from private.audit_log where action = 'dm.admin_read' and actor_id = admin1 and entity_id = key;
  perform t.ok(n1 = 1, 'opening it again the same day adds no second entry');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
