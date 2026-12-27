-- ---------------------------------------------------------------------------
-- Shipping paid in advance.
--
-- What matters: the courier is booked to collect the order less the advance;
-- the statement line expects that and no shipping at the door; the advance is
-- money in of its own; it cannot be more than the shipping, and cannot change
-- once the parcel has left.
-- ---------------------------------------------------------------------------

begin;
select plan(12);

insert into public.locations (id, name, type, is_active)
values ('5a5a5a5a-0000-0000-0000-000000000001', 'Advance Test Shop', 'store', true);

-- 1000 of goods, 70 shipping, paid at the door.
--   b1 waiting to be packed; b2 booked and still here; b3 already on the road
insert into public.orders (
  id, order_number, channel, fulfillment_status, payment_status,
  location_id, payment_method, subtotal_egp, shipping_egp, total_egp
)
select ('5a5a5a5a-0000-0000-0000-0000000000b' || n)::uuid, 'ADVANCE-' || n, 'online',
       (array['ready_to_pack', 'awaiting_pickup', 'in_transit'])[n]::public.fulfillment_status,
       'pending', '5a5a5a5a-0000-0000-0000-000000000001', 'cod', 1000, 70, 1000
  from generate_series(1, 3) n;

insert into public.shipments (order_id, courier, tracking_number, direction, status, cod_amount_egp)
values
  ('5a5a5a5a-0000-0000-0000-0000000000b2', 'accurate', 'ADV-2', 'outbound', 'awaiting_pickup', 1070),
  ('5a5a5a5a-0000-0000-0000-0000000000b3', 'accurate', 'ADV-3', 'outbound', 'in_transit', 1070);

-- --- Recording it -------------------------------------------------------------

select throws_ok(
  $$ select public.set_order_shipping_prepaid('5a5a5a5a-0000-0000-0000-0000000000b1', 100) $$,
  '22023', null, 'The advance cannot be more than the shipping');

select throws_ok(
  $$ select public.set_order_shipping_prepaid('5a5a5a5a-0000-0000-0000-0000000000b3', 70) $$,
  '23514', null, 'nor change once the parcel has left with its amount on the label');

select is(
  (select shipping_prepaid_egp from public.set_order_shipping_prepaid('5a5a5a5a-0000-0000-0000-0000000000b1', 70)),
  70.00, 'An order still here takes it');

select is(
  (select row(shipping_egp, payment_status)::text from public.orders
    where id = '5a5a5a5a-0000-0000-0000-0000000000b1'),
  '(70.00,pending)', 'Its shipping is still what the customer was charged, and the goods are still owed');

select ok(
  exists (select 1 from public.order_events
           where order_id = '5a5a5a5a-0000-0000-0000-0000000000b1' and event_type = 'shipping_prepaid'),
  'and it is in the order''s history');

-- --- What the courier collects ---------------------------------------------------

select public.ship_order('5a5a5a5a-0000-0000-0000-0000000000b1', 'ADV-1');

select is(
  (select cod_amount_egp from public.shipments where tracking_number = 'ADV-1'),
  1000.00, 'The courier is booked to collect the goods alone');

select public.set_order_shipping_prepaid('5a5a5a5a-0000-0000-0000-0000000000b2', 30);

select is(
  (select cod_amount_egp from public.shipments where tracking_number = 'ADV-2'),
  1040.00, 'A parcel booked and still here is told the new amount');

select is(
  (select shipping_prepaid_egp from public.v_packing_queue
    where order_id = '5a5a5a5a-0000-0000-0000-0000000000b2'),
  30.00, 'and the packing queue says what was paid in advance');

-- --- On a statement -----------------------------------------------------------

update public.orders set fulfillment_status = 'delivered' where id = '5a5a5a5a-0000-0000-0000-0000000000b1';
update public.shipments set status = 'delivered', delivered_at = now() where tracking_number = 'ADV-1';

insert into public.courier_settlements (id, reference, statement_date)
values ('5a5a5a5a-0000-0000-0000-0000000000f1', 'ADVANCE-STMT', current_date);

select is(
  (select row(collected_egp, customer_shipping_egp, fee_egp)::text
     from public.add_settlement_line('5a5a5a5a-0000-0000-0000-0000000000f1', 'ADV-1', 'delivered')),
  '(1000.00,0.00,70.00)',
  'The line expects the goods, no shipping at the door, and the courier''s fee');

select is(
  (select collection_difference_egp from public.v_settlement_breakdown
    where settlement_id = '5a5a5a5a-0000-0000-0000-0000000000f1'),
  0.00, 'so nothing reads as collected short');

-- --- Money in -----------------------------------------------------------------

select is(
  (select row(source, amount_egp)::text from public.v_report_money_in
    where order_id = '5a5a5a5a-0000-0000-0000-0000000000b1' and source = 'shipping_advance'),
  '(shipping_advance,70.00)', 'The advance is money in of its own');

select is(
  (select amount_egp from public.v_money_with_couriers
    where order_id = '5a5a5a5a-0000-0000-0000-0000000000b1'),
  1000.00, 'and the courier holds only what was collected at the door');

select * from finish();
rollback;
