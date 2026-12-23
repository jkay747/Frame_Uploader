-- Hub mode: a Mac left running at a house (the hub) keeps that house's frames up to date, and the
-- owner changes them from anywhere. Nothing here is a command queue: each row says what a frame
-- *should* have, and the hub works towards it, so a TV that was asleep catches up later.
--
-- wanted / wanted_id are written by the owner's other Mac; applied_id and problem by the hub.
-- A change is still pending while wanted_id and applied_id differ.

create table public.hubs (
  -- Chosen by the hub itself.
  id uuid primary key,
  owner_id uuid not null references auth.users (id) on delete cascade default auth.uid(),
  name text not null check (char_length(name) between 1 and 80),
  app_version text not null default '' check (char_length(app_version) <= 40),
  last_seen timestamptz,
  -- What the hub's frames are showing: home, guest or party.
  mode text not null default 'home' check (mode in ('home', 'guest', 'party')),
  wanted jsonb not null default '{}'::jsonb,
  wanted_id uuid,
  applied_id uuid,
  problem text,
  created_at timestamptz not null default now(),
  unique (id, owner_id)
);

create table public.hub_frames (
  hub_id uuid not null,
  id uuid not null,
  owner_id uuid not null default auth.uid(),
  -- 'samsung' for now; other frames a hub can drive (a Fraimic, say) can join later.
  kind text not null default 'samsung' check (char_length(kind) <= 40),
  name text not null check (char_length(name) <= 120),
  place text not null default '' check (char_length(place) <= 120),
  -- What the hub last saw: online, pictures, slideshow, albums, last refresh.
  status jsonb not null default '{}'::jsonb,
  reported_at timestamptz,
  wanted jsonb not null default '{}'::jsonb,
  wanted_id uuid,
  applied_id uuid,
  problem text,
  primary key (hub_id, id),
  unique (hub_id, id, owner_id),
  -- The owner is part of the key, so a frame can only be added to one's own hub.
  foreign key (hub_id, owner_id) references public.hubs (id, owner_id) on delete cascade
);

-- The pictures sent to a frame from another Mac. The hub puts them on, and takes off the ones that go.
create table public.hub_photos (
  id uuid primary key,
  hub_id uuid not null,
  frame_id uuid not null,
  owner_id uuid not null default auth.uid(),
  name text not null default '' check (char_length(name) <= 300),
  -- SHA-256 of the original plus its crop, so the same picture isn't sent twice.
  fingerprint text not null check (char_length(fingerprint) <= 300),
  -- "<owner>/<hub>/<frame>/<file>" in the hub-photos bucket.
  storage_path text not null unique,
  thumb_path text not null,
  created_at timestamptz not null default now(),
  unique (hub_id, frame_id, fingerprint),
  foreign key (hub_id, frame_id, owner_id) references public.hub_frames (hub_id, id, owner_id) on delete cascade,
  check (split_part(storage_path, '/', 1) = owner_id::text and split_part(thumb_path, '/', 1) = owner_id::text)
);

create index hubs_owner on public.hubs (owner_id);
create index hub_frames_owner on public.hub_frames (hub_id, owner_id);
create index hub_photos_frame on public.hub_photos (hub_id, frame_id, owner_id, created_at);

alter table public.hubs enable row level security;
alter table public.hub_frames enable row level security;
alter table public.hub_photos enable row level security;

revoke all on public.hubs, public.hub_frames, public.hub_photos from anon;
grant select, insert, update, delete on public.hubs, public.hub_frames, public.hub_photos to authenticated;

create policy "Owners manage their hubs" on public.hubs
  for all to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy "Owners manage their hubs' frames" on public.hub_frames
  for all to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy "Owners manage the pictures they sent" on public.hub_photos
  for all to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));

-- Private: only the owner's own Macs can read these. Pictures arrive already sized for the TV.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('hub-photos', 'hub-photos', false, 15728640, array['image/jpeg'])
on conflict (id) do nothing;

create policy "Owners read their hub pictures" on storage.objects
  for select to authenticated
  using (bucket_id = 'hub-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "Owners add hub pictures" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'hub-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "Owners remove their hub pictures" on storage.objects
  for delete to authenticated
  using (bucket_id = 'hub-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
