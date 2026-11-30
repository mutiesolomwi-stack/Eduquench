-- Phone one-time codes, pasted M-Pesa SMS lookup, bulk invitations, Google Meet connection, live roster, realtime access.
-- Server-only like the rest: every public.rpc_* below is granted to service_role only.

-- ---------- phone one-time codes ----------
alter table public.profiles add column phone_verified_at timestamptz;

create table private.phone_otps (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  phone text not null,
  code_hash bytea not null,                      -- the code itself is never stored
  attempts int not null default 0,
  expires_at timestamptz not null,
  consumed_at timestamptz,
  created_at timestamptz not null default now()
);
create index phone_otps_user_idx on private.phone_otps (user_id, created_at desc);
alter table private.phone_otps enable row level security;
grant all on private.phone_otps to service_role;

-- Changing the phone number clears its verification.
create or replace function public.rpc_complete_profile(p_user uuid, p_full_name text, p_phone text, p_email text, p_admission text,
  p_upi text, p_is_minor boolean, p_guardian_name text, p_guardian_phone text) returns void
language plpgsql security invoker set search_path = '' as $$
begin
  if p_phone is null or p_phone !~ '^\+254[0-9]{9}$' then raise exception 'phone must be +254 format' using errcode = '22023'; end if;
  if p_is_minor and (coalesce(btrim(p_guardian_name), '') = '' or p_guardian_phone is null or p_guardian_phone !~ '^\+254[0-9]{9}$') then
    raise exception 'guardian name and phone are required for under-18s' using errcode = '22023'; end if;
  if not p_is_minor and coalesce(btrim(p_email), '') = '' then raise exception 'email is required for adults' using errcode = '22023'; end if;
  insert into public.profiles (id, full_name, phone, email, admission_no, learner_upi, is_minor, guardian_name, guardian_phone)
  values (p_user, btrim(p_full_name), p_phone, nullif(btrim(p_email), ''), nullif(btrim(p_admission), ''), nullif(btrim(p_upi), ''),
          p_is_minor, case when p_is_minor then btrim(p_guardian_name) end, case when p_is_minor then p_guardian_phone end)
  on conflict (id) do update set full_name = excluded.full_name, phone = excluded.phone, email = excluded.email,
    admission_no = excluded.admission_no, learner_upi = excluded.learner_upi, is_minor = excluded.is_minor,
    guardian_name = excluded.guardian_name, guardian_phone = excluded.guardian_phone,
    phone_verified_at = case when public.profiles.phone is not distinct from excluded.phone then public.profiles.phone_verified_at end;
end $$;

-- Returns {status, phone}. status: sent | already_verified | no_phone | cooldown | limit
create function public.rpc_start_phone_otp(p_user uuid, p_code_hash bytea) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare p public.profiles;
begin
  select * into p from public.profiles where id = p_user;
  if not found or p.phone is null then return jsonb_build_object('status', 'no_phone'); end if;
  if p.phone_verified_at is not null then return jsonb_build_object('status', 'already_verified', 'phone', p.phone); end if;
  if exists (select 1 from private.phone_otps where user_id = p_user and created_at > now() - interval '60 seconds') then
    return jsonb_build_object('status', 'cooldown'); end if;
  if (select count(*) from private.phone_otps where user_id = p_user and created_at > now() - interval '1 hour') >= 3 then
    return jsonb_build_object('status', 'limit'); end if;
  update private.phone_otps set consumed_at = now() where user_id = p_user and consumed_at is null;   -- older codes die
  insert into private.phone_otps (user_id, phone, code_hash, expires_at) values (p_user, p.phone, p_code_hash, now() + interval '10 minutes');
  return jsonb_build_object('status', 'sent', 'phone', p.phone);
end $$;

