do $$
declare admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003'; s4 uuid := '00000000-0000-0000-0000-000000000004'; o_admin uuid := '00000000-0000-0000-0000-000000000007';
  org uuid := 'a0000000-0000-0000-0000-000000000001'; cls uuid := 'c0000000-0000-0000-0000-000000000001'; ok boolean; id uuid;
begin
  update public.enrollments set status = 'approved' where class_id = cls and student_id = s4;
  delete from public.class_messages where class_id = cls; delete from public.class_dms where class_id = cls; delete from public.chat_blocked_words;

  ok := false; begin perform public.rpc_blocked_word_add(s4, org, 'idiot'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a student cannot edit the list');
  ok := false; begin perform public.rpc_blocked_word_add(teacher, org, 'idiot'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a teacher cannot edit the list');
  ok := false; begin perform public.rpc_blocked_word_add(o_admin, org, 'idiot'); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school''s admin cannot edit the list');
  ok := false; begin perform public.rpc_blocked_word_add(admin1, org, 'bad.word!'); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'words with symbols are refused (no pattern tricks)');

  perform public.rpc_blocked_word_add(admin1, org, '  Idiot ');
  perform public.rpc_blocked_word_add(admin1, org, 'IDIOT');
  perform public.rpc_blocked_word_add(admin1, org, 'shut  up');
  perform t.ok((select count(*) from public.rpc_blocked_words(admin1, org)) = 2 and exists (select 1 from public.rpc_blocked_words(admin1, org) w where w = 'idiot'), 'words are stored lower case, trimmed, once');
  perform t.ok((select count(*) from public.rpc_blocked_words(s4, org)) = 0 and (select count(*) from public.rpc_blocked_words(o_admin, org)) = 0, 'only the school''s admins can see the list');
  perform t.ok((select count(*) from private.audit_log where action = 'chat.word_blocked' and entity_id = 'idiot') = 1, 'adding is audited once');

  ok := false; begin perform public.rpc_post_message(s4, cls, 'discussion', 'You are an IDIOT!'); exception when sqlstate 'EQ001' then ok := true; end;
  perform t.ok(ok, 'a student message with a blocked word is refused, any case');
  ok := false; begin perform public.rpc_post_message(s4, cls, 'discussion', 'please shut up now'); exception when sqlstate 'EQ001' then ok := true; end;
  perform t.ok(ok, 'multi-word entries match');
  id := public.rpc_post_message(s4, cls, 'discussion', 'Idiotic is not the same word, nor is the idiots club');
  perform t.ok(id is not null, 'only whole words match (idiotic and idiots pass)');
  id := public.rpc_post_message(teacher, cls, 'discussion', 'Do not call anyone an idiot');
  perform t.ok(id is not null, 'staff are never blocked');
  ok := false; begin perform public.rpc_dm_send(s4, cls, s4, 'my teacher is an idiot'); exception when sqlstate 'EQ001' then ok := true; end;
  perform t.ok(ok, 'private messages from students are checked too');
  perform t.ok(public.rpc_dm_send(teacher, cls, s4, 'Please keep it civil, no idiot talk') is not null, 'a teacher can reply in a private thread');
  perform t.ok(not exists (select 1 from public.class_messages where body ilike '%IDIOT!%'), 'the refused message was not stored');

  perform public.rpc_blocked_word_remove(admin1, org, 'idiot');
  perform t.ok(public.rpc_post_message(s4, cls, 'discussion', 'idiot') is not null, 'removing a word lets it through again');
  perform t.ok(exists (select 1 from private.audit_log where action = 'chat.word_unblocked' and entity_id = 'idiot'), 'removing is audited');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
