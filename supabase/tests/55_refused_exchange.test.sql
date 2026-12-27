-- ---------------------------------------------------------------------------
-- An exchange's replacement refused at the door (#1658 / W2612-00116).
--
-- What matters: once the old piece is in, the replacement coming back can be
-- recorded and checked in as its own parcel, its piece goes back on the
-- shelf, and the exchange can then become money owed back for the old piece.
-- ---------------------------------------------------------------------------

begin;
select plan(9);

insert into public.locations (id, name, type, is_default, is_active)
values ('7a7a7a7a-0000-0000-0000-000000000001', 'Refused Exchange Shop', 'store', false, true);

insert into public.products (id, title)
values ('7a7a7a7a-0000-0000-0000-000000000002', 'Refused Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values
  ('7a7a7a7a-0000-0000-0000-00000000000a', '7a7a7a7a-0000-0000-0000-000000000002', 'RJ-BLACK', 'M', 700.00),
  ('7a7a7a7a-0000-0000-0000-00000000000b', '7a7a7a7a-0000-0000-0000-000000000002', 'RJ-BEIGE', 'M', 700.00);

select public.record_stock_movements(
  '7a7a7a7a-0000-0000-0000-000000000001', 'production_in',
  '[{"variant_id":"7a7a7a7a-0000-0000-0000-00000000000a","quantity_delta":5},
    {"variant_id":"7a7a7a7a-0000-0000-0000-00000000000b","quantity_delta":5}]'::jsonb
);

create or replace function pg_temp.stock(p_sku text) returns integer language sql as $$
  select sl.quantity from public.stock_levels sl join public.variants v on v.id = sl.variant_id
   where v.sku = p_sku and sl.location_id = '7a7a7a7a-0000-0000-0000-000000000001';
$$;

-- The Black, delivered and paid for.
create temporary table t (k text primary key, v jsonb) on commit drop;
insert into t
select 'orig', to_jsonb((public.create_store_sale(
  p_location_id => '7a7a7a7a-0000-0000-0000-000000000001', p_payment_method => 'cod',
  p_items => '[{"variant_id":"7a7a7a7a-0000-0000-0000-00000000000a","quantity":1}]'::jsonb,
  p_idempotency_key => 'refused-orig', p_channel => 'dm', p_shipping_egp => 95)).id);
update public.orders set fulfillment_status = 'delivered', payment_status = 'paid'
 where id = (select (v #>> '{}')::uuid from t where k = 'orig');

-- Exchanged for the Beige, by courier.
insert into t
select 'ex', public.create_exchange(
  p_order_id          => (select (v #>> '{}')::uuid from t where k = 'orig'),
  p_return_lines      => jsonb_build_array(jsonb_build_object(
                           'order_line_item_id', (select id from public.order_line_items
                                                   where order_id = (select (v #>> '{}')::uuid from t where k = 'orig')),
                           'quantity', 1)),
  p_replacement_items => '[{"variant_id":"7a7a7a7a-0000-0000-0000-00000000000b","quantity":1}]'::jsonb,
  p_reason            => 'wrong_size',
  p_in_store          => false,
  p_shipping_egp      => 0,
  p_idempotency_key   => 'refused-swap');

select public.ship_order((select (v ->> 'replacement_order_id')::uuid from t where k = 'ex'), 'REFUSED-1');
update public.orders set fulfillment_status = 'in_transit'
 where id = (select (v ->> 'replacement_order_id')::uuid from t where k = 'ex');

-- The Black is checked in from the parcel.
select public.receive_return(
  (select (v ->> 'return_id')::uuid from t where k = 'ex'),
  (select jsonb_agg(jsonb_build_object('return_line_id', rl.id, 'quantity_resellable', 1, 'quantity_damaged', 0))
     from public.return_lines rl where rl.return_id = (select (v ->> 'return_id')::uuid from t where k = 'ex')));

select is(pg_temp.stock('RJ-BLACK'), 5, 'The old piece is back');

select is(public.lookup_return_by_tracking('REFUSED-1') ->> 'state', 'needs_failure_record',
  'Scanned again, the replacement''s parcel is one coming back');
select is(
  public.lookup_return_by_order_number(
    (select order_number from public.orders where id = (select (v ->> 'replacement_order_id')::uuid from t where k = 'ex'))
  ) ->> 'state',
  'needs_failure_record', '...and so is the replacement''s number');

-- Refused: recorded and checked in as the Returns screen does.
create temporary table back on commit drop as
select (public.record_delivery_failure_by_tracking('REFUSED-1', 'refused_after_inspection')).id as return_id;
select is(public.lookup_return_by_tracking('REFUSED-1') ->> 'state', 'ready_to_receive',
  'The refused replacement is then ready to check in');
select public.receive_return(
  (select return_id from back),
  (select jsonb_agg(jsonb_build_object('return_line_id', rl.id, 'quantity_resellable', 1, 'quantity_damaged', 0))
     from public.return_lines rl where rl.return_id = (select return_id from back)));

select is(pg_temp.stock('RJ-BEIGE'), 5, 'The replacement''s piece is back on the shelf');
select is(
  (select fulfillment_status::text from public.orders where id = (select (v ->> 'replacement_order_id')::uuid from t where k = 'ex')),
  'returned', 'and the replacement is returned');

-- The customer gets the Black's price back.
select public.refund_refused_exchange((select (v #>> '{}')::uuid from t where k = 'orig'));
select is(
  (select row(type, refund_egp, refunded_at is null)::text from public.returns
    where id = (select (v ->> 'return_id')::uuid from t where k = 'ex')),
  '(post_delivery,700.00,t)', 'The exchange becomes the old piece''s price owed back');
select is(public.lookup_return_by_order_number(
  (select order_number from public.orders where id = (select (v #>> '{}')::uuid from t where k = 'orig'))) ->> 'state',
  'already_received', 'Nothing more comes back on the original');

-- A replacement still with the customer is not refused.
select throws_ok(
  format('select public.refund_refused_exchange(%L)',
         (select (v ->> 'replacement_order_id')::uuid from t where k = 'ex')),
  '23514', null, 'An order with no exchange of its own cannot be refunded this way');

select * from finish();
rollback;
