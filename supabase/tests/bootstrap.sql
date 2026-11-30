-- Local stand-in for the Supabase platform pieces the schema depends on.
create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
grant anon, authenticated, service_role to postgres;
create schema auth;
create table auth.users (id uuid primary key default gen_random_uuid(), email text);
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;

-- Stand-in for Supabase Realtime's message table and topic() helper (policies are applied when the table exists).
create schema realtime;
create table realtime.messages (id bigint generated always as identity primary key, topic text not null, extension text not null, payload jsonb);
create function realtime.topic() returns text language sql stable as $$ select nullif(current_setting('realtime.topic', true), '') $$;
grant usage on schema realtime to authenticated, service_role;
grant select on realtime.messages to authenticated;
grant execute on function realtime.topic() to authenticated, service_role;
