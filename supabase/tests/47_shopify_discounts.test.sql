-- ---------------------------------------------------------------------------
-- Shopify discounts reach the CRM, once.
--
-- What matters: a discount on a line (the automatic WINTER OFFER gift) is
-- taken off once, not again as the order's discount (#1712); a discount
-- added later by editing the order in Shopify (#1706) reaches an order still
-- in the building, and is flagged with both totals once a parcel is booked;
-- and a discount given in the CRM is not undone by an unrelated update.
-- ---------------------------------------------------------------------------

begin;
select plan(16);

-- --- Fixtures --------------------------------------------------------------

insert into public.locations (id, name, type, is_default, is_active, shopify_location_id)
values ('e7e7e7e7-0000-0000-0000-000000000001', 'Discount Test Warehouse', 'warehouse', false, true, 55547);

insert into public.products (id, title)
values ('e7e7e7e7-0000-0000-0000-000000000002', 'Discount Test Jacket');

insert into public.variants (id, product_id, sku, size, price_egp, shopify_variant_id)
values
  ('e7e7e7e7-0000-0000-0000-00000000000a', 'e7e7e7e7-0000-0000-0000-000000000002', 'DISC-JACKET', 'M', 1500.00, 47701),
  ('e7e7e7e7-0000-0000-0000-00000000000b', 'e7e7e7e7-0000-0000-0000-000000000002', 'DISC-HOODIE', 'M', 620.00, 47702),
  ('e7e7e7e7-0000-0000-0000-00000000000c', 'e7e7e7e7-0000-0000-0000-000000000002', 'DISC-GIFT', 'M', 700.00, 47703);

select public.record_stock_movements(
  'e7e7e7e7-0000-0000-0000-000000000001',
  'production_in',
  '[{"variant_id":"e7e7e7e7-0000-0000-0000-00000000000a","quantity_delta":10},
    {"variant_id":"e7e7e7e7-0000-0000-0000-00000000000b","quantity_delta":10},
    {"variant_id":"e7e7e7e7-0000-0000-0000-00000000000c","quantity_delta":10}]'::jsonb
);

create or replace function pg_temp.line(p_variant bigint, p_sku text, p_price text, p_line_discount text default '0.00')
returns jsonb
language sql
as $$
  select jsonb_build_object(
    'id', p_variant * 10, 'variant_id', p_variant, 'sku', p_sku,
    'title', 'Discount Test ' || p_sku, 'variant_title', 'M',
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
    'customer', jsonb_build_object('id', 900147, 'first_name', 'Mona', 'last_name', 'Fathy'),
    'shipping_address', jsonb_build_object('first_name', 'Mona', 'last_name', 'Fathy', 'address1', '7 Street', 'city', 'Cairo'),
    'line_items', jsonb_build_array(
      pg_temp.line(47701, 'DISC-JACKET', '1500.00'),
      pg_temp.line(47702, 'DISC-HOODIE', '620.00'),
      pg_temp.line(47703, 'DISC-GIFT', '700.00', p_gift_line_discount)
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

-- --- A discount on a line is taken off once ----------------------------------

-- #1712: the automatic gift is 700 off the gift's line, and Shopify's
-- total_discounts (700) counts that same 700.
select public.ingest_shopify_order(
  pg_temp.web_order(4771712, '2026-12-10T10:00:00+02:00', '700.00', '700.00'),
  'e7e7e7e7-0000-0000-0000-000000000001'
);

select is(pg_temp.money(4771712), '(2120.00,0.00,2120.00,95.00)',
  'A gift taken off its line is not taken off the order again: 2,120 + 95, as in Shopify');

select is(
  (select li.discount_egp::text from public.order_line_items li
     join public.orders o on o.id = li.order_id
    where o.shopify_order_id = 4771712 and li.sku = 'DISC-GIFT'),
  '700.00',
  'The gift''s 700 stays on its own line');

-- An order-wide discount at checkout is still the order's discount.
select public.ingest_shopify_order(
  pg_temp.web_order(4771800, '2026-12-10T10:00:00+02:00', '100.00'),
  'e7e7e7e7-0000-0000-0000-000000000001'
);

select is(pg_temp.money(4771800), '(2820.00,100.00,2720.00,95.00)',
  'A discount on the whole order is still taken off the order');

-- --- A discount added in Shopify afterwards -----------------------------------

-- #1706: placed with no discount ...
select public.ingest_shopify_order(
  pg_temp.web_order(4771706, '2026-12-08T10:00:00+02:00', '0.00'),
  'e7e7e7e7-0000-0000-0000-000000000001'
);

select is(pg_temp.money(4771706), '(2820.00,0.00,2820.00,95.00)', 'Placed at full price');

-- ... then 700 off added by editing the order in Shopify.
select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4771706, '2026-12-08T15:19:00+02:00', '700.00')) ->> 'result',
  'discount_updated',
  'A discount added in Shopify to an order still in the building is followed');

