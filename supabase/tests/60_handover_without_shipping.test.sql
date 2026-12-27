-- ---------------------------------------------------------------------------
-- A handover without the shipping collected at the door.
--
-- What matters: an order our driver delivered is handed over for its goods,
-- not the shipping he kept; an order paid in full before it left keeps its
-- shipping, which did reach us.
-- ---------------------------------------------------------------------------

begin;
select plan(2);

update public.handover_settings set starts_on = current_date - 30;

insert into public.locations (id, name, type, is_active)
values ('7f7f7f7f-0000-0000-0000-000000000001', 'Door Shipping Shop', 'store', true);

-- 1000 of goods and 80 shipping each, both paid.
--   d1 delivered by our own driver, cash at the door
--   d2 paid by Instapay before it left
insert into public.orders (
  id, order_number, channel, fulfillment_status, payment_status,
  location_id, payment_method, subtotal_egp, shipping_egp, total_egp
)
values
  ('7f7f7f7f-0000-0000-0000-0000000000d1', 'DOOR-1', 'dm', 'delivered', 'paid',
   '7f7f7f7f-0000-0000-0000-000000000001', 'cod', 1000, 80, 1000),
  ('7f7f7f7f-0000-0000-0000-0000000000d2', 'DOOR-2', 'dm', 'delivered', 'paid',
   '7f7f7f7f-0000-0000-0000-000000000001', 'instapay', 1000, 80, 1000);

insert into public.shipments (order_id, courier, tracking_number, direction, status, cod_amount_egp)
values
  ('7f7f7f7f-0000-0000-0000-0000000000d1', 'own', null, 'outbound', 'delivered', 1080),
  ('7f7f7f7f-0000-0000-0000-0000000000d2', 'accurate', 'DOOR-TRACK-2', 'outbound', 'delivered', 0);

select is(
  (select row(source, amount_egp)::text from public.v_handover_open
    where order_id = '7f7f7f7f-0000-0000-0000-0000000000d1'),
  '(own_driver,1000.00)', 'Our driver''s delivery is handed over for its goods, not the shipping he kept');

select is(
  (select row(source, amount_egp)::text from public.v_handover_open
    where order_id = '7f7f7f7f-0000-0000-0000-0000000000d2'),
  '(paid_before_shipping,1080.00)', 'An order paid in full before it left keeps its shipping');

select * from finish();
rollback;
