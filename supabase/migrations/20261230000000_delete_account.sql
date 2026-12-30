-- Deleting an account (the delete-account function). Deleting the row in auth.users takes the account's hubs,
-- parties, guest entries and purchase records with it. Files don't go with it, so the function removes them first.

-- Every file that goes with an account: what it sent to its hubs' frames, its web feeds, the photos it added to
-- anyone's party, and everything in the parties it hosts. The function passes the hosted parties, because
-- once the account is gone there's no other way to tell which they were.
create function public.account_files(account uuid, hosted uuid[], batch integer default 500)
returns table (bucket text, path text)
language sql
stable
security definer
set search_path = ''
as $$
  select o.bucket_id, o.name
  from storage.objects o
  where (o.bucket_id in ('hub-photos', 'frame-feeds') and split_part(o.name, '/', 1) = account::text)
     or (o.bucket_id = 'party-photos' and (
          o.owner_id = account::text
          or split_part(o.name, '/', 1) = any (hosted::text[])
          or o.name in (select p.storage_path from public.party_photos p where p.uploader_id = account)
        ))
  order by o.bucket_id, o.name
  limit batch;
$$;

revoke execute on function public.account_files(uuid, uuid[], integer) from public, anon, authenticated;
grant execute on function public.account_files(uuid, uuid[], integer) to service_role;

-- A Mac that was signed in keeps a working token for up to an hour after its account is deleted. The tables turn
-- it away because the account is gone; this makes the files do the same, so nothing new is left behind.
create function private.account_exists()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from auth.users where id = (select auth.uid()));
$$;

revoke execute on function private.account_exists() from public, anon;
grant execute on function private.account_exists() to authenticated;

create policy "Deleted accounts can't add files" on storage.objects
  as restrictive for insert to authenticated
  with check ((select private.account_exists()));
create policy "Deleted accounts can't replace files" on storage.objects
  as restrictive for update to authenticated
  using ((select private.account_exists())) with check ((select private.account_exists()));