select is(pg_temp.money(4771706), '(2820.00,700.00,2120.00,95.00)',
  '...and the customer now pays 2,120 + 95, as in Shopify');

select is(
  (select count(*)::integer from public.order_events e
     join public.orders o on o.id = e.order_id
    where o.shopify_order_id = 4771706 and e.note = 'Discount changed in Shopify'),
  1,
  'The change is written on the order''s history');

select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4771706, '2026-12-08T16:00:00+02:00', '700.00')) ->> 'result',
  'unchanged',
  'The next update with the same discount changes nothing');

-- A discount given in the CRM's order editor is not undone by an unrelated
-- update from Shopify (a tag, an address fix).
update public.orders
   set discount_egp = 750, total_egp = subtotal_egp - 750
 where shopify_order_id = 4771706;

select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4771706, '2026-12-08T17:00:00+02:00', '700.00')) ->> 'result',
  'unchanged',
  'An update whose discount did not move in Shopify leaves the CRM''s own discount alone');

select is(pg_temp.money(4771706), '(2820.00,750.00,2070.00,95.00)', '...750 stays');

-- Taken off again in Shopify: followed back to full price.
select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4771706, '2026-12-08T18:00:00+02:00', '0.00')) ->> 'result',
  'discount_updated',
  'A discount removed in Shopify is followed too');

select is(pg_temp.money(4771706), '(2820.00,0.00,2820.00,95.00)', '...back to full price');

-- --- Once a parcel is booked, a person decides ---------------------------------

-- #1717: on its way with the courier when 550 off was added in Shopify.
select public.ingest_shopify_order(
  pg_temp.web_order(4771717, '2026-12-11T10:00:00+02:00', '0.00'),
  'e7e7e7e7-0000-0000-0000-000000000001'
);
-- Learns what Shopify says before the parcel leaves.
select public.sync_shopify_order_lines(pg_temp.web_order(4771717, '2026-12-11T11:00:00+02:00', '0.00'));

update public.orders set fulfillment_status = 'in_transit' where shopify_order_id = 4771717;
insert into public.shipments (order_id, courier, tracking_number, direction, status, cod_amount_egp, handed_over_at)
select id, 'accurate', 'DISC-TRK-1717', 'outbound', 'in_transit', 2915, now()
  from public.orders where shopify_order_id = 4771717;

select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4771717, '2026-12-12T10:00:00+02:00', '550.00')) ->> 'result',
  'flagged',
  'A discount added in Shopify after the parcel left is flagged, not followed');

select is(pg_temp.money(4771717), '(2820.00,0.00,2820.00,95.00)',
  '...the CRM keeps what the courier was told to collect until a person decides');

select is(
  (select row(details ->> 'money_changed', details ->> 'crm_total', details ->> 'shopify_total')::text
     from public.sync_issues
    where type = 'order_changed_in_shopify' and details ->> 'order_number' = '#1717'
      and resolved_at is null),
  '(true,2915.00,2365.00)',
  'The flag says the money changed and shows both totals');

select is(
  public.sync_shopify_order_lines(pg_temp.web_order(4771717, '2026-12-12T11:00:00+02:00', '550.00')) ->> 'result',
  'unchanged',
  'It is flagged once, not again on every later update');

select * from finish();
rollback;
