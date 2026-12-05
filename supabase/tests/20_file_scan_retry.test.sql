do $$
declare s4 uuid := '00000000-0000-0000-0000-000000000004'; teacher uuid := '00000000-0000-0000-0000-000000000003'; o_admin uuid := '00000000-0000-0000-0000-000000000007';
  org uuid := 'a0000000-0000-0000-0000-000000000001'; cls uuid := 'c0000000-0000-0000-0000-000000000001'; f uuid; ok boolean; i int;
begin
  update public.enrollments set status = 'approved' where class_id = cls and student_id = s4;
  delete from public.class_files where class_id = cls and uploader_id = s4;
  f := public.rpc_register_file(s4, cls, 'r.png', 'image/png', 1000, org || '/' || cls || '/' || gen_random_uuid() || '.png', true);
  ok := false; begin perform public.rpc_file_scan_retry(teacher, f); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a pending file cannot be retried');
  for i in 1..12 loop perform public.rpc_file_scan_result(f, 'retry', 'down'); end loop;
  perform t.ok((select scan_state from public.class_files where id = f) = 'error', 'fixture: the file ended as error');
  ok := false; begin perform public.rpc_file_scan_retry(s4, f); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'the student cannot retry');
  ok := false; begin perform public.rpc_file_scan_retry(o_admin, f); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school cannot retry');
  perform public.rpc_file_scan_retry(teacher, f);
  perform t.ok((select scan_state = 'pending' and scan_attempts = 0 and scan_ref is null from public.class_files where id = f), 'a teacher sends it back to the scanner with a clean slate');
  perform t.ok(exists (select 1 from public.rpc_files_to_scan(20) where id = f), 'it is on the work list again');
  perform t.ok(public.rpc_file_for_download(s4, f) is null, 'still closed until a scan says clean');
  perform t.ok(exists (select 1 from private.audit_log where action = 'file.scan_retry' and entity_id = f::text), 'the retry is audited');
  perform public.rpc_file_scan_result(f, 'clean');
  ok := false; begin perform public.rpc_file_scan_retry(teacher, f); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a clean verdict is final');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
