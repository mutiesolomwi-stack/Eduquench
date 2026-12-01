do $$
declare sysadm uuid := '00000000-0000-0000-0000-000000000001'; admin1 uuid := '00000000-0000-0000-0000-000000000002'; teacher uuid := '00000000-0000-0000-0000-000000000003';
  stud uuid := '00000000-0000-0000-0000-000000000004'; stud2 uuid := '00000000-0000-0000-0000-000000000005'; par_old uuid := '00000000-0000-0000-0000-000000000006';
  other_admin uuid := '00000000-0000-0000-0000-000000000007'; outsider uuid := '00000000-0000-0000-0000-000000000008';
  par uuid := '00000000-0000-0000-0000-000000000040'; par2 uuid := '00000000-0000-0000-0000-000000000041'; adult uuid := '00000000-0000-0000-0000-000000000042';
  org uuid := 'a0000000-0000-0000-0000-000000000001';
  h1 bytea := extensions.digest('gi-1','sha256'); h2 bytea := extensions.digest('gi-2','sha256'); h3 bytea := extensions.digest('gi-3','sha256');
  ok boolean; r jsonb; n int; lnk uuid;
begin
  insert into auth.users (id, email) values (par, 'p1@x.test'), (par2, 'p2@x.test'), (adult, 'adult@x.test');
  insert into public.profiles (id, full_name, phone, email, is_minor) values (par, 'Mary Parent', '+254700555001', 'p1@x.test', false), (par2, 'Joe Other', '+254700555002', 'p2@x.test', false),
    (adult, 'Adult Learner', '+254700555003', 'adult@x.test', false);
  insert into public.memberships (user_id, org_id, role) values (adult, org, 'student');

  -- ---- issuing links ----
  ok := false; begin perform public.rpc_create_guardian_invite(teacher, stud, h1); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a teacher cannot link parents');
  ok := false; begin perform public.rpc_create_guardian_invite(other_admin, stud, h1); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school''s admin cannot link parents');
  ok := false; begin perform public.rpc_create_guardian_invite(stud, stud, h1); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'a student cannot link anyone to themselves');
  ok := false; begin perform public.rpc_create_guardian_invite(admin1, adult, h1); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'adult students cannot be linked to a parent');
  perform public.rpc_create_guardian_invite(admin1, stud, h1);
  perform t.ok(public.rpc_guardian_invite_info(h1)->>'child' = 'Amina', format('invite page shows only the child''s first name (got %s)', public.rpc_guardian_invite_info(h1)));
  perform t.ok(public.rpc_guardian_invite_info(h2) is null, 'unknown invite shows nothing');

  -- ---- redeeming ----
  ok := false; begin perform public.rpc_redeem_guardian_invite(par, h1); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a parent must verify their phone first');
  update public.profiles set phone_verified_at = now() where id in (par, par2);
  ok := false; begin perform public.rpc_redeem_guardian_invite(stud, h1); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'the child cannot redeem their own parent link');
  perform t.ok(public.rpc_redeem_guardian_invite(par, h1) = stud, 'redeeming links the parent to the child');
  perform t.ok(exists (select 1 from public.memberships where user_id = par and org_id = org and role = 'parent'), 'parent membership created');
  perform t.ok(exists (select 1 from public.guardian_links where guardian_id = par and student_id = stud and confirmed_by = admin1 and confirmed_at is not null), 'link is confirmed by the school admin');
  perform t.ok(public.rpc_redeem_guardian_invite(par2, h1) is null, 'a link works once');
  perform public.rpc_create_guardian_invite(admin1, stud, h2);
  perform t.ok(public.rpc_redeem_guardian_invite(par, h2) = stud, 'redeeming again is harmless');
  perform t.ok((select count(*) from public.guardian_links where guardian_id = par and student_id = stud) = 1, 'no duplicate link');
  update private.guardian_invites set expires_at = now() - interval '1 minute' where token_hash = h2;
  perform public.rpc_create_guardian_invite(admin1, stud2, h3);
  update private.guardian_invites set expires_at = now() - interval '1 minute' where token_hash = h3;
  perform t.ok(public.rpc_redeem_guardian_invite(par, h3) is null, 'an expired link does nothing');

  -- ---- what a parent sees ----
  perform t.ok((select count(*) from public.rpc_my_children(par)) = 1, 'parent sees one child');
  perform t.ok((select count(*) from public.rpc_my_children(par2)) = 0, 'an unlinked parent sees no children');
  r := public.rpc_child_overview(par, stud);
  perform t.ok(r is not null and r->>'name' = 'Amina Otieno', 'overview returns the child');
  perform t.ok(jsonb_array_length(r->'classes') >= 1 and (r->'classes'->0->>'pct')::numeric = 100, 'attendance percentage is computed');
  perform t.ok(jsonb_array_length(r->'recent') >= 1, 'recent sessions listed');
  perform t.ok(jsonb_typeof(r->'payments') = 'array' and jsonb_typeof(r->'upcoming') = 'array', 'payments and upcoming are lists');
  perform t.ok(public.rpc_child_overview(par, stud2) is null, 'a parent cannot see another child');
  perform t.ok(public.rpc_child_overview(par2, stud) is null, 'an unlinked parent cannot see this child');
  perform t.ok(public.rpc_child_overview(par_old, stud) is not null, 'a guardian linked in fixtures also works');
  perform t.ok(public.rpc_child_overview(teacher, stud) is null, 'staff do not use the parent view');
  update public.profiles set is_minor = false where id = stud;
  perform t.ok(public.rpc_child_overview(par, stud) is null and (select count(*) from public.rpc_my_children(par)) = 0, 'access ends when the child turns 18');
  update public.profiles set is_minor = true where id = stud;

  -- ---- admin list and revoke ----
  perform t.ok((select count(*) from public.rpc_guardians_for_admin(admin1) where student_id = stud and guardian_name = 'Mary Parent') = 1, 'admin sees the linked parent');
  perform t.ok((select count(*) from public.rpc_guardians_for_admin(other_admin) where student_id = stud) = 0, 'another school sees nothing');
  perform t.ok((select count(*) from public.rpc_guardians_for_admin(teacher)) = 0, 'a teacher gets no admin list');
  select link_id into lnk from public.rpc_guardians_for_admin(admin1) where guardian_name = 'Mary Parent';
  ok := false; begin perform public.rpc_revoke_guardian(other_admin, lnk); exception when insufficient_privilege then ok := true; end;
  perform t.ok(ok, 'another school cannot revoke');
  perform public.rpc_revoke_guardian(admin1, lnk);
  perform t.ok(public.rpc_child_overview(par, stud) is null, 'a revoked parent sees nothing');

  -- ---- cap of four guardians ----
  for n in 50..53 loop
    insert into auth.users (id, email) values (('00000000-0000-0000-0000-0000000000' || n)::uuid, 'g' || n || '@x.test');
    insert into public.profiles (id, full_name, phone, is_minor, phone_verified_at) values (('00000000-0000-0000-0000-0000000000' || n)::uuid, 'Guardian ' || n, '+25470066' || n || '00', false, now());
    insert into public.guardian_links (org_id, guardian_id, student_id, confirmed_by, confirmed_at) values (org, ('00000000-0000-0000-0000-0000000000' || n)::uuid, stud2, admin1, now());
  end loop;
  ok := false; begin perform public.rpc_create_guardian_invite(admin1, stud2, extensions.digest('gi-9','sha256')); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a child has at most four guardians (checked when inviting)');
  perform t.ok(sysadm is not null and public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
