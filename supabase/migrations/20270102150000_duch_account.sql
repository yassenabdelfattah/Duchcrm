-- ---------------------------------------------------------------------------
-- The Duch account: what should be in it, and why.
--
-- The owner keeps one bank account for Duch's money and tracked it in a sheet
-- (2027-01-02). Most of that sheet the CRM already knows: the sales money he
-- holds until a handover is v_handover_open. What it did not know is typed
-- here:
--   gift_money  what the accountant gives him to pay for offers' gifts; each
--               handover's gift share comes out of it
--   expense     what he paid for Duch out of the account, until the
--               accountant pays it back (settled_on)
-- and account_counts holds what he found in the account when he looked, so
-- the page can say how far that is from what should be there.
-- ---------------------------------------------------------------------------

create table public.account_entries (
  id          uuid primary key default gen_random_uuid(),
  kind        text not null check (kind in ('gift_money', 'expense')),
  happened_on date not null,
  description text not null check (length(btrim(description)) between 1 and 200),
  amount_egp  numeric(12, 2) not null check (amount_egp > 0),
  -- An expense the accountant has paid back; never set on gift money.
  settled_on  date,
  created_by  uuid references public.staff (id) on delete set null default auth.uid(),
  created_at  timestamptz not null default now(),
  check (settled_on is null or kind = 'expense')
);

create index account_entries_kind_idx on public.account_entries (kind, happened_on);

create table public.account_counts (
  id         uuid primary key default gen_random_uuid(),
  counted_on date not null,
  amount_egp numeric(12, 2) not null check (amount_egp >= 0),
  note       text,
  created_by uuid references public.staff (id) on delete set null default auth.uid(),
  created_at timestamptz not null default now()
);

alter table public.account_entries enable row level security;
alter table public.account_counts  enable row level security;

-- The owner's own money: the same people who see profit.
create policy account_entries_all on public.account_entries
  for all to authenticated
  using ((select public.has_permission('profit.view')))
  with check ((select public.has_permission('profit.view')));

create policy account_counts_all on public.account_counts
  for all to authenticated
  using ((select public.has_permission('profit.view')))
  with check ((select public.has_permission('profit.view')));

grant select, insert, update, delete on public.account_entries, public.account_counts to authenticated;
grant all on public.account_entries, public.account_counts to service_role;
