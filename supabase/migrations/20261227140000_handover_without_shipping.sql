-- ---------------------------------------------------------------------------
-- A handover without the shipping collected at the door.
--
-- The owner, 2026-12-27: the accountant does not care about shipping. It is
-- taken by the courier, or by our own driver - he keeps it - so the only
-- shipping that reaches us is the one paid in advance. The handover was
-- counting the shipping of an order delivered by our driver, or by a courier
-- and marked paid by hand, as money in.
--
-- Those rows are now the goods alone. Shipping paid in advance, and an order
-- paid in full before it left, are untouched: that money did come to us.
-- Only the view is changed; the money report is as it was.
-- ---------------------------------------------------------------------------

create or replace view public.v_handover_open
with (security_invoker = on) as
select
  m.source,
  m.ref_id,
  m.order_id,
  m.label,
  m.received_on,
  -- Not cast: the column keeps the type it had, which a view cannot change.
  m.amount_egp
    - case when m.source in ('own_driver', 'courier_by_hand')
           then greatest(coalesce(o.shipping_egp, 0) - coalesce(o.shipping_prepaid_egp, 0), 0)
           else 0 end as amount_egp,
  coalesce(o.ship_name, c.full_name) as customer_name
from public.v_report_money_in m
left join public.orders o on o.id = m.order_id
left join public.customers c on c.id = o.customer_id
where m.received_on >= (select starts_on from public.handover_settings)
  and not exists (
    select 1 from public.handover_items i
     where i.source = m.source and i.ref_id = m.ref_id);

comment on view public.v_handover_open is
  'Money that came in since handovers started and is on none of them: still with the owner. '
  'Without the shipping a driver or courier collected at the door and kept.';
