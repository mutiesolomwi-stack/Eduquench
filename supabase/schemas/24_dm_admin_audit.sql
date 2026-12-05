-- Safeguarding transparency: when a school or system admin who is NOT staff of the class opens a private thread, that is written to the
-- audit log (once per admin, thread and day). Class teachers and the student themself are the thread's normal participants and are not logged.
create or replace function public.rpc_dm_mark_read(p_actor uuid, p_class uuid, p_student uuid) returns void
language plpgsql security invoker set search_path = '' as $$
declare v_org uuid; v_key text := p_class::text || ':' || p_student::text;
begin
  if not private.can_dm(p_actor, p_class, p_student) then raise exception 'not allowed' using errcode = '42501'; end if;
  insert into public.class_dm_reads (class_id, student_id, reader_id) values (p_class, p_student, p_actor)
    on conflict (class_id, student_id, reader_id) do update set read_at = clock_timestamp();
  if p_actor <> p_student and not exists (select 1 from public.class_staff cs where cs.class_id = p_class and cs.user_id = p_actor)
     and exists (select 1 from public.class_dms d where d.class_id = p_class and d.student_id = p_student)
     and not exists (select 1 from private.audit_log a where a.action = 'dm.admin_read' and a.actor_id = p_actor and a.entity_id = v_key
                     and a.created_at >= date_trunc('day', clock_timestamp() at time zone 'Africa/Nairobi') at time zone 'Africa/Nairobi') then
    select org_id into v_org from public.classes where id = p_class;
    perform private.write_audit(v_org, p_actor, 'dm.admin_read', 'class_dm_thread', v_key, null, jsonb_build_object('class', p_class, 'student', p_student), null, 'user');
  end if;
end $$;
