-- ---------------------------------------------------------------------------
-- A batch starts when the owner says so.
--
-- The owner, 2026-12-29: what came from the factory on 27 and 29 December is
-- the second batch, and so is anything that comes from the factory until he
-- says otherwise. A batch used to be worked out from the gaps between
-- receipts - two weeks without one started the next - so the 59 jackets of
-- 29 December, fifteen days after the second batch began, were becoming a
-- third on the Batch money screen, and any receipt after a quiet fortnight
-- would have become one on the statements.
--
-- The days batches start are now written down (factory_batches): the second
-- on 2026-12-14, and the next when he says. Everything received before a
-- batch's day is of the batch before it. A product's piece is of the latest
-- batch that product had received from by the day the piece left, as before;
-- a found piece keeps the batch its stock count named, as before.
--
-- No stock, order or statement is changed by this migration.
-- ---------------------------------------------------------------------------

create table public.factory_batches (
  number    integer primary key check (number >= 2),
  starts_on date not null unique
);

comment on table public.factory_batches is
  'The day each factory batch after the first starts, as the owner says. What is received before a '
  'batch''s day is of the batch before it.';

insert into public.factory_batches (number, starts_on) values (2, '2026-12-14');

alter table public.factory_batches enable row level security;

create policy factory_batches_select on public.factory_batches
  for select to authenticated using ((select public.is_staff()));

grant select on public.factory_batches to authenticated;
grant all on public.factory_batches to service_role;

-- The batch a day's receipt is of.
create or replace function public.factory_batch_on(p_day date)
returns integer
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select 1 + count(*)::integer from public.factory_batches where starts_on <= p_day;
$$;

revoke execute on function public.factory_batch_on(date) from public, anon;
grant execute on function public.factory_batch_on(date) to authenticated, service_role;

-- As in 20261227150000, with the batches as they are written down.
create or replace function public.piece_batch(p_variant_id uuid, p_on date)
returns integer
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  with found as (
    select m.created_at as at,
           m.quantity_delta as pieces,
           (regexp_match(m.note, '(?:batch|دفعة|دفعه)\s*#?\s*([0-9]+)', 'i'))[1]::integer as batch
      from public.stock_movements m
     where m.variant_id = p_variant_id
       and m.reference_type = 'stock_count'
       and m.quantity_delta > 0
       and m.note ~* '(batch|دفعة|دفعه)\s*#?\s*[0-9]+'
       and (m.created_at at time zone 'Africa/Cairo')::date <= p_on
  ),
  named as (
    -- The find still being sold from on that day: no more pieces of the size
    -- have left on orders since it than it found. An order cancelled since
    -- took none.
    select f.batch
      from found f
     where (select coalesce(sum(li.quantity), 0)
              from public.order_line_items li
              join public.orders o on o.id = li.order_id
              cross join lateral (
                select coalesce(
                  (select max(m.created_at)
                     from public.stock_movements m
                    where m.variant_id = li.variant_id
                      and m.quantity_delta < 0
                      and ((m.reference_type = 'order' and m.reference_id = o.id::text)
                        or (m.reference_type in ('shopify_order', 'shopify_order_edit')
                            and o.shopify_order_id is not null
                            and m.reference_id = o.shopify_order_id::text))),
                  o.created_at) as at
              ) l
             where li.variant_id = p_variant_id
               and o.cancelled_at is null
               and o.fulfillment_status <> 'cancelled'
               and l.at > f.at
               and (l.at at time zone 'Africa/Cairo')::date <= p_on) <= f.pieces
     order by f.at desc
     limit 1
  ),
  days as (
    select distinct (m.created_at at time zone 'Africa/Cairo')::date as day
      from public.stock_movements m
      join public.variants v on v.id = m.variant_id
     where v.product_id = (select product_id from public.variants where id = p_variant_id)
       and m.reason = 'production_in'
       and m.quantity_delta > 0
  )
  select coalesce(
    (select batch from named),
    -- The latest batch the product had received from by then; none, before any.
    (select coalesce(max(public.factory_batch_on(day)), 0)
       from days
      where day <= p_on));
$$;
