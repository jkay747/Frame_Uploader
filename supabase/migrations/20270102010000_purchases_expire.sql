-- Yearly PixtureFrame Cloud plans end, unlike the one-time purchases, where this stays empty. A renewal or a
-- change of plan keeps Apple's original transaction ID, so it updates the same row.
alter table public.purchases add column expires_at timestamptz;
