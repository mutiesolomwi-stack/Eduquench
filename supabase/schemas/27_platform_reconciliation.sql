-- Platform reconciliation (ARD section 8): after a meeting ends, the platform's own participant list is compared with Eduquench's evidence.
--  * Participants are matched to students only by Google account (email, or an account link a teacher confirmed). NEVER by name alone.
--  * A match writes platform_join / platform_leave events, which lift the record's confidence; platform data never grants presence by itself.
--  * Differences are raised as flags and the record waits as pending_review until the teacher resolves the flag. Nothing is changed silently.
alter table public.sessions add column meeting_organizer uuid references auth.users(id) on delete set null;

create or replace function public.rpc_set_meeting(p_actor uuid, p_session uuid, p_url text, p_external text) returns void
language plpgsql security invoker set search_path = '' as $$
declare s public.sessions;
begin
  select * into s from public.sessions where id = p_session for update;
  if not found then raise exception 'no such session'; end if;
  if not private.actor_manages_class(p_actor, s.class_id, true) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_url is null or p_url !~ '^https://' then raise exception 'meeting link must be https' using errcode = '22023'; end if;
  update public.sessions set meeting_url = p_url, external_meeting_id = p_external, meeting_organizer = p_actor where id = p_session;
  perform private.write_audit(s.org_id, p_actor, 'session.meeting_set', 'session', p_session::text, null,
    jsonb_build_object('provider', 'google_meet', 'external_id', p_external), null, 'teacher');
end $$;

drop table public.platform_participants;   -- an unused placeholder from the first schema; replaced by this definition
create table public.platform_participants (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  session_id uuid not null references public.sessions(id) on delete cascade,
  external_id text not null check (char_length(external_id) between 1 and 300),
  kind text not null check (kind in ('signed_in', 'anonymous', 'phone')),
  platform_user text check (char_length(platform_user) <= 200),
  display_name text not null default '' check (char_length(display_name) <= 200),
  email text check (char_length(email) <= 320),
  joined_at timestamptz not null, left_at timestamptz not null,
  seconds_present int not null check (seconds_present between 0 and 86400),
  enrollment_id uuid references public.enrollments(id) on delete set null,
  match_method text check (match_method in ('email', 'linked_account', 'teacher')),
  fetched_at timestamptz not null default now(),
  unique (session_id, external_id), check (left_at >= joined_at)
);
create index platform_participants_session_idx on public.platform_participants (session_id);
-- A Google account a teacher confirmed belongs to a student, so later sessions match without asking again.
create table public.platform_identities (
  org_id uuid not null references public.organizations(id) on delete cascade,
  platform_user text not null check (char_length(platform_user) <= 200),
  student_id uuid not null references auth.users(id) on delete cascade,
  confirmed_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (org_id, platform_user)
);
create table public.reconciliation_flags (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  session_id uuid not null references public.sessions(id) on delete cascade,
  enrollment_id uuid not null references public.enrollments(id) on delete cascade,
  kind text not null check (kind in ('not_in_meeting', 'short_stay', 'platform_only')),
  platform_seconds int not null default 0, eduquench_seconds int not null default 0,
  created_at timestamptz not null default now(),
  resolved_at timestamptz, resolved_by uuid references auth.users(id) on delete set null, resolution text check (char_length(resolution) <= 500)
);
create unique index reconciliation_flags_open_uniq on public.reconciliation_flags (session_id, enrollment_id) where resolved_at is null;
create table public.platform_syncs (
  session_id uuid primary key references public.sessions(id) on delete cascade,
  state text not null default 'pending' check (state in ('pending', 'done', 'no_data', 'error', 'needs_reconnect')),
  attempts int not null default 0, next_at timestamptz, last_error text check (char_length(last_error) <= 200), fetched_at timestamptz
);
alter table public.platform_participants enable row level security; alter table public.platform_identities enable row level security;
alter table public.reconciliation_flags enable row level security; alter table public.platform_syncs enable row level security;
revoke all on public.platform_participants, public.platform_identities, public.reconciliation_flags, public.platform_syncs from public, anon, authenticated;

