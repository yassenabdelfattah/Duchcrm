-- ---------------------------------------------------------------------------
-- A shipped order can be taken back to "to ship".
--
-- What matters: an order booked with Accurate, picked up, or out with our
-- driver goes back to where it was before it was shipped, its parcel
-- cancelled, in the packing queue again; the history says so, with who and
-- why; a delivered order is not unshipped; nor one already on a courier
-- statement, nor one with a return; and only whoever ships can do it.
-- ---------------------------------------------------------------------------

begin;
select plan(10);

insert into public.locations (id, name, type, is_active)
values ('aaaaaaa1-0000-0000-0000-000000000001', 'Unship Shop', 'store', true);

insert into auth.users (id, email, aud, role) values
  ('aaaaaaa1-0000-0000-0000-00000000000a', 'unship-packing@test.local', 'authenticated', 'authenticated'),
  ('aaaaaaa1-0000-0000-0000-00000000000b', 'unship-sales@test.local',   'authenticated', 'authenticated');
update public.staff set role = 'packing', is_active = true where id = 'aaaaaaa1-0000-0000-0000-00000000000a';
update public.staff set role = 'sales',   is_active = true where id = 'aaaaaaa1-0000-0000-0000-00000000000b';

-- Six orders, each packed or ready first, so their history says where they were.
--   1 booked with Accurate (was packed)        4 delivered
--   2 picked up by Accurate (was ready_to_pack) 5 picked up, already on a statement
--   3 out with our driver (was packed)          6 picked up, with a return opened
insert into public.orders (
  id, order_number, channel, fulfillment_status, payment_status,
  location_id, payment_method, subtotal_egp, shipping_egp, total_egp
)
select ('aaaaaaa1-0000-0000-0000-0000000000a' || n)::uuid, 'UNSHIP-' || n, 'online',
       (case when n = 2 then 'ready_to_pack' else 'packed' end)::public.fulfillment_status, 'pending',
       'aaaaaaa1-0000-0000-0000-000000000001', 'cod', 1000, 70, 1000
  from generate_series(1, 6) n;

update public.orders set fulfillment_status = 'awaiting_pickup' where order_number like 'UNSHIP-%' and order_number <> 'UNSHIP-3';
update public.orders set fulfillment_status = 'in_transit'      where order_number in ('UNSHIP-2', 'UNSHIP-4', 'UNSHIP-5', 'UNSHIP-6');
update public.orders set fulfillment_status = 'delivered'       where order_number = 'UNSHIP-4';
update public.orders set fulfillment_status = 'out_for_delivery' where order_number = 'UNSHIP-3';

insert into public.shipments (order_id, courier, tracking_number, direction, status, cod_amount_egp, handed_over_at)
select ('aaaaaaa1-0000-0000-0000-0000000000a' || n)::uuid,
       case when n = 3 then 'own' else 'accurate' end,
       case when n = 3 then null else 'ACC-UNSHIP-' || n end,
       'outbound',
       (array['awaiting_pickup', 'in_transit', 'out_for_delivery', 'delivered', 'in_transit', 'in_transit'])[n]::public.shipment_status,
       1070,
       case when n = 1 then null else now() - interval '1 day' end
  from generate_series(1, 6) n;

insert into public.courier_settlements (id, reference) values ('aaaaaaa1-0000-0000-0000-0000000000f1', 'ACC-UNSHIP-STMT');
insert into public.settlement_lines (settlement_id, order_id, tracking_number, outcome)
values ('aaaaaaa1-0000-0000-0000-0000000000f1', 'aaaaaaa1-0000-0000-0000-0000000000a5', 'ACC-UNSHIP-5', 'delivered');

insert into public.returns (order_id, type, reason, status)
values ('aaaaaaa1-0000-0000-0000-0000000000a6', 'failed_delivery', 'refused_unopened', 'expected');

-- Sales staff do not ship, so they do not unship.
set local role authenticated;
set local request.jwt.claims = '{"sub":"aaaaaaa1-0000-0000-0000-00000000000b"}';

select throws_ok(
  $$ select public.unfulfill_order('aaaaaaa1-0000-0000-0000-0000000000a1') $$,
  '42501', null,
  'A sales user cannot unship an order'
);

select set_config('request.jwt.claims', '', true);
set local role authenticated;
set local request.jwt.claims = '{"sub":"aaaaaaa1-0000-0000-0000-00000000000a"}';

select is(
  (public.unfulfill_order('aaaaaaa1-0000-0000-0000-0000000000a1', 'booked by mistake')).fulfillment_status::text,
  'packed',
  'Booked with Accurate: back to packed, where it was'
);

select is(
  (public.unfulfill_order('aaaaaaa1-0000-0000-0000-0000000000a2')).fulfillment_status::text,
  'ready_to_pack',
  'Picked up by Accurate: back to ready to pack, where it was'
);

select is(
  (public.unfulfill_order('aaaaaaa1-0000-0000-0000-0000000000a3')).fulfillment_status::text,
  'packed',
  'Out with our driver: back to packed'
);

select is(
  (select array_agg(status::text || ':' || coalesce(tracking_number, '-') order by order_id) from public.shipments
    where order_id in ('aaaaaaa1-0000-0000-0000-0000000000a1', 'aaaaaaa1-0000-0000-0000-0000000000a2', 'aaaaaaa1-0000-0000-0000-0000000000a3')),
  array['cancelled:-', 'cancelled:-', 'cancelled:-'],
  'Their parcels are cancelled, kept for the record, their numbers freed'
);

select is(
  (public.ship_order('aaaaaaa1-0000-0000-0000-0000000000a1', 'ACC-UNSHIP-1')).tracking_number,
  'ACC-UNSHIP-1',
  'Unshipped, it can be booked again - with the same number'
);

select is(
  (select row(note, details ->> 'tracking_number', details ->> 'was', staff_id::text)::text from public.order_events
    where order_id = 'aaaaaaa1-0000-0000-0000-0000000000a1' and event_type = 'unfulfilled'),
  '("booked by mistake",ACC-UNSHIP-1,awaiting_pickup,aaaaaaa1-0000-0000-0000-00000000000a)',
  'The history says why, which parcel, where it was, and who'
);

select throws_ok(
  $$ select public.unfulfill_order('aaaaaaa1-0000-0000-0000-0000000000a4') $$,
  '23514', null,
  'A delivered order is not unshipped'
);

select throws_ok(
  $$ select public.unfulfill_order('aaaaaaa1-0000-0000-0000-0000000000a5') $$,
  '23514', null,
  'An order already on a courier statement is not unshipped'
);

select throws_ok(
  $$ select public.unfulfill_order('aaaaaaa1-0000-0000-0000-0000000000a6') $$,
  '23514', null,
  'An order with a return opened is not unshipped'
);

select * from finish();
rollback;
