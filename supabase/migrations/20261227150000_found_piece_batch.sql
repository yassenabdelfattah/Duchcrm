-- ---------------------------------------------------------------------------
-- A found piece keeps the batch its stock count named.
--
-- The owner, 2026-12-27: the handover should show one Black puffer of the
-- first batch sold. A Black M of the first batch was found in the shop on
-- 2026-12-22, counted in with the note "Found in shop, batch 1", and sold
-- the next day on #1750 - after the second batch had arrived, so the
-- statements and the handover marked it as the second batch's.
--
-- piece_batch goes by the day a piece left: on or after a batch's first day,
-- it is that batch's. Now, when a stock count found pieces of the size and
-- its note names their batch ("batch 1", "دفعة 1"), the next pieces of that
-- size to leave on orders - as many as were found - are of the batch it named. The
-- Batch money screen already reads such a note the same way.
--
-- Nothing is stored or changed.
-- ---------------------------------------------------------------------------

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
  select coalesce(
    (select batch from named),
    (select count(*)::integer
       from batches
      where (grp = 1 or pieces >= 5)
        and first_day <= p_on));
$$;