-- Returns ok | wrong | expired | locked | none
create function public.rpc_verify_phone_otp(p_user uuid, p_code_hash bytea) returns text
language plpgsql security invoker set search_path = '' as $$
declare o private.phone_otps; v_org uuid;
begin
  select * into o from private.phone_otps where user_id = p_user and consumed_at is null order by created_at desc limit 1 for update;
  if not found then return 'none'; end if;
  if o.expires_at < now() then update private.phone_otps set consumed_at = now() where id = o.id; return 'expired'; end if;
  if o.attempts >= 5 then return 'locked'; end if;
  if o.code_hash <> p_code_hash then
    update private.phone_otps set attempts = attempts + 1 where id = o.id;
    return case when o.attempts + 1 >= 5 then 'locked' else 'wrong' end;
  end if;
  -- the code must still belong to the phone number on the profile
  if not exists (select 1 from public.profiles where id = p_user and phone = o.phone) then
    update private.phone_otps set consumed_at = now() where id = o.id; return 'none'; end if;
  update private.phone_otps set consumed_at = now() where id = o.id;
  update public.profiles set phone_verified_at = now() where id = p_user;
  select org_id into v_org from public.memberships where user_id = p_user and org_id is not null order by created_at limit 1;
  perform private.write_audit(v_org, p_user, 'phone.verified', 'profile', p_user::text, null, jsonb_build_object('phone_tail', right(o.phone, 3)), null, 'student');
  return 'ok';
end $$;

-- Joining a class now also needs a verified phone number.
create or replace function public.rpc_redeem_invitation(p_student uuid, p_token_hash bytea) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare i private.invitations; v_enr uuid; v_minor boolean; v_verified timestamptz;
begin
  select * into i from private.invitations where token_hash = p_token_hash and expires_at > now();
  if not found then return null; end if;
  if not exists (select 1 from public.organizations where id = i.org_id and status = 'approved') then return null; end if;
  select is_minor, phone_verified_at into v_minor, v_verified from public.profiles where id = p_student;
  if v_minor is null then raise exception 'profile_required' using errcode = '22023'; end if;
  if v_verified is null then raise exception 'phone_unverified' using errcode = '22023'; end if;
  if not exists (select 1 from public.consents where user_id = p_student and org_id = i.org_id and kind = 'terms')
     or (v_minor and not exists (select 1 from public.consents where user_id = p_student and org_id = i.org_id and kind = 'guardian')) then
    raise exception 'consent_required' using errcode = '22023';
  end if;
  insert into public.memberships (user_id, org_id, role, status) values (p_student, i.org_id, 'student', 'active')
    on conflict (user_id, org_id, role) do nothing;
  insert into public.enrollments (org_id, class_id, student_id, status) values (i.org_id, i.class_id, p_student, 'requested')
    on conflict (class_id, student_id) do nothing returning id into v_enr;
  if v_enr is null then select id into v_enr from public.enrollments where class_id = i.class_id and student_id = p_student; end if;
  perform private.write_audit(i.org_id, p_student, 'enrollment.requested', 'enrollment', v_enr::text, null,
    jsonb_build_object('class', i.class_id, 'via', 'invitation'), null, 'student');
  return v_enr;
end $$;

-- ---------- pasted M-Pesa SMS: look up only, never grant ----------
create table private.receipt_lookups (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  receipt text not null, found boolean not null,
  created_at timestamptz not null default now()
);
create index receipt_lookups_user_idx on private.receipt_lookups (user_id, created_at desc);
alter table private.receipt_lookups enable row level security;
grant all on private.receipt_lookups to service_role;

-- A pasted message is plain text anyone can type, so it can only ASK what we already know. It never creates a payment.
-- Only the payer or beneficiary of a payment sees it; anything else looks exactly like "not found".
create function public.rpc_lookup_receipt(p_user uuid, p_receipt text) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare pay public.payments; v_found boolean := false; v_class text; v_ent text; r jsonb;
begin
  if p_receipt is null or p_receipt !~ '^[A-Z0-9]{10}$' then raise exception 'bad receipt' using errcode = '22023'; end if;
  if (select count(*) from private.receipt_lookups where user_id = p_user and created_at > now() - interval '1 hour') >= 10 then
    raise exception 'too_many_lookups'; end if;
  select * into pay from public.payments where mpesa_receipt = p_receipt and (payer_id = p_user or beneficiary_id = p_user);
  v_found := found;
  insert into private.receipt_lookups (user_id, receipt, found) values (p_user, p_receipt, v_found);
  if not v_found then return jsonb_build_object('found', false); end if;
  select c.name into v_class from public.fee_plans f join public.classes c on c.id = f.class_id where f.id = pay.fee_plan_id;
  select e.status::text into v_ent from public.entitlements e where e.payment_id = pay.id;
  r := jsonb_build_object('found', true, 'state', pay.state, 'amount', pay.amount, 'paid_at', pay.paid_at,
                          'class_name', v_class, 'entitlement', v_ent, 'for_self', pay.beneficiary_id = p_user);
  return r;