create or replace function private.compute_attendance(p_session uuid, p_enrollment uuid)
returns public.attendance_records language plpgsql security definer set search_path = '' as $$
declare
  s public.sessions; e public.enrollments; rules jsonb;
  v_grace interval; v_late int; v_early int; v_min_pct numeric; v_min_checks int;
  v_first timestamptz; v_last timestamptz; v_left timestamptz; v_secs numeric := 0;
  v_sent int; v_passed int; v_required int; v_dur numeric;
  v_status public.attendance_status; v_pending boolean; v_late_m int := 0; v_early_m int := 0;
  v_override public.attendance_status; v_conf public.confidence_level; v_platform boolean;
  rec record; prev_t timestamptz; prev_type public.event_type; out public.attendance_records;
begin
  select * into s from public.sessions where id = p_session;
  select * into e from public.enrollments where id = p_enrollment;
  rules := coalesce(s.frozen_rules, (select c.rules from public.classes c where c.id = s.class_id));
  v_grace := make_interval(mins => coalesce((rules->>'grace_minutes')::int, 10));
  v_late := coalesce((rules->>'late_minutes')::int, 20);
  v_early := coalesce((rules->>'early_minutes')::int, 20);
  v_min_pct := coalesce((rules->>'min_presence_pct')::numeric, 75);
  v_min_checks := coalesce((rules->>'min_checks')::int, 2);
  v_dur := extract(epoch from (s.ends_at - s.starts_at));

  -- Presence = sum of gaps between consecutive evidence points that are within the grace period.
  -- A leave event ends presence: the gap after it is not counted.
  for rec in
    select occurred_at, type from public.attendance_events
    where session_id = p_session and enrollment_id = p_enrollment
      and type in ('join','heartbeat','code_submitted','challenge_answered','leave')
      and occurred_at <= s.ends_at + v_grace
    order by occurred_at, id
  loop
    if v_first is null then v_first := rec.occurred_at; end if;
    if prev_t is not null and prev_type <> 'leave' and rec.occurred_at - prev_t <= v_grace then
      v_secs := v_secs + extract(epoch from (least(rec.occurred_at, s.ends_at) - least(prev_t, s.ends_at)));
    end if;
    if rec.type = 'leave' then v_left := rec.occurred_at; else v_left := null; end if;
    prev_t := rec.occurred_at; prev_type := rec.type; v_last := rec.occurred_at;
  end loop;
  -- Tail: last point to the end of the session counts if the student did not leave and it is within grace.
  if prev_t is not null and prev_type <> 'leave' and now() >= s.ends_at
     and s.ends_at > prev_t and s.ends_at - prev_t <= v_grace then
    v_secs := v_secs + extract(epoch from (s.ends_at - prev_t));
  end if;

  select count(*) filter (where sent_at is not null or due_at <= now()),
         count(*) filter (where passed is true)
    into v_sent, v_passed from public.challenges where session_id = p_session and enrollment_id = p_enrollment;
  v_required := case when v_sent < 3 then v_sent else v_min_checks end;

  select exists (select 1 from public.connection_claims
                 where session_id = p_session and enrollment_id = p_enrollment and status = 'pending')
      or exists (select 1 from public.reconciliation_flags rf
                 where rf.session_id = p_session and rf.enrollment_id = p_enrollment and rf.resolved_at is null) into v_pending;
  select exists (select 1 from public.attendance_events
                 where session_id = p_session and enrollment_id = p_enrollment
                   and type in ('platform_join','platform_leave')) into v_platform;

  if v_first is not null then
    v_late_m := greatest(0, floor(extract(epoch from (v_first - s.starts_at)) / 60)::int);
    v_early_m := greatest(0, floor(extract(epoch from (s.ends_at - coalesce(v_left, v_last))) / 60)::int);
    if v_left is null and now() < s.ends_at then v_early_m := 0; end if;  -- still in the lesson
  end if;

  if v_pending then v_status := 'pending_review';          -- an open connection claim waits for the teacher, even with no evidence
  elsif v_first is null then v_status := 'absent';
  elsif v_late_m > v_late then v_status := 'late';
  elsif v_left is not null and v_early_m > v_early then v_status := 'left_early';
  elsif v_secs / nullif(v_dur, 0) * 100 >= v_min_pct and v_passed >= v_required then v_status := 'verified_present';
  else v_status := 'partial';
  end if;

  v_conf := case when v_platform and v_passed >= v_required then 'high'
                 when v_platform then 'medium' else 'low' end;

  select o.status into v_override from public.overrides o
    where o.session_id = p_session and o.enrollment_id = p_enrollment order by o.created_at desc, o.id desc limit 1;

  insert into public.attendance_records as a (org_id, session_id, enrollment_id, student_id, computed_status, effective_status,
      seconds_present, late_minutes, early_minutes, checks_sent, checks_passed, confidence, computed_at)
  values (s.org_id, p_session, p_enrollment, e.student_id, v_status, coalesce(v_override, v_status),
      round(v_secs)::int, v_late_m, v_early_m, v_sent, v_passed, v_conf, now())
  on conflict (session_id, enrollment_id) do update set
      computed_status = excluded.computed_status, effective_status = excluded.effective_status,
      seconds_present = excluded.seconds_present, late_minutes = excluded.late_minutes,
      early_minutes = excluded.early_minutes, checks_sent = excluded.checks_sent,
      checks_passed = excluded.checks_passed, confidence = excluded.confidence, computed_at = now()
  returning a.* into out;
  return out;
