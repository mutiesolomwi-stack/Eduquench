do $$
declare admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  s4 uuid := '00000000-0000-0000-0000-000000000004'; s9 uuid := '00000000-0000-0000-0000-000000000009'; s5 uuid := '00000000-0000-0000-0000-000000000005';
  o_admin uuid := '00000000-0000-0000-0000-000000000007'; o_stud uuid := '00000000-0000-0000-0000-000000000008';
  org uuid := 'a0000000-0000-0000-0000-000000000001'; cls uuid := 'c0000000-0000-0000-0000-000000000001'; ok boolean; f uuid; f2 uuid; m uuid; d jsonb; n int; pth text;
begin
  update public.enrollments set status = 'approved' where class_id = cls and student_id in (s4, s9);
  update public.enrollments set status = 'requested' where class_id = cls and student_id = s5;
  delete from public.class_mutes where class_id = cls;
  pth := org || '/' || cls || '/' || gen_random_uuid() || '.png';

  ok := false; begin perform public.rpc_register_file(o_stud, cls, 'a.png', 'image/png', 1000, pth); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school cannot upload');
  ok := false; begin perform public.rpc_register_file(s5, cls, 'a.png', 'image/png', 1000, pth); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'an unapproved student cannot upload');
  ok := false; begin perform public.rpc_register_file(s4, cls, 'a.exe', 'application/x-msdownload', 1000, org || '/' || cls || '/' || gen_random_uuid() || '.png'); exception when check_violation then ok := true; end;
  perform t.ok(ok, 'executables are refused');
  ok := false; begin perform public.rpc_register_file(s4, cls, 'a.svg', 'image/svg+xml', 1000, org || '/' || cls || '/' || gen_random_uuid() || '.png'); exception when check_violation then ok := true; end;
  perform t.ok(ok, 'SVG (can carry scripts) is refused');
  ok := false; begin perform public.rpc_register_file(s4, cls, 'big.pdf', 'application/pdf', 4194305, org || '/' || cls || '/' || gen_random_uuid() || '.pdf'); exception when check_violation then ok := true; end;
  perform t.ok(ok, 'over 4 MB is refused');
  ok := false; begin perform public.rpc_register_file(s4, cls, 'a.png', 'image/png', 1000, 'somewhere/else.png'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a path outside this class is refused');
  ok := false; begin perform public.rpc_register_file(s4, cls, 'a.png', 'image/png', 1000, '../' || org || '/' || cls || '/' || gen_random_uuid() || '.png'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'path tricks are refused');

  f := public.rpc_register_file(s4, cls, 'notes.png', 'image/png', 1000, pth);
  perform t.ok(public.rpc_file_for_download(s4, f) is not null, 'the uploader can open an unattached file');
  perform t.ok(public.rpc_file_for_download(s9, f) is null and public.rpc_file_for_download(teacher, f) is null, 'nobody else can open it before it is posted');
  ok := false; begin perform public.rpc_post_message(admin1, cls, 'discussion', 'mine', f); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'someone else''s file cannot be attached');
  m := public.rpc_post_message(s4, cls, 'discussion', '', f);
  perform t.ok((select body from public.class_messages where id = m) = 'Shared a file', 'a file with no text gets a default message');
  ok := false; begin perform public.rpc_post_message(s4, cls, 'discussion', 'again', f); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a file goes on one message only');
  ok := false; begin perform public.rpc_post_message(s4, cls, 'discussion', '', null); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'an empty message without a file is still refused');

  perform t.ok((select count(*) from public.rpc_class_message_files(s9, cls, array[m])) = 1, 'classmates see the attachment');
  d := public.rpc_file_for_download(s9, f);
  perform t.ok(d->>'name' = 'notes.png' and d->>'mime' = 'image/png' and (d->>'path') = pth, 'classmates can open it');
  perform t.ok(public.rpc_file_for_download(teacher, f) is not null and public.rpc_file_for_download(admin1, f) is not null, 'staff and the school admin can open it');
  perform t.ok(public.rpc_file_for_download(o_stud, f) is null and public.rpc_file_for_download(o_admin, f) is null and public.rpc_file_for_download(s5, f) is null, 'outsiders and unapproved students cannot');
  perform t.ok((select count(*) from public.rpc_class_message_files(o_stud, cls, array[m])) = 0, 'outsiders get no file list');

  perform public.rpc_hide_message(teacher, m, 'not appropriate');
  perform t.ok(public.rpc_file_for_download(s9, f) is null and public.rpc_file_for_download(s4, f) is null, 'a hidden message hides its file, even from the uploader');
  perform t.ok((select count(*) from public.rpc_class_message_files(s9, cls, array[m])) = 0, 'hidden files are not listed for students');
  perform t.ok(public.rpc_file_for_download(teacher, f) is not null and (select count(*) from public.rpc_class_message_files(teacher, cls, array[m])) = 1, 'moderators still see hidden files');

  -- muted students cannot upload; limits
  perform public.rpc_mute_student(teacher, cls, s9, 'spam');
  ok := false; begin perform public.rpc_register_file(s9, cls, 'a.png', 'image/png', 10, org || '/' || cls || '/' || gen_random_uuid() || '.png'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a muted student cannot upload');
  perform public.rpc_unmute_student(teacher, cls, s9);
  for n in 1..10 loop perform public.rpc_register_file(s9, cls, 'f' || n || '.pdf', 'application/pdf', 10, org || '/' || cls || '/' || gen_random_uuid() || '.pdf'); end loop;
  ok := false; begin perform public.rpc_register_file(s9, cls, 'f.pdf', 'application/pdf', 10, org || '/' || cls || '/' || gen_random_uuid() || '.pdf'); exception when others then ok := sqlstate = '53400'; end;
  perform t.ok(ok, 'more than 10 uploads an hour is slowed down');

  -- housekeeping
  perform t.ok((select count(*) from public.rpc_orphan_files()) = 0, 'new unattached files are not orphans yet');
  update public.class_files set created_at = now() - interval '2 days' where uploader_id = s9;
  perform t.ok((select count(*) from public.rpc_orphan_files()) = 10, 'unattached files older than a day are orphans');
  perform public.rpc_forget_file((select id from public.rpc_orphan_files() limit 1));
  perform t.ok((select count(*) from public.rpc_orphan_files()) = 9, 'an orphan can be forgotten');
  perform public.rpc_forget_file(f);
  perform t.ok(exists (select 1 from public.class_files where id = f), 'an attached file is never forgotten');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
