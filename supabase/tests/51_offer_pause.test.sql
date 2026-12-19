-- ---------------------------------------------------------------------------
-- Pausing an offer.
--
-- What matters: an order placed while an offer is paused is not counted by
-- it, orders from while it was on stay counted, and switching it back on
-- counts new orders again without pulling in the ones from the pause.
-- ---------------------------------------------------------------------------

begin;
select plan(8);

insert into public.locations (id, name, type, is_default, is_active, shopify_location_id)
values ('e6e6e6e6-0000-0000-0000-000000000001', 'Pause Warehouse', 'warehouse', false, true, 55551);

insert into public.products (id, title)
values ('e6e6e6e6-0000-0000-0000-000000000002', 'Pause Jacket');

insert into public.variants (id, product_id, sku, size, price_egp, shopify_variant_id)
values ('e6e6e6e6-0000-0000-0000-00000000000a', 'e6e6e6e6-0000-0000-0000-000000000002', 'PS-JACKET', 'M', 2200.00, 51901);

select public.record_stock_movements(
  'e6e6e6e6-0000-0000-0000-000000000001',
  'production_in',
  '[{"variant_id":"e6e6e6e6-0000-0000-0000-00000000000a","quantity_delta":20}]'::jsonb
);

-- A 2,200 jacket delivered free.
create or replace function pg_temp.web_order(p_id bigint)
returns jsonb
language sql
as $$
  select jsonb_build_object(
    'id', p_id,
    'name', '#' || (p_id % 10000)::text,
    'created_at', '2026-12-20T12:00:00+02:00',
    'updated_at', '2026-12-20T12:00:00+02:00',
    'currency', 'EGP',
    'financial_status', 'pending',
    'total_discounts', '0.00',
    'payment_gateway_names', jsonb_build_array('Cash on Delivery (COD)'),
    'total_shipping_price_set', jsonb_build_object('shop_money', jsonb_build_object('amount', '0.00')),
    'shipping_lines', jsonb_build_array(jsonb_build_object(
      'title', 'Free Shipping', 'price', '0.00', 'discounted_price', '0.00', 'is_removed', false)),
    'customer', jsonb_build_object('id', 900151, 'first_name', 'Mona', 'last_name', 'Ali'),
    'shipping_address', jsonb_build_object('first_name', 'Mona', 'last_name', 'Ali', 'address1', '1 Street',
                                           'city', 'Cairo', 'province', 'Cairo'),
    'line_items', jsonb_build_array(jsonb_build_object(
      'id', 519010, 'variant_id', 51901, 'sku', 'PS-JACKET', 'title', 'Pause Jacket',
      'quantity', 1, 'current_quantity', 1, 'price', '2200.00', 'total_discount', '0.00'))
  );
$$;

create temporary table fs on commit drop as
select (public.save_offer(null, 'Free shipping', null, 0, '2026-12-01', null, true, 80, 'free_shipping')).id;

create or replace function pg_temp.counted()
returns text
language sql
as $$
  select coalesce(string_agg(order_number, ', ' order by order_number), '')
    from public.v_offer_shipping where offer_id = (select id from fs);
$$;

-- On: counted. (Times are set by hand: a test runs in one instant.)
select public.ingest_shopify_order(pg_temp.web_order(5192001), 'e6e6e6e6-0000-0000-0000-000000000001');
update public.orders set created_at = '2026-12-20 10:00+00' where shopify_order_id = 5192001;

select is(pg_temp.counted(), '#2001', 'An order placed while the offer is on is counted');

-- Paused.
select public.set_offer_active((select id from fs), false);

select is((select count(*)::integer from public.offer_pauses where offer_id = (select id from fs) and resumed_at is null), 1,
  'Pausing opens a pause');

update public.offer_pauses set paused_at = '2026-12-21 10:00+00' where offer_id = (select id from fs);

select public.ingest_shopify_order(pg_temp.web_order(5192002), 'e6e6e6e6-0000-0000-0000-000000000001');
update public.orders set created_at = '2026-12-21 12:00+00' where shopify_order_id = 5192002;

select is(pg_temp.counted(), '#2001', 'An order placed while paused is not counted; the earlier one stays');

-- Back on.
select public.set_offer_active((select id from fs), true);
update public.offer_pauses set resumed_at = '2026-12-22 10:00+00' where offer_id = (select id from fs);

select is((select count(*)::integer from public.offer_pauses where offer_id = (select id from fs) and resumed_at is null), 0,
  'Switching it back on closes the pause');

select public.ingest_shopify_order(pg_temp.web_order(5192003), 'e6e6e6e6-0000-0000-0000-000000000001');
update public.orders set created_at = '2026-12-22 12:00+00' where shopify_order_id = 5192003;

select is(pg_temp.counted(), '#2001, #2003', 'Back on: new orders count again, the one from the pause does not');

-- The offer's form switches it the same way.
select public.save_offer((select id from fs), 'Free shipping', null, 0, '2026-12-01', null, false, 80, 'free_shipping');
select is((select count(*)::integer from public.offer_pauses where offer_id = (select id from fs)), 2,
  'Switching it off in the offer''s form is a pause too');

select is(public.offer_paused((select id from fs), '2026-12-21 12:00+00'), true, 'The pause is kept in its place');

-- Someone who may not manage offers cannot pause one.
set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-00000000dead"}', true);
select throws_ok(
  $$ select public.set_offer_active((select id from fs), true) $$,
  '42501', null,
  'Pausing needs the right to manage offers');
reset role;

select * from finish();
rollback;