end $$;

-- Ties one participant to one approved enrollment and writes the platform events (once per participant).
create function private.attach_participant(p_participant uuid, p_enrollment uuid, p_method text) returns void
language plpgsql security definer set search_path = '' as $$
declare pp public.platform_participants; e public.enrollments;
begin
  select * into pp from public.platform_participants where id = p_participant;
  select * into e from public.enrollments where id = p_enrollment and status = 'approved';
  if pp.id is null or e.id is null or e.class_id <> (select class_id from public.sessions where id = pp.session_id) then return; end if;
  update public.platform_participants set enrollment_id = e.id, match_method = p_method where id = pp.id;
  insert into public.attendance_events (org_id, session_id, enrollment_id, student_id, type, occurred_at, meta)
  select pp.org_id, pp.session_id, e.id, e.student_id, t.ty::public.event_type, t.at, jsonb_build_object('participant', pp.id, 'method', p_method)
  from (values ('platform_join', pp.joined_at), ('platform_leave', pp.left_at)) as t(ty, at)
  where not exists (select 1 from public.attendance_events x where x.session_id = pp.session_id and x.enrollment_id = e.id
                    and x.type = t.ty::public.event_type and x.meta->>'participant' = pp.id::text);
end $$;

-- Compares platform data with Eduquench evidence for one ended session and raises flags. Never changes a status by itself:
-- an open flag makes compute_attendance return pending_review until a teacher resolves it.
create function private.reconcile_session(p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.sessions; rules jsonb; v_dur numeric; v_min numeric; e record; rec public.attendance_records; v_plat numeric; v_has boolean; v_kind text;
  v_matched_any boolean; v_new int := 0; v_cleared int := 0;
begin
  select * into s from public.sessions where id = p_session;
  rules := coalesce(s.frozen_rules, (select c.rules from public.classes c where c.id = s.class_id));
  v_dur := extract(epoch from (s.ends_at - s.starts_at)); v_min := coalesce((rules->>'min_presence_pct')::numeric, 75);
  v_matched_any := exists (select 1 from public.platform_participants where session_id = p_session and enrollment_id is not null);
  -- A "not in meeting" flag is withdrawn when the student has since been matched (for example by the teacher).
  update public.reconciliation_flags f set resolved_at = clock_timestamp(), resolution = 'A matching participant was found later'
   where f.session_id = p_session and f.resolved_at is null and f.kind = 'not_in_meeting'
     and exists (select 1 from public.platform_participants pp where pp.session_id = p_session and pp.enrollment_id = f.enrollment_id);
  get diagnostics v_cleared = row_count;
  for e in select id from public.enrollments where class_id = s.class_id and status = 'approved' loop
    if exists (select 1 from public.reconciliation_flags f where f.session_id = p_session and f.enrollment_id = e.id and f.resolved_at is null) then
      perform private.compute_attendance(p_session, e.id); continue; end if;
    rec := private.compute_attendance(p_session, e.id);
    -- Only judge when matching demonstrably works for this session (somebody was matched).
    if not v_matched_any then continue; end if;
    select coalesce(sum(seconds_present), 0), count(*) > 0 into v_plat, v_has from public.platform_participants where session_id = p_session and enrollment_id = e.id;
    v_plat := least(v_plat, v_dur); v_kind := null;
    if not v_has and rec.computed_status in ('verified_present', 'partial', 'late', 'left_early') then v_kind := 'not_in_meeting';
    elsif v_has and v_plat < 0.25 * v_dur and rec.computed_status = 'verified_present' then v_kind := 'short_stay';
    elsif v_has and v_plat >= v_min / 100 * v_dur and rec.computed_status = 'absent' then v_kind := 'platform_only';
    end if;
    if v_kind is not null then
      insert into public.reconciliation_flags (org_id, session_id, enrollment_id, kind, platform_seconds, eduquench_seconds)
      values (s.org_id, p_session, e.id, v_kind, round(v_plat)::int, rec.seconds_present);
      perform private.compute_attendance(p_session, e.id);
      v_new := v_new + 1;
    end if;
  end loop;
  return jsonb_build_object('flags', v_new, 'cleared', v_cleared, 'matching_worked', v_matched_any);
end $$;

-- Stores the fetched participant list (one object per participant: id, kind, user, name, email, joined, left, seconds) and reconciles.
create function public.rpc_platform_store(p_session uuid, p_participants jsonb) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare s public.sessions; x jsonb; v_id uuid; v_enr uuid; v_email text; v_user text; v_kind text; n int := 0; m int := 0; r jsonb;
begin
  select * into s from public.sessions where id = p_session for update;
  if not found or s.status <> 'ended' then raise exception 'session has not ended' using errcode = '22023'; end if;
  if jsonb_typeof(p_participants) <> 'array' or jsonb_array_length(p_participants) > 2000 then raise exception 'bad participant list' using errcode = '22023'; end if;
  for x in select * from jsonb_array_elements(p_participants) loop
    v_kind := x->>'kind'; v_user := nullif(x->>'user', ''); v_email := nullif(lower(btrim(x->>'email')), '');
    insert into public.platform_participants as pp (org_id, session_id, external_id, kind, platform_user, display_name, email, joined_at, left_at, seconds_present)
    values (s.org_id, p_session, x->>'id', v_kind, v_user, left(coalesce(x->>'name', ''), 200), v_email,
            (x->>'joined')::timestamptz, (x->>'left')::timestamptz, (x->>'seconds')::int)
    on conflict (session_id, external_id) do update set joined_at = excluded.joined_at, left_at = excluded.left_at, seconds_present = excluded.seconds_present,
      display_name = excluded.display_name, email = coalesce(excluded.email, pp.email), platform_user = coalesce(excluded.platform_user, pp.platform_user), fetched_at = now()
    returning pp.id, pp.enrollment_id into v_id, v_enr;
    n := n + 1;
    if v_enr is null and v_kind = 'signed_in' then
      -- 1) a Google account a teacher already confirmed; 2) the account's email equals the student's Eduquench email. Never by name.
      select e.id into v_enr from public.platform_identities i join public.enrollments e on e.student_id = i.student_id and e.class_id = s.class_id and e.status = 'approved'
        where i.org_id = s.org_id and i.platform_user = v_user limit 1;
      if v_enr is not null then perform private.attach_participant(v_id, v_enr, 'linked_account');
      elsif v_email is not null then
        select e.id into v_enr from public.enrollments e join public.profiles p on p.id = e.student_id
          where e.class_id = s.class_id and e.status = 'approved' and lower(p.email) = v_email limit 1;
        if v_enr is not null then perform private.attach_participant(v_id, v_enr, 'email'); end if;
      end if;
      if v_enr is not null then m := m + 1; end if;
    elsif v_enr is not null then
      perform private.attach_participant(v_id, v_enr, (select match_method from public.platform_participants where id = v_id));
    end if;
  end loop;
  r := private.reconcile_session(p_session);
  perform private.write_audit(s.org_id, null, 'platform.reconciled', 'session', p_session::text, null,
    jsonb_build_object('participants', n, 'matched', m) || r, null, 'job');
  return jsonb_build_object('participants', n, 'matched', m) || r;
