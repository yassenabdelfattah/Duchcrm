-- ---------------------------------------------------------------------------
-- Website visits, a day at a time.
--
-- The owner asked (2027-01-02) for two figures only the CRM can work out:
-- net ROAS and the website's conversion rate. The orders and the ad spend
-- are here already; what was missing is how many people came to the site.
-- Shopify counts those as sessions, so one row per Cairo day holds that
-- day's sessions - read from Shopify by the shopify-visits function, or
-- typed in for the days Shopify cannot give.
-- ---------------------------------------------------------------------------

create table public.site_visits (
  day        date primary key,
  sessions   integer not null check (sessions >= 0),
  source     text not null default 'manual' check (source in ('shopify', 'manual')),
  updated_at timestamptz not null default now()
);

alter table public.site_visits enable row level security;

-- Beside the ad spend it is divided by: the same people read and write both.
create policy site_visits_all on public.site_visits
  for all to authenticated
  using ((select public.has_permission('profit.view')))
  with check ((select public.has_permission('profit.view')));

grant select, insert, update, delete on public.site_visits to authenticated;
grant all on public.site_visits to service_role;
