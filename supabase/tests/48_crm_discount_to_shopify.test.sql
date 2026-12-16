-- ---------------------------------------------------------------------------
-- A discount given in the CRM reaches Shopify.
--
-- What matters: a changed discount queues the order for Shopify like a
-- changed fee; the sync is told everything that should be off the order;
-- what it did is kept, so the webhook our own edit sends back is not taken
-- for a change made in Shopify; and a discount Shopify refused is written on
-- the order's history.
-- ---------------------------------------------------------------------------

begin;
select plan(9);

-- --- Fixtures --------------------------------------------------------------

insert into public.locations (id, name, type, is_default, is_active, shopify_location_id)
values ('e8e8e8e8-0000-0000-0000-000000000001', 'CRM Discount Test Warehouse', 'warehouse', false, true, 55548);

insert into public.products (id, title)
values ('e8e8e8e8-0000-0000-0000-000000000002', 'CRM Discount Test Jacket');

insert into public.variants (id, product_id, sku, size, price_egp, shopify_variant_id)
values
  ('e8e8e8e8-0000-0000-0000-00000000000a', 'e8e8e8e8-0000-0000-0000-000000000002', 'CRMD-JACKET', 'M', 1500.00, 48801),
  ('e8e8e8e8-0000-0000-0000-00000000000b', 'e8e8e8e8-0000-0000-0000-000000000002', 'CRMD-HOODIE', 'M', 620.00, 48802),
  ('e8e8e8e8-0000-0000-0000-00000000000c', 'e8e8e8e8-0000-0000-0000-000000000002', 'CRMD-GIFT', 'M', 700.00, 48803);

select public.record_stock_movements(
  'e8e8e8e8-0000-0000-0000-000000000001',
  'production_in',
  '[{"variant_id":"e8e8e8e8-0000-0000-0000-00000000000a","quantity_delta":10},
    {"variant_id":"e8e8e8e8-0000-0000-0000-00000000000b","quantity_delta":10},
    {"variant_id":"e8e8e8e8-0000-0000-0000-00000000000c","quantity_delta":10}]'::jsonb
);

create or replace function pg_temp.line(p_variant bigint, p_sku text, p_price text, p_line_discount text default '0.00')
returns jsonb
language sql
as $$
  select jsonb_build_object(
    'id', p_variant * 10, 'variant_id', p_variant, 'sku', p_sku,
    'title', 'CRM Discount Test ' || p_sku, 'variant_title', 'M',
    'quantity', 1, 'current_quantity', 1,
    'price', p_price, 'total_discount', p_line_discount
  );
$$;

-- The three pieces of #1706/#1712: jacket 1500, hoodie 620, gift 700.
create or replace function pg_temp.web_order(p_id bigint, p_updated_at text, p_discounts text,
                                             p_gift_line_discount text default '0.00')
returns jsonb
language sql
as $$
  select jsonb_build_object(
    'id', p_id,
    'name', '#' || (p_id % 10000)::text,
    'updated_at', p_updated_at,
    'currency', 'EGP',
    'financial_status', 'pending',
    'total_discounts', p_discounts,
    'current_total_discounts', p_discounts,
    'current_total_price', (2820 - p_discounts::numeric + 95)::text,
    'payment_gateway_names', jsonb_build_array('Cash on Delivery (COD)'),
    'total_shipping_price_set', jsonb_build_object(
      'shop_money', jsonb_build_object('amount', '95.00', 'currency_code', 'EGP')
    ),
    'shipping_lines', jsonb_build_array(jsonb_build_object('title', 'Delivery', 'price', '95.00', 'is_removed', false)),
    'customer', jsonb_build_object('id', 900148, 'first_name', 'Mona', 'last_name', 'Fathy'),
    'shipping_address', jsonb_build_object('first_name', 'Mona', 'last_name', 'Fathy', 'address1', '7 Street', 'city', 'Cairo'),
    'line_items', jsonb_build_array(
      pg_temp.line(48801, 'CRMD-JACKET', '1500.00'),
      pg_temp.line(48802, 'CRMD-HOODIE', '620.00'),
      pg_temp.line(48803, 'CRMD-GIFT', '700.00', p_gift_line_discount)
    )
  );