end $$;

-- Participants nobody could be matched to, for the teacher.
create function public.rpc_platform_unmatched(p_actor uuid, p_session uuid) returns table (id uuid, kind text, display_name text, platform_user text, seconds_present int)
language sql stable security invoker set search_path = '' as $$
  select pp.id, pp.kind, pp.display_name, pp.platform_user, pp.seconds_present from public.platform_participants pp join public.sessions s on s.id = pp.session_id
  where pp.session_id = p_session and pp.enrollment_id is null and private.actor_manages_class(p_actor, s.class_id, true) order by pp.display_name, pp.id $$;

-- The teacher says "this participant is this student". Optionally remember the Google account for next time.
create function public.rpc_platform_match(p_actor uuid, p_participant uuid, p_student uuid, p_remember boolean default false) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare pp public.platform_participants; s public.sessions; v_enr uuid;
begin
  select * into pp from public.platform_participants where id = p_participant for update;
  if not found then raise exception 'no such participant' using errcode = '22023'; end if;
  select * into s from public.sessions where id = pp.session_id;
  if not private.actor_manages_class(p_actor, s.class_id, true) then raise exception 'not allowed' using errcode = '42501'; end if;
  if pp.enrollment_id is not null then raise exception 'already matched' using errcode = '22023'; end if;
  select id into v_enr from public.enrollments where class_id = s.class_id and student_id = p_student and status = 'approved';
  if v_enr is null then raise exception 'not an approved student of this class' using errcode = '22023'; end if;
  perform private.attach_participant(pp.id, v_enr, 'teacher');
  if p_remember and pp.kind = 'signed_in' and pp.platform_user is not null then
    insert into public.platform_identities (org_id, platform_user, student_id, confirmed_by) values (s.org_id, pp.platform_user, p_student, p_actor)
    on conflict (org_id, platform_user) do update set student_id = excluded.student_id, confirmed_by = excluded.confirmed_by;
  end if;
  perform private.write_audit(s.org_id, p_actor, 'platform.matched', 'platform_participant', pp.id::text, null,
    jsonb_build_object('student', p_student, 'session', s.id, 'remembered', coalesce(p_remember, false)), null, 'teacher');
  return private.reconcile_session(s.id);