end $$;

-- ---------- bulk invitations ----------
alter table private.outbox add column dedupe_key text unique;

-- Queues one invitation message (email or sms) with no notification row. False if this exact one was already queued.
create function public.rpc_queue_message(p_actor uuid, p_class uuid, p_channel text, p_recipient text, p_title text, p_body text,
  p_dedupe text) returns boolean
language plpgsql security invoker set search_path = '' as $$
declare v_id bigint;
begin
  if p_channel not in ('email', 'sms') then raise exception 'bad channel' using errcode = '22023'; end if;
  if not private.actor_manages_class(p_actor, p_class, true) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_channel = 'email' and p_recipient !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'bad email' using errcode = '22023'; end if;
  if p_channel = 'sms' and p_recipient !~ '^\+254[0-9]{9}$' then raise exception 'bad phone' using errcode = '22023'; end if;
  insert into private.outbox (notification_id, channel, recipient, payload, dedupe_key)
  values (null, p_channel, p_recipient, jsonb_build_object('title', p_title, 'body', p_body), p_dedupe)
  on conflict (dedupe_key) do nothing returning id into v_id;
  return v_id is not null;
end $$;

-- ---------- Google Meet connection (refresh token is stored encrypted by the app) ----------
create table private.integrations (
  user_id uuid not null references auth.users(id) on delete cascade,
  provider text not null check (provider in ('google')),
  refresh_token_enc text not null,
  account_email text,
  created_at timestamptz not null default now(),
  primary key (user_id, provider)
);
alter table private.integrations enable row level security;
grant all on private.integrations to service_role;

create function public.rpc_save_integration(p_user uuid, p_provider text, p_token_enc text, p_email text) returns void
language plpgsql security invoker set search_path = '' as $$
begin
  insert into private.integrations (user_id, provider, refresh_token_enc, account_email) values (p_user, p_provider, p_token_enc, p_email)
  on conflict (user_id, provider) do update set refresh_token_enc = excluded.refresh_token_enc, account_email = excluded.account_email, created_at = now();
  perform private.write_audit(null, p_user, 'integration.connected', 'integration', p_provider, null, jsonb_build_object('email', p_email), null, 'teacher');
end $$;

create function public.rpc_get_integration(p_user uuid, p_provider text) returns jsonb
language sql security invoker set search_path = '' as $$
  select jsonb_build_object('token', refresh_token_enc, 'email', account_email) from private.integrations where user_id = p_user and provider = p_provider $$;

create function public.rpc_delete_integration(p_user uuid, p_provider text) returns void
language plpgsql security invoker set search_path = '' as $$
begin
  delete from private.integrations where user_id = p_user and provider = p_provider;
  perform private.write_audit(null, p_user, 'integration.disconnected', 'integration', p_provider, null, null, null, 'teacher');
end $$;

-- Stores a meeting link created at Google. Only class staff, only https, only for sessions that have not ended.
create function public.rpc_set_meeting(p_actor uuid, p_session uuid, p_url text, p_external text) returns void
language plpgsql security invoker set search_path = '' as $$
declare s public.sessions;
begin
  select * into s from public.sessions where id = p_session for update;
  if not found then raise exception 'no such session'; end if;
  if not private.actor_manages_class(p_actor, s.class_id, true) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_url is null or p_url !~ '^https://' then raise exception 'meeting link must be https' using errcode = '22023'; end if;
  update public.sessions set meeting_url = p_url, external_meeting_id = p_external where id = p_session;
  perform private.write_audit(s.org_id, p_actor, 'session.meeting_set', 'session', p_session::text, null,
    jsonb_build_object('provider', 'google_meet', 'external_id', p_external), null, 'teacher');
