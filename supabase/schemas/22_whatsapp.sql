-- WhatsApp notifications (Meta Cloud API). Strictly opt-in:
--   * a person turns it on themselves, and only with a verified phone number;
--   * changing the phone number switches it off (consent was for the old number);
--   * a "STOP" reply from that number switches it off at once;
--   * never more than 10 WhatsApp messages a day to one person;
--   * messages carry a title and a body only, never access links or codes (send those by email or push).
alter table public.profiles add column whatsapp_opt_in_at timestamptz;

create function private.profiles_phone_change() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.phone is distinct from old.phone then new.whatsapp_opt_in_at := null; end if;
  return new;
end $$;
create trigger profiles_phone_change before update of phone on public.profiles for each row execute function private.profiles_phone_change();

create function public.rpc_whatsapp_set(p_user uuid, p_on boolean) returns void
language plpgsql security invoker set search_path = '' as $$
declare p public.profiles;
begin
  select * into p from public.profiles where id = p_user for update;
  if not found then raise exception 'no profile' using errcode = '22023'; end if;
  if p_on and (p.phone is null or p.phone_verified_at is null) then raise exception 'phone_unverified' using errcode = '22023'; end if;
  if (p.whatsapp_opt_in_at is not null) = p_on then return; end if;
  update public.profiles set whatsapp_opt_in_at = case when p_on then now() else null end where id = p_user;
  perform private.write_audit(null, p_user, case when p_on then 'whatsapp.opt_in' else 'whatsapp.opt_out' end, 'profile', p_user::text, null,
    jsonb_build_object('phone_suffix', right(p.phone, 3)), null, 'user');
end $$;

create function public.rpc_whatsapp_status(p_user uuid) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object('phone', case when p.phone is null then null else left(p.phone, 4) || ' ••• ••' || right(p.phone, 2) end,
    'verified', p.phone_verified_at is not null, 'opted_in', p.whatsapp_opt_in_at is not null and p.phone_verified_at is not null)
  from public.profiles p where p.id = p_user $$;

-- An incoming "STOP" from a phone number (digits only, country code first, e.g. 254712345678). Returns how many people were switched off.
create function public.rpc_whatsapp_stop(p_digits text) returns int
language plpgsql security invoker set search_path = '' as $$
declare r record; n int := 0;
begin
  if p_digits is null or p_digits !~ '^254[0-9]{9}$' then return 0; end if;
  for r in select id, phone from public.profiles where phone = '+' || p_digits and whatsapp_opt_in_at is not null for update loop
    update public.profiles set whatsapp_opt_in_at = null where id = r.id;
    perform private.write_audit(null, null, 'whatsapp.opt_out', 'profile', r.id::text, null, jsonb_build_object('phone_suffix', right(r.phone, 3)), 'replied STOP', 'whatsapp');
    n := n + 1;
  end loop;
  return n;
end $$;

-- Same as before, plus the WhatsApp channel.
create or replace function private.notify(p_user uuid, p_org uuid, p_kind text, p_title text, p_body text, p_critical boolean,
  p_channels text[], p_dedupe text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; prefs public.notification_prefs; v_email text; s record; v_phone text;
begin
  insert into public.notifications (org_id, user_id, kind, title, body, critical, dedupe_key)
  values (p_org, p_user, p_kind, p_title, p_body, p_critical, p_dedupe)
  on conflict (dedupe_key) do nothing returning id into v_id;
  if v_id is null then return null; end if;                       -- already sent once
  select * into prefs from public.notification_prefs where user_id = p_user;
  if 'email' = any(p_channels) and (p_critical or coalesce(prefs.email, true)) then
    select email into v_email from public.profiles where id = p_user;
    if v_email is not null then
      insert into private.outbox (notification_id, channel, recipient, payload) values (v_id, 'email', v_email, jsonb_build_object('title', p_title, 'body', p_body));
    end if;
  end if;
  if 'push' = any(p_channels) and (p_critical or coalesce(prefs.push, true)) then
    for s in select endpoint, p256dh, auth from public.push_subscriptions where user_id = p_user loop
      insert into private.outbox (notification_id, channel, recipient, payload)
      values (v_id, 'push', s.endpoint, jsonb_build_object('title', p_title, 'body', p_body, 'url', '/dashboard', 'p256dh', s.p256dh, 'auth', s.auth));
    end loop;
  end if;
  if 'whatsapp' = any(p_channels) then
    select phone into v_phone from public.profiles where id = p_user and whatsapp_opt_in_at is not null and phone_verified_at is not null and phone ~ '^\+254[0-9]{9}$';
    if v_phone is not null and (select count(*) from private.outbox o join public.notifications n on n.id = o.notification_id
         where o.channel = 'whatsapp' and n.user_id = p_user and o.created_at > now() - interval '1 day') < 10 then
      insert into private.outbox (notification_id, channel, recipient, payload) values (v_id, 'whatsapp', substr(v_phone, 2), jsonb_build_object('title', p_title, 'body', p_body));
    end if;
  end if;
  return v_id;
end $$;

do $$ declare f text; begin
  foreach f in array array['public.rpc_whatsapp_set(uuid, boolean)', 'public.rpc_whatsapp_status(uuid)', 'public.rpc_whatsapp_stop(text)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