end $$;

-- Open differences for the classes this person manages.
create function public.rpc_reconciliation_flags(p_actor uuid) returns table (flag_id uuid, kind text, session_id uuid, session_title text, class_name text, student_name text, platform_seconds int, eduquench_seconds int, created_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select f.id, f.kind, f.session_id, s.title, c.name, p.full_name, f.platform_seconds, f.eduquench_seconds, f.created_at
  from public.reconciliation_flags f join public.sessions s on s.id = f.session_id join public.classes c on c.id = s.class_id
    join public.enrollments e on e.id = f.enrollment_id join public.profiles p on p.id = e.student_id
  where f.resolved_at is null and private.actor_manages_class(p_actor, s.class_id, true) order by f.created_at limit 200 $$;

create function public.rpc_reconciliation_resolve(p_actor uuid, p_flag uuid, p_note text) returns void
language plpgsql security invoker set search_path = '' as $$
declare f public.reconciliation_flags; s public.sessions;
begin
  select * into f from public.reconciliation_flags where id = p_flag for update;
  if not found or f.resolved_at is not null then raise exception 'no open flag' using errcode = '22023'; end if;
  select * into s from public.sessions where id = f.session_id;
  if not private.actor_manages_class(p_actor, s.class_id, true) then raise exception 'not allowed' using errcode = '42501'; end if;
  if char_length(btrim(coalesce(p_note, ''))) not between 3 and 500 then raise exception 'a note of 3 to 500 characters is required' using errcode = '22023'; end if;
  update public.reconciliation_flags set resolved_at = clock_timestamp(), resolved_by = p_actor, resolution = btrim(p_note) where id = p_flag;
  perform private.compute_attendance(f.session_id, f.enrollment_id);
  perform private.write_audit(s.org_id, p_actor, 'platform.flag_resolved', 'reconciliation_flag', p_flag::text, jsonb_build_object('kind', f.kind), null, btrim(p_note), 'teacher');
end $$;

-- Job support: ended Meet sessions that still need their participant list.
create function public.rpc_sessions_to_reconcile(p_limit int default 5) returns table (session_id uuid, organizer uuid, meeting_url text, starts_at timestamptz, ends_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select s.id, s.meeting_organizer, s.meeting_url, s.starts_at, s.ends_at from public.sessions s left join public.platform_syncs y on y.session_id = s.id
  where s.status = 'ended' and s.meeting_organizer is not null and s.meeting_url like 'https://meet.google.com/%'
    and s.ends_at < now() - interval '10 minutes' and s.ends_at > now() - interval '3 days'
    and (y.session_id is null or (y.state = 'pending' and (y.next_at is null or y.next_at <= clock_timestamp())))
  order by s.ends_at limit least(greatest(coalesce(p_limit, 5), 1), 20) $$;

create function public.rpc_platform_sync_result(p_session uuid, p_state text, p_error text default null) returns void
language plpgsql security invoker set search_path = '' as $$
declare n int; st text := p_state;
begin
  if p_state not in ('done', 'no_data', 'retry', 'needs_reconnect', 'error') then raise exception 'bad state' using errcode = '22023'; end if;
  insert into public.platform_syncs (session_id) values (p_session) on conflict do nothing;
  select attempts + 1 into n from public.platform_syncs where session_id = p_session for update;
  if st = 'retry' then
    st := case when n >= 8 then 'error' else 'pending' end;
  elsif st = 'no_data' and n < 4 then st := 'pending';                      -- Meet can take a while to publish; look again a few times
  end if;
  update public.platform_syncs set state = st, attempts = n, last_error = left(p_error, 200),
    fetched_at = case when p_state = 'done' then clock_timestamp() else fetched_at end,
    next_at = case when st = 'pending' then clock_timestamp() + make_interval(mins => least(120, 10 * n)) else null end where session_id = p_session;
end $$;

do $$ declare f text; begin
  foreach f in array array['public.rpc_platform_store(uuid, jsonb)', 'public.rpc_platform_unmatched(uuid, uuid)', 'public.rpc_platform_match(uuid, uuid, uuid, boolean)',
    'public.rpc_reconciliation_flags(uuid)', 'public.rpc_reconciliation_resolve(uuid, uuid, text)', 'public.rpc_sessions_to_reconcile(int)', 'public.rpc_platform_sync_result(uuid, text, text)',
    'public.rpc_set_meeting(uuid, uuid, text, text)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
revoke execute on function private.attach_participant(uuid, uuid, text), private.reconcile_session(uuid) from public, anon, authenticated;
grant execute on function private.attach_participant(uuid, uuid, text), private.reconcile_session(uuid) to service_role;
