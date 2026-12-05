do $$
declare s4 uuid := '00000000-0000-0000-0000-000000000004'; s9 uuid := '00000000-0000-0000-0000-000000000009'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  org uuid := 'a0000000-0000-0000-0000-000000000001'; cls uuid := 'c0000000-0000-0000-0000-000000000001'; f uuid; f2 uuid; f3 uuid; m uuid; d jsonb; i int; n int;
  p text;
begin
  update public.enrollments set status = 'approved' where class_id = cls and student_id in (s4, s9);
  delete from public.class_mutes where class_id = cls;
  delete from public.class_messages where attachment_id is not null and class_id = cls;
  delete from public.class_files where class_id = cls;

  -- default: not scanned, opens as before
  f := public.rpc_register_file(s4, cls, 'a.png', 'image/png', 1000, org || '/' || cls || '/' || gen_random_uuid() || '.png');
  perform t.ok((select scan_state from public.class_files where id = f) = 'skipped' and public.rpc_file_for_download(s4, f) is not null, 'with scanning off nothing changes');

  -- scanning on: blocked until clean, even for the uploader and after posting
  f := public.rpc_register_file(s4, cls, 'b.pdf', 'application/pdf', 2000, org || '/' || cls || '/' || gen_random_uuid() || '.pdf', true);
  perform t.ok((select scan_state from public.class_files where id = f) = 'pending', 'a new file starts pending');
  perform t.ok(public.rpc_file_for_download(s4, f) is null, 'the uploader cannot open a pending file');
  m := public.rpc_post_message(s4, cls, 'discussion', 'see attached', f);
  perform t.ok(public.rpc_file_for_download(s9, f) is null and public.rpc_file_for_download(teacher, f) is null, 'classmates and teachers cannot open it while pending');
  perform t.ok((select scan_state from public.rpc_class_message_files(s9, cls, array[m])) = 'pending', 'the list says it is still being checked');
  perform t.ok(exists (select 1 from public.rpc_files_to_scan(10) where id = f), 'it is on the scanner work list');

  -- wait then clean
  d := public.rpc_file_scan_result(f, 'wait', 'queued');
  perform t.ok(d->>'state' = 'pending' and not exists (select 1 from public.rpc_files_to_scan(10) where id = f), 'wait puts it back for later, not due yet');
  perform public.rpc_file_scan_ref(f, 'analysis-123');
  update public.class_files set scan_next_at = null where id = f;
  perform t.ok((select scan_ref from public.rpc_files_to_scan(10) where id = f) = 'analysis-123', 'the analysis reference is kept for the next poll');
  d := public.rpc_file_scan_result(f, 'clean');
  perform t.ok(d->>'state' = 'clean' and public.rpc_file_for_download(s9, f) is not null, 'clean files open for the class');
  perform t.ok(public.rpc_file_scan_result(f, 'infected', 'late') is null and (select scan_state from public.class_files where id = f) = 'clean', 'a finished scan cannot be changed');

  -- infected
  f2 := public.rpc_register_file(s4, cls, 'c.png', 'image/png', 1000, org || '/' || cls || '/' || gen_random_uuid() || '.png', true);
  d := public.rpc_file_scan_result(f2, 'infected', '5 engines flagged it');
  perform t.ok(d->>'state' = 'infected' and d->>'path' is not null and (d->>'uploader_id')::uuid = s4, 'infected returns the path to delete and the uploader');
  perform t.ok(public.rpc_file_for_download(s4, f2) is null and public.rpc_file_for_download(teacher, f2) is null, 'an infected file is never served');
  perform t.ok(exists (select 1 from private.audit_log where action = 'file.infected' and entity_id = f2::text), 'infection is audited');
  begin perform public.rpc_file_scan_result(f2, 'maybe'); perform t.ok(false, 'bad verdicts are refused'); exception when invalid_parameter_value then perform t.ok(true, 'bad verdicts are refused'); end;

  -- retries end as error and stay blocked
  f3 := public.rpc_register_file(s4, cls, 'd.png', 'image/png', 1000, org || '/' || cls || '/' || gen_random_uuid() || '.png', true);
  for i in 1..11 loop d := public.rpc_file_scan_result(f3, 'retry', 'timeout'); end loop;
  perform t.ok(d->>'state' = 'pending' and (select scan_next_at > now() + interval '30 minutes' from public.class_files where id = f3), 'retries back off');
  d := public.rpc_file_scan_result(f3, 'retry', 'timeout');
  perform t.ok(d->>'state' = 'error' and public.rpc_file_for_download(s4, f3) is null, 'after 12 failed tries the file stays blocked as error');
  perform t.ok(exists (select 1 from private.audit_log where action = 'file.scan_failed' and entity_id = f3::text), 'the failure is audited');

  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
