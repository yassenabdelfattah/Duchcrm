-- ---------------------------------------------------------------------------
-- A second courier: Flextock.
--
-- What matters: a booking says which courier took it, and Accurate still is
-- the one when nothing is said; it can be moved to the other while the parcel
-- is still here; a statement takes only its own courier's parcels; and the
-- parcels waiting for a statement say whose they are.
-- ---------------------------------------------------------------------------

begin;
select plan(9);

insert into public.locations (id, name, type, is_active)
values ('f1f1f1f1-0000-0000-0000-000000000001', 'Courier Test Shop', 'store', true);

-- 1000 of goods and 70 shipping each, paid at the door, waiting to be packed.
insert into public.orders (
  id, order_number, channel, fulfillment_status, payment_status,
  location_id, payment_method, subtotal_egp, shipping_egp, total_egp
)
select ('f1f1f1f1-0000-0000-0000-0000000000c' || n)::uuid, 'COURIER-' || n, 'online',
       'ready_to_pack', 'pending', 'f1f1f1f1-0000-0000-0000-000000000001', 'cod', 1000, 70, 1000
  from generate_series(1, 3) n;

-- --- Booking ------------------------------------------------------------------

select is(
  (select courier from public.ship_order('f1f1f1f1-0000-0000-0000-0000000000c1', 'FX-1', 'flextock')),
  'flextock', 'A booking says which courier took it');

select is(
  (select courier from public.ship_order('f1f1f1f1-0000-0000-0000-0000000000c2', 'AC-2')),
  'accurate', 'With nothing said, it is the courier we always had');

select throws_ok(
  $$ select public.ship_order('f1f1f1f1-0000-0000-0000-0000000000c3', 'XX-3', 'nobody') $$,
  '22023', null, 'A courier we do not use is refused');

-- The same number from both couriers is two parcels.
select is(
  (select courier from public.ship_order('f1f1f1f1-0000-0000-0000-0000000000c3', 'FX-1', 'accurate')),
  'accurate', 'Two couriers can hand out the same number');

-- Still here: booked again, with the other courier and its number.
select is(
  (select row(courier, tracking_number)::text
     from public.ship_order('f1f1f1f1-0000-0000-0000-0000000000c3', 'FX-3', 'flextock')),
  '(flextock,FX-3)', 'A parcel still here can be moved to the other courier');

-- --- Statements -----------------------------------------------------------------

update public.orders set fulfillment_status = 'delivered'
 where id in ('f1f1f1f1-0000-0000-0000-0000000000c1', 'f1f1f1f1-0000-0000-0000-0000000000c2');
update public.shipments set status = 'delivered', delivered_at = now(), handed_over_at = now()
 where tracking_number in ('FX-1', 'AC-2');

select is(
  (select string_agg(courier, ',' order by courier) from public.v_awaiting_settlement
    where order_id in ('f1f1f1f1-0000-0000-0000-0000000000c1', 'f1f1f1f1-0000-0000-0000-0000000000c2')),
  'accurate,flextock', 'Parcels waiting for a statement say whose they are');

insert into public.courier_settlements (id, courier, reference)
values ('f1f1f1f1-0000-0000-0000-0000000000f1', 'flextock', 'FLEXTOCK-STATEMENT');

select is(
  (select row(collected_egp, fee_egp)::text
     from public.add_settlement_line('f1f1f1f1-0000-0000-0000-0000000000f1', 'FX-1', 'delivered')),
  '(1070.00,70.00)', 'A Flextock statement takes a Flextock parcel, with the same sums as any');

select throws_ok(
  $$ select public.add_settlement_line('f1f1f1f1-0000-0000-0000-0000000000f1', 'AC-2', 'delivered') $$,
  '23514', null, 'and refuses another courier''s parcel');

select is(
  public.lookup_shipment_for_settlement('FX-1', 'flextock') ->> 'order_number',
  'COURIER-1', 'Looked up for a statement, a number is its own courier''s parcel first');

select * from finish();
rollback;
