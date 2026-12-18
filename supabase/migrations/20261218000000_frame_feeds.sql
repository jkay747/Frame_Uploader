-- Frame web feeds: a public link per frame that TRMNL, DAKboard, browsers on an Echo Show or Fire TV,
-- Raspberry Pi kiosks and other "show this URL" frames can follow. The Mac uploads the current
-- picture (current.jpg), the rotation (photos/<item>.jpg) and feed.json under
-- <owner user id>/<random feed id>/. Anyone with the link can read; only the owner can write.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('frame-feeds', 'frame-feeds', true, 15728640, array['image/jpeg', 'image/png', 'application/json'])
on conflict (id) do nothing;

create policy "Owners read their frame feeds" on storage.objects
  for select to authenticated
  using (bucket_id = 'frame-feeds' and (storage.foldername(name))[1] = (select auth.uid())::text);

create policy "Owners add to their frame feeds" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'frame-feeds' and (storage.foldername(name))[1] = (select auth.uid())::text);

create policy "Owners replace in their frame feeds" on storage.objects
  for update to authenticated
  using (bucket_id = 'frame-feeds' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'frame-feeds' and (storage.foldername(name))[1] = (select auth.uid())::text);

create policy "Owners remove from their frame feeds" on storage.objects
  for delete to authenticated
  using (bucket_id = 'frame-feeds' and (storage.foldername(name))[1] = (select auth.uid())::text);