$$;

create or replace function pg_temp.money(p_id bigint)
returns text
language sql
as $$
  select row(subtotal_egp, discount_egp, total_egp, shipping_egp)::text
    from public.orders where shopify_order_id = p_id;
$$;

-- --- #1733: a sweater given free, typed in the CRM -----------------------------

select public.ingest_shopify_order(
  pg_temp.web_order(4881733, '2026-12-16T15:49:37+02:00', '0.00'),
  'e8e8e8e8-0000-0000-0000-000000000001'
);
-- Learns Shopify's figure, as every order does from its first update.
select public.sync_shopify_order_lines(pg_temp.web_order(4881733, '2026-12-16T15:50:00+02:00', '0.00'));

create temporary table o1733 on commit drop as
select id from public.orders where shopify_order_id = 4881733;

select is(
  (select count(*)::integer from public.shopify_order_outbox where order_id = (select id from o1733)),
  0, 'Nothing waiting for Shopify to begin with');

select public.update_order_details((select id from o1733), p_discount_egp => 700);

select is(
  (select count(*)::integer from public.shopify_order_outbox where order_id = (select id from o1733)),
  1, 'A new discount queues the order for Shopify');

select is(
  (select row(t ->> 'discount_egp', t ->> 'line_discounts_egp')::text
     from (select public.shopify_order_sync_target((select id from o1733)) as t) x),
  '(700.00,0.00)',
  'The sync is told the order''s discount and what is off its lines');

create temporary table claimed on commit drop as
select * from public.claim_shopify_order_sync(10, (select id from o1733));

-- What the edge function reports once Shopify took it.
select public.complete_shopify_order_sync(
  (select id from o1733), (select requested_at from claimed), true, null,
  '{"changed": true, "discount_updated": true, "shopify_discounts_egp": 700}'::jsonb,
  '2026-12-16T16:20:00+02:00'
);

select is(
  (select shopify_discounts_egp::text from public.orders where id = (select id from o1733)),
  '700.00', 'What Shopify now takes off is kept');

select is(
  (select count(*)::integer from public.shopify_order_outbox where order_id = (select id from o1733)),
  0, 'Done: off the queue');

-- The webhook for an update after ours carries the 700: nothing to follow.
select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4881733, '2026-12-16T16:30:00+02:00', '700.00')) ->> 'result',
  'unchanged',
  'Our own discount coming back from Shopify changes nothing');

select is(
  (select row(discount_egp, total_egp)::text from public.orders where id = (select id from o1733)),
  '(700.00,2120.00)', '...and the CRM keeps 700 off');

-- The same figure again is not sent again.
select public.update_order_details((select id from o1733), p_discount_egp => 700);
select is(
  (select count(*)::integer from public.shopify_order_outbox where order_id = (select id from o1733)),
  0, 'Saving the same discount does not queue the order');

-- Shopify refused: the order's history says so.
select public.update_order_details((select id from o1733), p_discount_egp => 100);
truncate claimed;
insert into claimed select * from public.claim_shopify_order_sync(10, (select id from o1733));
select public.complete_shopify_order_sync(
  (select id from o1733), (select requested_at from claimed), true, null,
  '{"changed": false, "discount_updated": false, "discount_problem": "Shopify already has 700.00 off"}'::jsonb,
  null
);

select is(
  (select count(*)::integer from public.order_events
    where order_id = (select id from o1733) and event_type = 'shopify_synced'
      and details ->> 'discount_updated' = 'false'),
  1, 'A discount Shopify did not take is written on the order''s history');

select * from finish();
rollback;
