-- ---------------------------------------------------------------------------
-- Free shipping on an order taken by hand.
--
-- What matters: an order by message with no shipping can be marked as
-- shipping free and the running free-shipping offer then counts it, what the
-- customer pays does not change, it can be taken off again, and an order the
-- customer pays shipping on cannot be called free.
-- ---------------------------------------------------------------------------

begin;
select plan(7);

insert into public.locations (id, name, type, is_default, is_active)
values ('5e5e5e5e-0000-0000-0000-000000000001', 'Free Ship Shop', 'store', false, true);

insert into public.products (id, title)
values ('5e5e5e5e-0000-0000-0000-000000000002', 'Free Ship Hoodie');

insert into public.variants (id, product_id, sku, size, price_egp)
values ('5e5e5e5e-0000-0000-0000-00000000000a', '5e5e5e5e-0000-0000-0000-000000000002', 'FSH-M', 'M', 2085.00);

select public.record_stock_movements(
  '5e5e5e5e-0000-0000-0000-000000000001', 'production_in',
  '[{"variant_id":"5e5e5e5e-0000-0000-0000-00000000000a","quantity_delta":5}]'::jsonb
);

create temporary table fs on commit drop as
select (public.save_offer(null, 'Free shipping test', null, 0, current_date - 5, null, true, 80, 'free_shipping')).id;

create temporary table t on commit drop as
select
  (public.create_store_sale(
     p_location_id => '5e5e5e5e-0000-0000-0000-000000000001', p_payment_method => 'cod',
     p_items => '[{"variant_id":"5e5e5e5e-0000-0000-0000-00000000000a","quantity":1}]'::jsonb,
     p_idempotency_key => 'free-ship-1', p_channel => 'dm')).id as free_id,
  (public.create_store_sale(
     p_location_id => '5e5e5e5e-0000-0000-0000-000000000001', p_payment_method => 'cod',
     p_items => '[{"variant_id":"5e5e5e5e-0000-0000-0000-00000000000a","quantity":1}]'::jsonb,
     p_idempotency_key => 'free-ship-2', p_channel => 'dm', p_shipping_egp => 80)).id as paid_id;

select public.set_order_free_shipping((select free_id from t), true);

select ok(
  (select shipping_discount_egp > 0 from public.orders where id = (select free_id from t)),
  'An order by message with no shipping can be marked as shipping free');
select is(
  (select count(*)::integer from public.v_offer_shipping
    where offer_id = (select id from fs) and order_id = (select free_id from t)),
  1, 'and the free-shipping offer counts it');
select is(
  (select total_egp || ' ' || shipping_egp from public.orders where id = (select free_id from t)),
  '2085.00 0.00', 'What the customer pays does not change');
select is(
  (select count(*)::integer from public.order_events
    where order_id = (select free_id from t) and event_type = 'free_shipping_added'),
  1, 'The order''s history says so');

select public.set_order_free_shipping((select free_id from t), false);
select is(
  (select count(*)::integer from public.v_offer_shipping
    where offer_id = (select id from fs) and order_id = (select free_id from t)),
  0, 'Taken off, the offer no longer counts it');

select throws_ok(
  format('select public.set_order_free_shipping(%L, true)', (select paid_id from t)),
  '23514', null, 'An order the customer pays shipping on is not free');

update public.offers set is_active = false where id = (select id from fs);
select throws_ok(
  format('select public.set_order_free_shipping(%L, true)', (select free_id from t)),
  '23514', null, 'Nor is one when no free-shipping offer is running');

select * from finish();
rollback;
