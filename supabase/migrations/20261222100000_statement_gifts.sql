-- ---------------------------------------------------------------------------
-- Offer gifts on a statement: at their price, and said once.
--
-- The owner, 2026-12-22: a Winter Offer gift was counted twice in the
-- message for the accountant - in the customer discounts, and again in the
-- gifts at the end. The gift's money comes from the offer's budget, so it is
-- its own deduction. The statement's products now say which rows are an
-- offer's gifts (`gift_offer`, the offer's name) and list those pieces at
-- their price, whatever discount took them to nothing on the order; the
-- message takes them off as one line per offer and leaves them out of the
-- customer discounts.
--
-- Nothing is stored or changed.
-- ---------------------------------------------------------------------------

-- As in 20261222090000, with the gift pieces at their price and their offer.
create or replace view public.v_settlement_products
with (security_invoker = on) as
select
  sl.settlement_id,
  li.title,
  li.unit_price_egp,
  sum(li.quantity - r.refused)::integer as quantity,
  sum(case when g.offer_name is not null
           then round(li.unit_price_egp * (li.quantity - r.refused), 2)
           else round(li.total_egp * (li.quantity - r.refused) / li.quantity, 2) end) as total_egp,
  b.batch,
  g.offer_name as gift_offer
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
left join lateral (
  select f.name as offer_name
    from public.order_offer_gifts og
    join public.offers f on f.id = og.offer_id
   where og.order_line_item_id = li.id
   limit 1
) g on true
-- Only the deliveries. A refused parcel brought no money in; it appears among
-- the deductions instead. Nor did one paid online.
where sl.outcome = 'delivered'
  and sl.collected_egp > 0
  and li.quantity > r.refused
group by sl.settlement_id, li.title, li.unit_price_egp, b.batch, g.offer_name;

comment on column public.v_settlement_products.gift_offer is
  'The offer the pieces were a gift of, listed at their price; null for pieces customers paid for.';