end $$;

-- ---------- live roster for the teacher's monitor ----------
create function public.rpc_live_roster(p_actor uuid, p_session uuid) returns table (
  enrollment_id uuid, student_id uuid, full_name text, status text, joined boolean, last_seen_at timestamptz,
  checks_sent int, checks_passed int, pending_claim boolean)
language plpgsql security invoker set search_path = '' as $$
declare v_class uuid;
begin
  select class_id into v_class from public.sessions where id = p_session;
  if v_class is null then raise exception 'no such session'; end if;
  if not private.actor_manages_class(p_actor, v_class, true) then raise exception 'not allowed' using errcode = '42501'; end if;
  return query
    select e.id, e.student_id, p.full_name,
      coalesce(r.effective_status::text, 'not_computed'),
      exists (select 1 from public.attendance_events ev where ev.session_id = p_session and ev.enrollment_id = e.id and ev.type in ('join','platform_join','code_submitted')),
      (select max(ev.occurred_at) from public.attendance_events ev where ev.session_id = p_session and ev.enrollment_id = e.id),
      (select count(*)::int from public.challenges c where c.session_id = p_session and c.enrollment_id = e.id),
      (select count(*)::int from public.challenges c where c.session_id = p_session and c.enrollment_id = e.id and c.answered_at is not null),
      exists (select 1 from public.connection_claims cc where cc.session_id = p_session and cc.enrollment_id = e.id and cc.status = 'pending')
    from public.enrollments e join public.profiles p on p.id = e.student_id
    left join public.attendance_records r on r.session_id = p_session and r.enrollment_id = e.id
    where e.class_id = v_class and e.status = 'approved'
    order by p.full_name;
end $$;

-- ---------- realtime: who may listen to which private channel ----------
-- Channels are `student:<user id>` (that student only) and `session:<session id>` (staff of that class).
-- Nobody gets an insert policy: only the server broadcasts, with the service key.
create function private.can_listen(p_topic text) returns boolean
language sql stable security definer set search_path = '' as $$
  select case
    when auth.uid() is null then false
    when p_topic like 'student:%' then p_topic = 'student:' || auth.uid()::text
    when p_topic like 'session:%' then exists (
      select 1 from public.sessions s where s.id::text = substr(p_topic, 9) and private.actor_manages_class(auth.uid(), s.class_id, true))
    else false end $$;
revoke execute on function private.can_listen(text) from public, anon;
grant execute on function private.can_listen(text) to authenticated;

do $$ begin
  if to_regclass('realtime.messages') is not null then
    execute 'alter table realtime.messages enable row level security';
    execute 'drop policy if exists eduquench_listen on realtime.messages';
    execute $p$create policy eduquench_listen on realtime.messages for select to authenticated
      using (extension = 'broadcast' and private.can_listen((select realtime.topic())))$p$;
  end if;
end $$;

-- ---------- grants ----------
do $$ declare f text; begin
  foreach f in array array[
    'public.rpc_start_phone_otp(uuid, bytea)', 'public.rpc_verify_phone_otp(uuid, bytea)', 'public.rpc_lookup_receipt(uuid, text)',
    'public.rpc_queue_message(uuid, uuid, text, text, text, text, text)', 'public.rpc_save_integration(uuid, text, text, text)',
    'public.rpc_get_integration(uuid, text)', 'public.rpc_delete_integration(uuid, text)', 'public.rpc_set_meeting(uuid, uuid, text, text)',
    'public.rpc_live_roster(uuid, uuid)', 'public.rpc_complete_profile(uuid, text, text, text, text, text, boolean, text, text)',
    'public.rpc_redeem_invitation(uuid, bytea)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
