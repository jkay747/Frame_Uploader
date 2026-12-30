-- Parties keep people's photos and email addresses only as long as they're useful, and emails about a party
-- go only to guests who asked, with a way to stop them.

-- 1. The link by email is something a guest asks for, not the default.
alter table public.party_guests alter column wants_link set default false;

-- The "stop these emails" link carries this, so it works on any device without signing in.
alter table public.party_guests add column email_token uuid not null default gen_random_uuid() unique;

-- Leaving wants_link out keeps what the guest chose before (no, if they never chose).
create or replace function public.join_party(party_code text, guest_name text default '', wants_link boolean default null)
returns table (id uuid, code text, name text, uploads_open boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  found public.parties;
  uid uuid := (select auth.uid());
begin
  if uid is null then
    raise exception 'Sign in first';
  end if;
  select * into found from public.parties p where p.code = lower(party_code);
  if found.id is null then
    raise exception 'No party with that code';
  end if;
  if found.host_id <> uid then
    insert into public.party_guests as g (party_id, user_id, name, email, wants_link)
    values (
      found.id, uid, left(coalesce(guest_name, ''), 60),
      coalesce((select u.email from auth.users u where u.id = uid), ''), coalesce(join_party.wants_link, false)
    )
    on conflict on constraint party_guests_pkey do update
      set name = case when excluded.name <> '' then excluded.name else g.name end,
          wants_link = coalesce(join_party.wants_link, g.wants_link);
  end if;
  return query select found.id, found.code, found.name, found.uploads_open;
end;
$$;

-- Stops the emails about one party. Returns whether the link was a real one.
create function public.stop_party_emails(token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.party_guests set wants_link = false where email_token = token;
  return found;
end;
$$;

revoke execute on function public.stop_party_emails(uuid) from public;
grant execute on function public.stop_party_emails(uuid) to anon, authenticated;

-- 2. A party is deleted 12 months after its last photo was added (or after it started, if it has none).
create function private.party_is_over(p uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select greatest(
    (select created_at from public.parties where id = p),
    (select max(created_at) from public.party_photos where party_id = p)
  ) < now() - interval '12 months';
$$;

revoke execute on function private.party_is_over(uuid) from public, anon, authenticated;

-- Photos of parties that are over, and any whose party is already gone.
create function public.expired_party_files(batch integer default 500)
returns table (bucket text, path text)
language sql
stable
security definer
set search_path = ''
as $$
  select o.bucket_id, o.name
  from storage.objects o
  where o.bucket_id = 'party-photos'
    and split_part(o.name, '/', 1) not in (
      select p.id::text from public.parties p where not private.party_is_over(p.id)
    )
  order by o.name
  limit batch;
$$;

create function public.delete_expired_parties()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  gone integer;
begin
  delete from public.parties p where private.party_is_over(p.id);
  get diagnostics gone = row_count;
  return gone;
end;
$$;

revoke execute on function public.expired_party_files(integer) from public, anon, authenticated;
grant execute on function public.expired_party_files(integer) to service_role;
revoke execute on function public.delete_expired_parties() from public, anon, authenticated;
grant execute on function public.delete_expired_parties() to service_role;
