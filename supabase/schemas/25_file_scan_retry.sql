-- A moderator of the class (teacher, school admin, system admin) can send a file that ended as 'error' back to the scanner.
-- Only 'error' files: a clean or infected verdict is final. Audited.
create function public.rpc_file_scan_retry(p_actor uuid, p_file uuid) returns void
language plpgsql security invoker set search_path = '' as $$
declare f public.class_files;
begin
  select * into f from public.class_files where id = p_file for update;
  if not found or not private.can_moderate(p_actor, f.class_id) then raise exception 'not allowed' using errcode = '42501'; end if;
  if f.scan_state <> 'error' then raise exception 'only files that could not be checked can be retried' using errcode = '22023'; end if;
  update public.class_files set scan_state = 'pending', scan_attempts = 0, scan_next_at = null, scan_ref = null, scanned_at = null where id = p_file;
  perform private.write_audit(f.org_id, p_actor, 'file.scan_retry', 'class_file', p_file::text, null, jsonb_build_object('name', f.name), null, 'user');
end $$;
revoke execute on function public.rpc_file_scan_retry(uuid, uuid) from public, anon, authenticated;
grant execute on function public.rpc_file_scan_retry(uuid, uuid) to service_role;
