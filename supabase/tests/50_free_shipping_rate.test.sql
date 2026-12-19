-- ---------------------------------------------------------------------------
-- Free shipping given as a Shopify delivery rate (0 EGP over 2,000), not as a
-- discount.
--
-- What matters: such an order pays no shipping, keeps its goods' price, and
-- is recorded as free shipping with the fee usually charged to its area as
-- what was waived; a free-shipping offer counts it; a paid delivery or a
-- store pickup is not free shipping.
-- ---------------------------------------------------------------------------

begin;
select plan(7);

-- --- Fixtures --------------------------------------------------------------

insert into public.locations (id, name, type, is_default, is_active, shopify_location_id)
values ('e5e5e5e5-0000-0000-0000-000000000001', 'Free Rate Warehouse', 'warehouse', false, true, 55550);

insert into public.products (id, title)
values ('e5e5e5e5-0000-0000-0000-000000000002', 'Free Rate Jacket');

insert into public.variants (id, product_id, sku, size, price_egp, shopify_variant_id)
values ('e5e5e5e5-0000-0000-0000-00000000000a', 'e5e5e5e5-0000-0000-0000-000000000002', 'FR-JACKET', 'M', 1100.00, 50901);

select public.record_stock_movements(
  'e5e5e5e5-0000-0000-0000-000000000001',
  'production_in',
  '[{"variant_id":"e5e5e5e5-0000-0000-0000-00000000000a","quantity_delta":20}]'::jsonb
);

-- p_qty jackets to a governorate, delivered at p_fee under p_rate's name.
create or replace function pg_temp.web_order(p_id bigint, p_updated_at text, p_qty integer,
                                             p_fee text, p_rate text, p_governorate text)
returns jsonb
language sql
as $$
  select jsonb_build_object(
    'id', p_id,
    'name', '#' || (p_id % 10000)::text,
    'created_at', '2026-12-20T12:00:00+02:00',
    'updated_at', p_updated_at,
    'currency', 'EGP',
    'financial_status', 'pending',
    'total_discounts', '0.00',
    'current_total_discounts', '0.00',
    'payment_gateway_names', jsonb_build_array('Cash on Delivery (COD)'),
    'total_shipping_price_set', jsonb_build_object(
      'shop_money', jsonb_build_object('amount', p_fee, 'currency_code', 'EGP')),
    'discount_applications', '[]'::jsonb,
    'shipping_lines', jsonb_build_array(jsonb_build_object(
      'title', p_rate, 'code', p_rate, 'price', p_fee, 'discounted_price', p_fee,
      'is_removed', false, 'discount_allocations', '[]'::jsonb)),
    'customer', jsonb_build_object('id', 900150, 'first_name', 'Omar', 'last_name', 'Adel'),
    'shipping_address', jsonb_build_object('first_name', 'Omar', 'last_name', 'Adel', 'address1', '3 Street',
                                           'city', 'Somewhere', 'province', p_governorate),
    'line_items', jsonb_build_array(jsonb_build_object(
      'id', 509010, 'variant_id', 50901, 'sku', 'FR-JACKET', 'title', 'Free Rate Jacket',
      'quantity', p_qty, 'current_quantity', p_qty, 'price', '1100.00', 'total_discount', '0.00'))
  );
$$;

create or replace function pg_temp.money(p_id bigint)
returns text
language sql
as $$
  select row(subtotal_egp, discount_egp, total_egp, shipping_egp, shipping_discount_egp, shipping_discount_title)::text
    from public.orders where shopify_order_id = p_id;
$$;

-- Two earlier orders to the area paid 140 for delivery: that is its usual fee.
select public.ingest_shopify_order(pg_temp.web_order(5092001, '2026-12-20T12:00:00+02:00', 1, '140.00', 'Remote Delivery', 'Matrouh'),
                                   'e5e5e5e5-0000-0000-0000-000000000001');
select public.ingest_shopify_order(pg_temp.web_order(5092002, '2026-12-20T12:00:00+02:00', 1, '140.00', 'Remote Delivery', 'Matrouh'),
                                   'e5e5e5e5-0000-0000-0000-000000000001');

select is(pg_temp.money(5092001), '(1100.00,0.00,1100.00,140.00,0.00,)',
  'A paid delivery is not free shipping');

-- --- A 0 EGP delivery rate is free shipping ------------------------------------

select public.ingest_shopify_order(pg_temp.web_order(5092003, '2026-12-20T12:00:00+02:00', 2, '0.00', 'Free Shipping', 'Matrouh'),
                                   'e5e5e5e5-0000-0000-0000-000000000001');

select is(pg_temp.money(5092003), '(2200.00,0.00,2200.00,0.00,140.00,"Free Shipping")',
  'A 0 EGP rate: no shipping to pay, the goods keep their price, and the area''s usual 140 is waived');

select is(public.usual_shipping_fee('nowhere at all')::text, '140.00',
  'An area with no orders yet takes the usual fee across all areas');

-- A store pickup costs nothing too, but nothing was waived.
select public.ingest_shopify_order(pg_temp.web_order(5092004, '2026-12-20T12:00:00+02:00', 2, '0.00', 'Store Pickup', 'Matrouh'),
                                   'e5e5e5e5-0000-0000-0000-000000000001');

select is(pg_temp.money(5092004), '(2200.00,0.00,2200.00,0.00,0.00,)',
  'A store pickup is not free shipping');

-- --- Counted by a free-shipping offer --------------------------------------------

create temporary table fs on commit drop as
select (public.save_offer(null, 'Free shipping rate', null, 0, '2026-12-19', null, true, 80, 'free_shipping')).id;

select is(
  (select string_agg(order_number || ':' || waived_egp, ', ' order by order_number)
     from public.v_offer_shipping where offer_id = (select id from fs)),
  '#2003:140.00',
  'An offer with no title counts the order that went free');

-- --- Changed in Shopify afterwards ----------------------------------------------

-- One jacket taken off: back under 2,000, so delivery is charged again.
select public.sync_shopify_order_lines(pg_temp.web_order(5092003, '2026-12-20T13:00:00+02:00', 1, '140.00', 'Remote Delivery', 'Matrouh'));

select is(pg_temp.money(5092003), '(1100.00,0.00,1100.00,140.00,0.00,)',
  'Edited under 2,000 in Shopify: the delivery is paid and nothing is waived');

select public.sync_shopify_order_lines(pg_temp.web_order(5092003, '2026-12-20T14:00:00+02:00', 2, '0.00', 'Free Shipping', 'Matrouh'));

select is(pg_temp.money(5092003), '(2200.00,0.00,2200.00,0.00,140.00,"Free Shipping")',
  'Back over 2,000: free again');

select * from finish();
rollback;
