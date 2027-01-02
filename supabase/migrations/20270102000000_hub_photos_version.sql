-- A hub asks every 30 seconds whether a frame's sent pictures changed. Reading the whole list each time
-- costs far more than the pictures themselves, so each frame carries a mark that changes with its list,
-- and the hub only reads the list when the mark is a new one.
--
-- A random mark rather than a counter: a frame that is removed and added again must never come back with
-- a mark the hub has already seen.
alter table public.hub_frames add column photos_version uuid not null default gen_random_uuid();

-- Security definer, because deleting an account or a hub also ends up here, as a role that can't change
-- hub_frames itself. It only marks frames whose pictures the caller was already allowed to change.
-- Once per statement, however many pictures it adds or removes. In the same transaction as the change, so
-- a hub never sees a new mark with an old list.
create function private.mark_hub_photos_changed() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.hub_frames f
     set photos_version = gen_random_uuid()
    from (select distinct hub_id, frame_id from changed) c
   where f.hub_id = c.hub_id and f.id = c.frame_id;
  return null;
end;
$$;

revoke all on function private.mark_hub_photos_changed() from public, anon, authenticated;

create trigger hub_photos_added after insert on public.hub_photos
  referencing new table as changed
  for each statement execute function private.mark_hub_photos_changed();
create trigger hub_photos_removed after delete on public.hub_photos
  referencing old table as changed
  for each statement execute function private.mark_hub_photos_changed();
-- Nothing edits these rows today. Here so that the day something does, hubs notice.
create trigger hub_photos_edited after update on public.hub_photos
  referencing new table as changed
  for each statement execute function private.mark_hub_photos_changed();
