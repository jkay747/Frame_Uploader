-- The membership helpers are only for row level security; keep them out of the API.
create schema if not exists private;
grant usage on schema private to authenticated;
alter function public.is_party_member(uuid) set schema private;
alter function public.is_party_host(uuid) set schema private;
