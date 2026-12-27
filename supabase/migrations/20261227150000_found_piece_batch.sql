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
-- size to leave - as many as were found - are of the batch it named. The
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
    -- have left for orders since it than it found.
    select f.batch
      from found f
     where (select coalesce(-sum(x.quantity_delta), 0)
              from public.stock_movements x
             where x.variant_id = p_variant_id
               and x.created_at > f.at
               and (x.created_at at time zone 'Africa/Cairo')::date <= p_on
               and x.quantity_delta < 0
               and x.reference_type in ('order', 'shopify_order', 'shopify_order_edit')) <= f.pieces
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
