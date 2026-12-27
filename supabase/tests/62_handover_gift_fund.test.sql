-- ---------------------------------------------------------------------------
-- A handover the owner's way: gifts from the gift fund, shipping he covers.
--
-- What matters: an order's pieces say what they list at as well as what was
-- paid for them, and which were an offer's gift - named for its line, or read
-- from the discount that took a line to nothing; and a closed handover keeps
-- what the gift fund and the shipping added beside its cash.
-- ---------------------------------------------------------------------------

begin;
select plan(5);

update public.handover_settings set starts_on = current_date - 30;

insert into public.locations (id, name, type, is_default, is_active)
values ('9b9b9b9b-0000-0000-0000-000000000001', 'Gift Fund Shop', 'store', false, true);

insert into public.products (id, title)
values
  ('9b9b9b9b-0000-0000-0000-000000000002', 'Fund Sweater'),
  ('9b9b9b9b-0000-0000-0000-000000000003', 'Fund Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values
  ('9b9b9b9b-0000-0000-0000-00000000000a', '9b9b9b9b-0000-0000-0000-000000000002', 'FS-M', 'M', 600.00),
  ('9b9b9b9b-0000-0000-0000-00000000000b', '9b9b9b9b-0000-0000-0000-000000000003', 'FJ-M', 'M', 400.00);

select public.record_stock_movements(
  '9b9b9b9b-0000-0000-0000-000000000001', 'production_in',
  '[{"variant_id":"9b9b9b9b-0000-0000-0000-00000000000a","quantity_delta":5},
    {"variant_id":"9b9b9b9b-0000-0000-0000-00000000000b","quantity_delta":5}]'::jsonb
);

insert into public.offers (id, name, budget_egp, starts_on)
values ('9b9b9b9b-0000-0000-0000-0000000000a1', 'Fund Offer', 10000, current_date - 10);

-- A sweater paid for and a jacket given: 400 off the order, the gift named for its line.
create temporary table t (k text primary key, id uuid) on commit drop;
insert into t values ('a', (public.create_store_sale(
  p_location_id => '9b9b9b9b-0000-0000-0000-000000000001', p_payment_method => 'cash',
  p_items => '[{"variant_id":"9b9b9b9b-0000-0000-0000-00000000000a","quantity":1},
               {"variant_id":"9b9b9b9b-0000-0000-0000-00000000000b","quantity":1}]'::jsonb,
  p_idempotency_key => 'gift-fund-sale-a', p_discount_egp => 400)).id);
insert into public.order_offer_gifts (offer_id, order_id, order_line_item_id, value_egp, source)
select '9b9b9b9b-0000-0000-0000-0000000000a1', t.id,
       (select id from public.order_line_items where order_id = t.id and sku = 'FJ-M'), 400, 'manual'
  from t where k = 'a';

select is(
  (select sum(total_egp) from public.v_order_products where order_id = (select id from t where k = 'a')),
  600.00, 'An order''s pieces add up to what was paid for them');
select is(
  (select sum(list_total_egp) from public.v_order_products where order_id = (select id from t where k = 'a')),
  1000.00, 'and to their price before the order''s discount');
select is(
  (select row(gift_offer, list_total_egp)::text from public.v_order_products
    where order_id = (select id from t where k = 'a') and title = 'Fund Jacket'),
  '("Fund Offer",400.00)', 'The gift piece says which offer gave it, at its price');

-- A gift read from a discount names no line: it is the line taken to nothing.
insert into t values ('b', (public.create_store_sale(
  p_location_id => '9b9b9b9b-0000-0000-0000-000000000001', p_payment_method => 'cash',
  p_items => '[{"variant_id":"9b9b9b9b-0000-0000-0000-00000000000a","quantity":1},
               {"variant_id":"9b9b9b9b-0000-0000-0000-00000000000b","quantity":1}]'::jsonb,
  p_idempotency_key => 'gift-fund-sale-b')).id);
update public.order_line_items set total_egp = 0
 where order_id = (select id from t where k = 'b') and sku = 'FJ-M';
insert into public.order_offer_gifts (offer_id, order_id, order_line_item_id, value_egp, source)
select '9b9b9b9b-0000-0000-0000-0000000000a1', t.id, null, 400, 'shopify' from t where k = 'b';

select is(
  (select row(gift_offer, list_total_egp)::text from public.v_order_products
    where order_id = (select id from t where k = 'b') and title = 'Fund Jacket'),
  '("Fund Offer",400.00)', 'A gift with no line named is the line its discount took to nothing');

-- --- Closing keeps what was put in beside the cash -------------------------------

select is(
  (select row(total_egp, gift_fund_egp, shipping_covered_egp)::text
     from public.close_handover(
       jsonb_build_array(jsonb_build_object('source', 'shop', 'ref_id', (select id from t where k = 'a'))),
       'with the gift fund', 400, 20)),
  '(600.00,400.00,20.00)', 'A closed handover keeps its cash, and what the gift fund and the shipping added');

select * from finish();
rollback;
