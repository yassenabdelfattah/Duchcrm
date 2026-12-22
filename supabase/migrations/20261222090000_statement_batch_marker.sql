-- ---------------------------------------------------------------------------
-- Which factory batch a piece on a statement came from.
--
-- The owner, 2026-12-22: the second batch of the black puffer is to be told
-- apart on the statements, so the paper ledger can keep the two batches
-- separate. The statement's product list gets a `batch` column, and a product
-- that came in more than one batch shows a row per batch.
--
-- A batch is the stock of a product received from the factory together:
-- receipts less than two weeks after the one before belong to the same batch,
-- and a handful of pieces (fewer than five) received on their own join the
-- batch before them. A piece belongs to the newest batch that had arrived by
-- the day it left the shelf.
--
-- Nothing is stored or changed: the batch is read from the stock ledger.
-- ---------------------------------------------------------------------------

-- The batch of a product that was newest on a day: 1 for the first, 0 when
-- nothing had been received yet.
create or replace function public.piece_batch(p_variant_id uuid, p_on date)
returns integer
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  with days as (
    select (m.created_at at time zone 'Africa/Cairo')::date as day,
           sum(m.quantity_delta) as pieces
      from public.stock_movements m
      join public.variants v on v.id = m.variant_id
     where v.product_id = (select product_id from public.variants where id = p_variant_id)
       and m.reason = 'production_in'
       and m.quantity_delta > 0
     group by 1
  ),
  starts as (
    select day, pieces,
           case when lag(day) over (order by day) is null
                  or day - lag(day) over (order by day) > 14 then 1 else 0 end as is_start
      from days
  ),
  grouped as (
    select day, pieces, sum(is_start) over (order by day) as grp
      from starts
  ),
  batches as (
    select grp, min(day) as first_day, sum(pieces) as pieces
      from grouped
     group by grp
  )
  select count(*)::integer
    from batches
   where (grp = 1 or pieces >= 5)
     and first_day <= p_on;
$$;

comment on function public.piece_batch(uuid, date) is
  'The factory batch of the variant''s product that was newest on the day: 1 for the first, 0 before any.';

-- The day an order line's pieces left the shelf: the stock ledger's day for
-- the order and size, the order's day when the ledger does not say.
create or replace function public.line_left_on(p_line_id uuid)
returns date
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select max((m.created_at at time zone 'Africa/Cairo')::date)
       from public.stock_movements m
      where m.variant_id = li.variant_id
        and m.quantity_delta < 0
        and ((m.reference_type = 'order' and m.reference_id = o.id::text)
          or (m.reference_type in ('shopify_order', 'shopify_order_edit')
              and o.shopify_order_id is not null
              and m.reference_id = o.shopify_order_id::text))),
    (o.created_at at time zone 'Africa/Cairo')::date)
    from public.order_line_items li
    join public.orders o on o.id = li.order_id
   where li.id = p_line_id;
$$;

comment on function public.line_left_on(uuid) is
  'The day an order line''s pieces left the shelf, from the stock ledger; the order''s day otherwise.';

revoke execute on function public.piece_batch(uuid, date) from public, anon;
grant execute on function public.piece_batch(uuid, date) to authenticated, service_role;
revoke execute on function public.line_left_on(uuid) from public, anon;
grant execute on function public.line_left_on(uuid) to authenticated, service_role;

-- As in 20261102090000, with the batch the pieces came from.
create or replace view public.v_settlement_products
with (security_invoker = on) as
select
  sl.settlement_id,
  li.title,
  li.unit_price_egp,
  sum(li.quantity - r.refused)::integer as quantity,
  sum(round(li.total_egp * (li.quantity - r.refused) / li.quantity, 2)) as total_egp,
  b.batch
from public.settlement_lines sl
join public.orders o on o.id = sl.order_id
join public.order_line_items li on li.order_id = sl.order_id
cross join lateral (
  select case when o.fulfillment_status = 'delivered' then public.order_line_refused(li.id) else 0 end
           as refused
) r
cross join lateral (
  select case when li.variant_id is null then 1
              else greatest(public.piece_batch(li.variant_id, public.line_left_on(li.id)), 1) end
           as batch
) b
-- Only the deliveries. A refused parcel brought no money in; it appears among
-- the deductions instead. Nor did one paid online.
where sl.outcome = 'delivered'
  and sl.collected_egp > 0
  and li.quantity > r.refused
group by sl.settlement_id, li.title, li.unit_price_egp, b.batch;

comment on column public.v_settlement_products.batch is
  'The factory batch the pieces came from: 1 for the first. Shown on the statement from the second on.';
