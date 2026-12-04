do $$
declare s4 uuid := '00000000-0000-0000-0000-000000000004'; s5 uuid := '00000000-0000-0000-0000-000000000005'; org uuid := 'a0000000-0000-0000-0000-000000000001'; ok boolean; n int; nid uuid; i int;
begin
  update public.profiles set phone = '+254711000004', phone_verified_at = now(), whatsapp_opt_in_at = null where id = s4;
  update public.profiles set phone = null, phone_verified_at = null, whatsapp_opt_in_at = null where id = s5;

  ok := false; begin perform public.rpc_whatsapp_set(s5, true); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'cannot opt in without a verified phone');
  update public.profiles set phone = '+254711000005' where id = s5;
  ok := false; begin perform public.rpc_whatsapp_set(s5, true); exception when invalid_parameter_value then ok := true; end;
  perform t.ok(ok, 'a phone that is set but not verified is not enough');
  perform t.ok((public.rpc_whatsapp_status(s4)->>'opted_in')::boolean = false and (public.rpc_whatsapp_status(s4)->>'verified')::boolean, 'status starts off, phone verified');
  perform t.ok(public.rpc_whatsapp_status(s4)->>'phone' not like '%711000004%', 'the status shows a masked number');

  -- no opt-in: no WhatsApp row
  nid := public.rpc_notify(s4, org, 'refund.paid', 'Refund sent', 'KES 100 was sent back.', true, array['email', 'whatsapp'], 'wa-1');
  perform t.ok(not exists (select 1 from private.outbox where notification_id = nid and channel = 'whatsapp'), 'nothing is queued before the person opts in');

  perform public.rpc_whatsapp_set(s4, true);
  perform t.ok((public.rpc_whatsapp_status(s4)->>'opted_in')::boolean, 'opted in');
  perform t.ok(exists (select 1 from private.audit_log where action = 'whatsapp.opt_in' and entity_id = s4::text), 'opt-in is audited');
  nid := public.rpc_notify(s4, org, 'refund.paid', 'Refund sent', 'KES 200 was sent back.', true, array['whatsapp'], 'wa-2');
  perform t.ok((select recipient from private.outbox where notification_id = nid and channel = 'whatsapp') = '254711000004', 'queued to the number in digits, no plus sign');
  perform t.ok((select payload->>'title' from private.outbox where notification_id = nid and channel = 'whatsapp') = 'Refund sent', 'payload carries title and body');
  nid := public.rpc_notify(s4, org, 'x', 'T', 'B', true, array['email', 'push'], 'wa-3');
  perform t.ok(not exists (select 1 from private.outbox where notification_id = nid and channel = 'whatsapp'), 'only queued when the WhatsApp channel is asked for');

  -- phone change clears consent
  update public.profiles set phone = '+254711000044' where id = s4;
  perform t.ok((public.rpc_whatsapp_status(s4)->>'opted_in')::boolean = false, 'changing the phone number switches WhatsApp off');
  update public.profiles set phone_verified_at = now() where id = s4;
  nid := public.rpc_notify(s4, org, 'x', 'T', 'B', true, array['whatsapp'], 'wa-4');
  perform t.ok(not exists (select 1 from private.outbox where notification_id = nid and channel = 'whatsapp'), 'a new number gets nothing until the person opts in again');

  -- STOP
  perform public.rpc_whatsapp_set(s4, true);
  perform t.ok(public.rpc_whatsapp_stop('254711000099') = 0, 'STOP from an unknown number changes nobody');
  perform t.ok(public.rpc_whatsapp_stop('not-a-number') = 0 and public.rpc_whatsapp_stop(null) = 0, 'malformed numbers are ignored');
  perform t.ok(public.rpc_whatsapp_stop('254711000044') = 1, 'STOP switches off the owner of that number');
  perform t.ok((public.rpc_whatsapp_status(s4)->>'opted_in')::boolean = false and exists (select 1 from private.audit_log where action = 'whatsapp.opt_out' and reason = 'replied STOP'), 'opted out and audited');
  perform t.ok(public.rpc_whatsapp_stop('254711000044') = 0, 'a second STOP changes nothing');

  -- daily cap of 10
  perform public.rpc_whatsapp_set(s4, true);
  for i in 1..12 loop perform public.rpc_notify(s4, org, 'x', 'Cap ' || i, 'B', true, array['whatsapp'], 'wa-cap-' || i); end loop;
  select count(*) into n from private.outbox o join public.notifications nn on nn.id = o.notification_id where o.channel = 'whatsapp' and nn.user_id = s4 and o.created_at > now() - interval '1 day';
  perform t.ok(n = 10, format('no more than 10 WhatsApp messages a day to one person (got %s)', n));
  perform t.ok(exists (select 1 from public.notifications where user_id = s4 and title = 'Cap 12'), 'the in-app notification is still created past the cap');
  perform t.ok(public.rpc_verify_audit_chain() is null, 'audit chain intact');
end $$;
