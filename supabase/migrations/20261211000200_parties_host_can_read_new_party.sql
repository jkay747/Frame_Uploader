-- The host must see a party it just created. The member check runs as a separate query that
-- can't see the row being inserted, so INSERT ... RETURNING (the app's startParty) failed RLS.
drop policy "Members see their parties" on public.parties;
create policy "Members see their parties" on public.parties
  for select to authenticated using (host_id = (select auth.uid()) or private.is_party_member(id));
