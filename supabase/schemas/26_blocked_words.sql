-- Blocked words for chat. A school admin keeps a list per school; a message from a student that contains one of the words (whole word,
-- any case) is refused, in class chat and in private messages. Staff of the class are never blocked. The refusal never repeats the word.
-- This is a basic safety net, not a promise: spelling tricks (l33t, spaces between letters) get through, and moderators still hide messages.
create table public.chat_blocked_words (
  org_id uuid not null references public.organizations(id) on delete cascade,
  word text not null check (word ~ '^[a-z0-9]([a-z0-9 ]{0,38}[a-z0-9])?$'),
  added_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (org_id, word)
);
alter table public.chat_blocked_words enable row level security;
revoke all on public.chat_blocked_words from public, anon, authenticated;

create function private.has_blocked_word(p_org uuid, p_body text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.chat_blocked_words w
    where w.org_id = p_org and lower(p_body) ~ ('(^|[^a-z0-9])' || w.word || '([^a-z0-9]|$)')) $$;

create function public.rpc_blocked_words(p_actor uuid, p_org uuid) returns setof text
language sql stable security invoker set search_path = '' as $$
  select w.word from public.chat_blocked_words w where w.org_id = p_org and private.can_link_guardian(p_actor, p_org) order by w.word $$;

create function public.rpc_blocked_word_add(p_actor uuid, p_org uuid, p_word text) returns void
language plpgsql security invoker set search_path = '' as $$
declare w text := lower(regexp_replace(btrim(coalesce(p_word, '')), '\s+', ' ', 'g'));
begin
  if not private.can_link_guardian(p_actor, p_org) then raise exception 'not allowed' using errcode = '42501'; end if;
  if w !~ '^[a-z0-9]([a-z0-9 ]{0,38}[a-z0-9])?$' then raise exception 'letters, numbers and spaces only, 1 to 40 characters' using errcode = '22023'; end if;
  if (select count(*) from public.chat_blocked_words where org_id = p_org) >= 200 then raise exception 'too many words' using errcode = '53400'; end if;
  insert into public.chat_blocked_words (org_id, word, added_by) values (p_org, w, p_actor) on conflict do nothing;
  if found then perform private.write_audit(p_org, p_actor, 'chat.word_blocked', 'chat_blocked_word', w, null, jsonb_build_object('word', w), null, 'user'); end if;
end $$;

create function public.rpc_blocked_word_remove(p_actor uuid, p_org uuid, p_word text) returns void
language plpgsql security invoker set search_path = '' as $$
begin
  if not private.can_link_guardian(p_actor, p_org) then raise exception 'not allowed' using errcode = '42501'; end if;
  delete from public.chat_blocked_words where org_id = p_org and word = lower(btrim(coalesce(p_word, '')));
  if found then perform private.write_audit(p_org, p_actor, 'chat.word_unblocked', 'chat_blocked_word', lower(btrim(p_word)), jsonb_build_object('word', lower(btrim(p_word))), null, null, 'user'); end if;
end $$;

-- Class chat: same as before plus the word check (students only).
create or replace function public.rpc_post_message(p_actor uuid, p_class uuid, p_kind text, p_body text, p_file uuid default null) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare c public.classes; v_id uuid; v_mod boolean; v_body text := btrim(coalesce(p_body, ''));
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_chat(p_actor, p_class) then raise exception 'not allowed' using errcode = '42501'; end if;
  if p_kind not in ('announcement', 'discussion') then raise exception 'bad kind' using errcode = '22023'; end if;
  if p_file is not null and v_body = '' then v_body := 'Shared a file'; end if;
  if char_length(v_body) not between 1 and 2000 then raise exception 'message must be 1 to 2000 characters' using errcode = '22023'; end if;
  v_mod := private.can_moderate(p_actor, p_class);
  if p_kind = 'announcement' and not v_mod then raise exception 'only staff post announcements' using errcode = '42501'; end if;
  if exists (select 1 from public.class_mutes m where m.class_id = p_class and m.student_id = p_actor) and not v_mod then raise exception 'muted' using errcode = '42501'; end if;
  if not v_mod and private.has_blocked_word(c.org_id, v_body) then raise exception 'blocked_word' using errcode = 'EQ001'; end if;
  if (select count(*) from public.class_messages m where m.class_id = p_class and m.author_id = p_actor and m.created_at > now() - interval '1 minute') >= 10 then
    raise exception 'slow_down' using errcode = '53400'; end if;
  if p_file is not null and not exists (select 1 from public.class_files f where f.id = p_file and f.class_id = p_class and f.uploader_id = p_actor
      and not exists (select 1 from public.class_messages x where x.attachment_id = f.id)) then
    raise exception 'file not available' using errcode = '22023'; end if;
  insert into public.class_messages (org_id, class_id, author_id, kind, body, attachment_id) values (c.org_id, p_class, p_actor, p_kind, v_body, p_file) returning id into v_id;
  return v_id;
end $$;

-- Private messages: same as before plus the word check (students only).
create or replace function public.rpc_dm_send(p_actor uuid, p_class uuid, p_student uuid, p_body text) returns uuid
language plpgsql security invoker set search_path = '' as $$
declare c public.classes; v_id uuid;
begin
  select * into c from public.classes where id = p_class;
  if not found or not private.can_dm(p_actor, p_class, p_student) then raise exception 'not allowed' using errcode = '42501'; end if;
  if not exists (select 1 from public.enrollments e where e.class_id = p_class and e.student_id = p_student and e.status = 'approved') then
    raise exception 'not an approved student of this class' using errcode = '22023'; end if;
  if char_length(btrim(coalesce(p_body, ''))) not between 1 and 2000 then raise exception 'message must be 1 to 2000 characters' using errcode = '22023'; end if;
  if not private.can_moderate(p_actor, p_class) and private.has_blocked_word(c.org_id, p_body) then raise exception 'blocked_word' using errcode = 'EQ001'; end if;
  if (select count(*) from public.class_dms d where d.author_id = p_actor and d.created_at > now() - interval '1 minute') >= 10 then
    raise exception 'slow_down' using errcode = '53400'; end if;
  insert into public.class_dms (org_id, class_id, student_id, author_id, body) values (c.org_id, p_class, p_student, p_actor, btrim(p_body)) returning id into v_id;
  insert into public.class_dm_reads (class_id, student_id, reader_id) values (p_class, p_student, p_actor)
    on conflict (class_id, student_id, reader_id) do update set read_at = clock_timestamp();
  return v_id;
end $$;

do $$ declare f text; begin
  foreach f in array array['public.rpc_blocked_words(uuid, uuid)', 'public.rpc_blocked_word_add(uuid, uuid, text)', 'public.rpc_blocked_word_remove(uuid, uuid, text)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
