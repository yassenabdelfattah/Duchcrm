-- ---------------------------------------------------------------------------
-- Free shipping, tracked like an offer.
--
-- What matters: a free-shipping discount in Shopify is the fee waived - the
-- customer pays no shipping and the goods keep their price, rather than the
-- fee charged and taken off the goods; a free-shipping offer lists the
-- orders it covered with what was waived and what the courier charged; and
-- it takes no gifts.
-- ---------------------------------------------------------------------------

begin;
select plan(13);

-- --- Fixtures --------------------------------------------------------------

insert into public.locations (id, name, type, is_default, is_active, shopify_location_id)
values ('e9e9e9e9-0000-0000-0000-000000000001', 'Free Shipping Warehouse', 'warehouse', false, true, 55549);

insert into public.products (id, title)
values ('e9e9e9e9-0000-0000-0000-000000000002', 'Free Shipping Jacket');

insert into public.variants (id, product_id, sku, size, price_egp, shopify_variant_id)
values
  ('e9e9e9e9-0000-0000-0000-00000000000a', 'e9e9e9e9-0000-0000-0000-000000000002', 'FS-JACKET', 'M', 1500.00, 49901),
  ('e9e9e9e9-0000-0000-0000-00000000000b', 'e9e9e9e9-0000-0000-0000-000000000002', 'FS-HOODIE', 'M', 700.00, 49902);

select public.record_stock_movements(
  'e9e9e9e9-0000-0000-0000-000000000001',
  'production_in',
  '[{"variant_id":"e9e9e9e9-0000-0000-0000-00000000000a","quantity_delta":10},
    {"variant_id":"e9e9e9e9-0000-0000-0000-00000000000b","quantity_delta":10}]'::jsonb
);

-- A jacket and a hoodie (2,200), 80 delivery, optionally sent free and with
-- the hoodie 700 off its line.
create or replace function pg_temp.web_order(p_id bigint, p_updated_at text, p_free boolean,
                                             p_hoodie_off text default '0.00', p_jacket boolean default true)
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
    'total_discounts', (p_hoodie_off::numeric + case when p_free then 80 else 0 end)::text,
    'current_total_discounts', (p_hoodie_off::numeric + case when p_free then 80 else 0 end)::text,
    'payment_gateway_names', jsonb_build_array('Cash on Delivery (COD)'),
    'total_shipping_price_set', jsonb_build_object(
      'shop_money', jsonb_build_object('amount', '80.00', 'currency_code', 'EGP')
    ),
    'discount_applications',
      case when p_free then jsonb_build_array(jsonb_build_object(
        'type', 'automatic', 'title', 'FREE SHIPPING', 'value', '100.0', 'value_type', 'percentage',
        'target_type', 'shipping_line', 'target_selection', 'all', 'allocation_method', 'each'))
      else '[]'::jsonb end,
    'shipping_lines', jsonb_build_array(jsonb_build_object(
      'title', 'Standard Delivery', 'price', '80.00', 'is_removed', false,
      'discounted_price', case when p_free then '0.00' else '80.00' end,
      'discount_allocations', case when p_free
        then jsonb_build_array(jsonb_build_object('amount', '80.00', 'discount_application_index', 0))
        else '[]'::jsonb end
    )),
    'customer', jsonb_build_object('id', 900149, 'first_name', 'Hana', 'last_name', 'Samir'),
    'shipping_address', jsonb_build_object('first_name', 'Hana', 'last_name', 'Samir', 'address1', '9 Street', 'city', 'Cairo'),
    'line_items', (
      select jsonb_agg(x) from (
        select jsonb_build_object('id', 499010, 'variant_id', 49901, 'sku', 'FS-JACKET', 'title', 'Free Shipping Jacket',
                                  'quantity', 1, 'current_quantity', 1, 'price', '1500.00', 'total_discount', '0.00') x
         where p_jacket
        union all
        select jsonb_build_object('id', 499020, 'variant_id', 49902, 'sku', 'FS-HOODIE', 'title', 'Free Shipping Hoodie',
                                  'quantity', 1, 'current_quantity', 1, 'price', '700.00', 'total_discount', p_hoodie_off)
      ) l
    )
  );
$$;

create or replace function pg_temp.money(p_id bigint)
returns text
language sql
as $$
  select row(subtotal_egp, discount_egp, total_egp, shipping_egp, shipping_discount_egp, shipping_discount_title)::text
    from public.orders where shopify_order_id = p_id;
$$;

-- --- A free-shipping discount is the fee waived ------------------------------

