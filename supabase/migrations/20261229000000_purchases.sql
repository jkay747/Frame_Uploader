-- What each PixtureFrame account has bought, wherever it was bought. App Store purchases are recorded by the
-- record-purchase function after it has checked Apple's signature. Nothing here unlocks the App Store copy of
-- the app: that asks the App Store itself.

create table public.purchases (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  -- 'stripe' is for a copy sold outside the App Store later.
  store text not null default 'app_store' check (store in ('app_store', 'stripe')),
  -- Sandbox: test purchases from TestFlight and Xcode's sandbox accounts.
  environment text not null check (environment in ('Production', 'Sandbox')),
  product_id text not null check (char_length(product_id) between 1 and 200),
  -- Apple's original transaction ID: the same on every Mac and after a restore.
  transaction_id text not null check (char_length(transaction_id) between 1 and 200),
  purchased_at timestamptz not null,
  -- Refunded, or taken back by Apple.
  revoked_at timestamptz,
  -- When the store signed what's recorded here, so an older copy never overwrites a newer one.
  signed_at timestamptz not null,
  created_at timestamptz not null default now(),
  -- A purchase belongs to one account: the first that records it.
  unique (store, environment, transaction_id)
);

create index purchases_user on public.purchases (user_id);

alter table public.purchases enable row level security;

-- People can see their own purchases. Only the function, with the service role, writes them.
revoke all on public.purchases from anon, authenticated;
grant select on public.purchases to authenticated;
grant select, insert, update on public.purchases to service_role;

create policy "People see their own purchases" on public.purchases
  for select to authenticated
  using (user_id = (select auth.uid()));
