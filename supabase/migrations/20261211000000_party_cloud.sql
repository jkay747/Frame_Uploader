-- PixtureFrame party cloud: guests sign up, join a party by its code, add photos,
-- and get everyone's photos afterwards (web gallery or the Mac app).

create table public.parties (
  id uuid primary key default gen_random_uuid(),
  -- Short code used in links and the QR code, e.g. "k7m2p9qx".
  code text not null unique check (code ~ '^[a-z0-9]{6,16}$'),
  name text not null default 'the party' check (char_length(name) <= 80),
  host_id uuid not null references auth.users (id) on delete cascade default auth.uid(),
  uploads_open boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.party_guests (
  party_id uuid not null references public.parties (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  name text not null default '' check (char_length(name) <= 60),
  email text not null default '',
  -- Wants the link to everyone's photos after the party.
  wants_link boolean not null default true,
  joined_at timestamptz not null default now(),
  primary key (party_id, user_id)
);

create table public.party_photos (
  id uuid primary key default gen_random_uuid(),
  party_id uuid not null references public.parties (id) on delete cascade,
  uploader_id uuid not null references auth.users (id) on delete cascade default auth.uid(),
  -- "<party_id>/<file name>" in the party-photos bucket.
  storage_path text not null unique,
  -- The host hid it from the TV and the gallery.
  hidden boolean not null default false,
  created_at timestamptz not null default now()
);

create index party_photos_party_created on public.party_photos (party_id, created_at);
create index party_guests_user on public.party_guests (user_id);
create index party_photos_uploader on public.party_photos (uploader_id);
create index parties_host on public.parties (host_id);

-- Whether the signed-in user hosts or has joined the party. Security definer so policies
-- can use it without recursing through each other's row security.
create function public.is_party_member(p uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.parties where id = p and host_id = (select auth.uid()))
      or exists (select 1 from public.party_guests where party_id = p and user_id = (select auth.uid()));
$$;

create function public.is_party_host(p uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.parties where id = p and host_id = (select auth.uid()));
$$;

-- Joins a party by its code (guests know the code from the QR code). Returns the party.
create function public.join_party(party_code text, guest_name text default '', wants_link boolean default true)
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
      coalesce((select u.email from auth.users u where u.id = uid), ''), join_party.wants_link
    )
    on conflict on constraint party_guests_pkey do update
      set name = case when excluded.name <> '' then excluded.name else g.name end,
          wants_link = excluded.wants_link;
  end if;
  return query select found.id, found.code, found.name, found.uploads_open;
end;
$$;

revoke execute on function public.join_party(text, text, boolean) from public, anon;
grant execute on function public.join_party(text, text, boolean) to authenticated;
revoke execute on function public.is_party_member(uuid) from public, anon;
grant execute on function public.is_party_member(uuid) to authenticated;
revoke execute on function public.is_party_host(uuid) from public, anon;
grant execute on function public.is_party_host(uuid) to authenticated;

alter table public.parties enable row level security;
alter table public.party_guests enable row level security;
alter table public.party_photos enable row level security;

create policy "Members see their parties" on public.parties
  for select to authenticated using (public.is_party_member(id));
create policy "Anyone signed in hosts a party" on public.parties
  for insert to authenticated with check (host_id = (select auth.uid()));
create policy "Hosts change their parties" on public.parties
  for update to authenticated using (host_id = (select auth.uid())) with check (host_id = (select auth.uid()));
create policy "Hosts delete their parties" on public.parties
  for delete to authenticated using (host_id = (select auth.uid()));

create policy "Hosts see their guests, guests see themselves" on public.party_guests
  for select to authenticated using (user_id = (select auth.uid()) or public.is_party_host(party_id));
create policy "Guests leave" on public.party_guests
  for delete to authenticated using (user_id = (select auth.uid()) or public.is_party_host(party_id));

create policy "Members see visible photos; hosts see all" on public.party_photos
  for select to authenticated using (
    public.is_party_host(party_id) or (not hidden and public.is_party_member(party_id))
  );
create policy "Members add photos while uploads are open" on public.party_photos
  for insert to authenticated with check (
    uploader_id = (select auth.uid())
    and public.is_party_member(party_id)
    and exists (select 1 from public.parties p where p.id = party_id and p.uploads_open)
    and split_part(storage_path, '/', 1) = party_id::text
  );
create policy "Hosts hide photos" on public.party_photos
  for update to authenticated using (public.is_party_host(party_id)) with check (public.is_party_host(party_id));
create policy "Hosts and uploaders delete photos" on public.party_photos
  for delete to authenticated using (uploader_id = (select auth.uid()) or public.is_party_host(party_id));

-- Photos: private bucket, images only, 25 MB each. Paths are "<party_id>/<file>".
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('party-photos', 'party-photos', false, 26214400,
        array['image/jpeg', 'image/png', 'image/heic', 'image/heif', 'image/webp']);

create policy "Members read party photos" on storage.objects
  for select to authenticated using (
    bucket_id = 'party-photos'
    and public.is_party_member(((storage.foldername(name))[1])::uuid)
  );
create policy "Members upload party photos" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'party-photos'
    and public.is_party_member(((storage.foldername(name))[1])::uuid)
  );
create policy "Hosts and uploaders delete party photos" on storage.objects
  for delete to authenticated using (
    bucket_id = 'party-photos'
    and (owner_id = (select auth.uid())::text or public.is_party_host(((storage.foldername(name))[1])::uuid))
  );