select public.ingest_shopify_order(pg_temp.web_order(4992001, '2026-12-20T12:00:00+02:00', true),
                                   'e9e9e9e9-0000-0000-0000-000000000001');

select is(pg_temp.money(4992001), '(2200.00,0.00,2200.00,0.00,80.00,"FREE SHIPPING")',
  'Free shipping: no shipping to pay, the goods keep their price, and 80 is recorded as waived');

-- Free shipping and a gift on a line together: each in its place.
select public.ingest_shopify_order(pg_temp.web_order(4992002, '2026-12-20T12:00:00+02:00', true, '700.00'),
                                   'e9e9e9e9-0000-0000-0000-000000000001');

select is(pg_temp.money(4992002), '(1500.00,0.00,1500.00,0.00,80.00,"FREE SHIPPING")',
  'With a gift on a line as well, neither is taken off twice');

-- Under 2,000: pays its delivery as always.
select public.ingest_shopify_order(pg_temp.web_order(4992003, '2026-12-20T12:00:00+02:00', false, '0.00', false),
                                   'e9e9e9e9-0000-0000-0000-000000000001');

select is(pg_temp.money(4992003), '(700.00,0.00,700.00,80.00,0.00,)',
  'An order without free shipping pays its delivery, nothing waived');

-- --- A free-shipping offer ------------------------------------------------------

create temporary table fs on commit drop as
select (public.save_offer(null, 'Free shipping 2000+', 'free shipping', 0, '2026-12-19', null, true, 80, 'free_shipping')).id;

select is(
  (select string_agg(order_number || ':' || waived_egp || ':' || state, ', ' order by order_number)
     from public.v_offer_shipping where offer_id = (select id from fs)),
  '#2001:80.00:pending, #2002:80.00:pending',
  'The offer lists the orders that went free, matched on the discount''s title whatever its case');

insert into public.courier_settlements (id, reference)
values ('e9e9e9e9-0000-0000-0000-0000000000f1', 'FREE-SHIP-STATEMENT');
insert into public.settlement_lines (settlement_id, order_id, outcome, collected_egp, fee_egp)
values ('e9e9e9e9-0000-0000-0000-0000000000f1',
        (select id from public.orders where shopify_order_id = 4992001), 'delivered', 2200, 75);

select is(
  (select courier_fee_egp::text from public.v_offer_shipping where order_number = '#2001'),
  '75.00',
  'What the courier charged us for the parcel shows once its statement is in');

select is(
  (select row(kind, used_egp, gifts, courier_fees_egp)::text from public.v_offer_budget where offer_id = (select id from fs)),
  '(free_shipping,160.00,2,75.00)',
  'Its summary: two orders, 160 waived, 75 charged by the courier so far');

select is(
  (select count(*)::integer from public.order_offer_gifts where offer_id = (select id from fs)),
  0,
  'Free shipping gives no gifts');

select throws_ok(
  $$ select public.add_offer_gift((select id from public.orders where shopify_order_id = 4992003), (select id from fs), 80) $$,
  '22023', null,
  'A gift cannot be added to a free-shipping offer');

-- An offer that ended, or another title, does not count them.
select public.save_offer(null, 'Old free shipping', 'FREE SHIPPING', 0, '2026-11-01', '2026-11-30', false, 80, 'free_shipping');
select is(
  (select count(*)::integer from public.v_offer_shipping where offer_name = 'Old free shipping'),
  0,
  'Orders outside an offer''s dates are not its');

-- A gift offer is still a gift offer.
select public.save_offer(null, 'Gift', 'GIFT', 1000, '2026-12-19');
select is(
  (select kind from public.offers where name = 'Gift'),
  'gift',
  'An offer is a gift one unless said otherwise');

-- --- Free shipping added in Shopify afterwards ---------------------------------

select public.sync_shopify_order_lines(pg_temp.web_order(4992003, '2026-12-20T12:05:00+02:00', false, '0.00', false));

select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4992003, '2026-12-20T13:00:00+02:00', true, '0.00', false)) ->> 'result',
  'discount_updated',
  'Free shipping given in Shopify to an order still in the building is followed');

select is(pg_temp.money(4992003), '(700.00,0.00,700.00,0.00,80.00,"FREE SHIPPING")',
  '...the delivery becomes free, not a discount on the goods');

select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4992003, '2026-12-20T14:00:00+02:00', true, '0.00', false)) ->> 'result',
  'unchanged',
  'The next update changes nothing');

select * from finish();
rollback;
