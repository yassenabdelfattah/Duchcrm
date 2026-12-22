-- ---------------------------------------------------------------------------
-- Offer gifts on a statement.
--
-- What matters: a gift piece is listed at its price whatever discount took it
-- to nothing on the order, it says which offer it was a gift of, and the
-- pieces the customer paid for are listed as before.
-- ---------------------------------------------------------------------------

begin;
select plan(3);

insert into public.locations (id, name, type, is_default, is_active)
values ('9f9f9f9f-0000-0000-0000-000000000001', 'Gift Shop', 'store', false, true);

insert into public.products (id, title)
values
  ('9f9f9f9f-0000-0000-0000-000000000002', 'Gift Sweatpants'),
  ('9f9f9f9f-0000-0000-0000-000000000003', 'Gift Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values
  ('9f9f9f9f-0000-0000-0000-00000000000a', '9f9f9f9f-0000-0000-0000-000000000002', 'GS-M', 'M', 675.00),
  ('9f9f9f9f-0000-0000-0000-00000000000b', '9f9f9f9f-0000-0000-0000-000000000003', 'GJ-M', 'M', 700.00);

select public.record_stock_movements(
  '9f9f9f9f-0000-0000-0000-000000000001', 'production_in',
  '[{"variant_id":"9f9f9f9f-0000-0000-0000-00000000000a","quantity_delta":5},
    {"variant_id":"9f9f9f9f-0000-0000-0000-00000000000b","quantity_delta":5}]'::jsonb
);

-- Sweatpants paid for, the jacket a gift: 700 off the order.
create temporary table t on commit drop as
select (public.create_store_sale(
  p_location_id => '9f9f9f9f-0000-0000-0000-000000000001',
  p_payment_method => 'cod',
  p_items => '[{"variant_id":"9f9f9f9f-0000-0000-0000-00000000000a","quantity":1},
               {"variant_id":"9f9f9f9f-0000-0000-0000-00000000000b","quantity":1}]'::jsonb,
  p_idempotency_key => 'statement-gifts', p_channel => 'dm', p_discount_egp => 700)).id as order_id;

insert into public.offers (id, name, budget_egp, starts_on)
values ('9f9f9f9f-0000-0000-0000-0000000000a1', 'Winter Test', 10000, current_date - 10);
insert into public.order_offer_gifts (offer_id, order_id, order_line_item_id, value_egp, source)
select '9f9f9f9f-0000-0000-0000-0000000000a1', order_id,
       (select id from public.order_line_items where order_id = t.order_id and sku = 'GJ-M'), 700, 'manual'
  from t;

update public.orders set fulfillment_status = 'delivered' where id = (select order_id from t);
insert into public.courier_settlements (id, reference)
values ('9f9f9f9f-0000-0000-0000-0000000000f1', 'GIFT-STATEMENT');
insert into public.settlement_lines (settlement_id, order_id, tracking_number, outcome, collected_egp, fee_egp)
select '9f9f9f9f-0000-0000-0000-0000000000f1', order_id, 'GIFT-1', 'delivered', 675, 70 from t;

select is(
  (select total_egp from public.v_settlement_products
    where settlement_id = '9f9f9f9f-0000-0000-0000-0000000000f1' and title = 'Gift Jacket'),
  700.00, 'The gift piece is listed at its price');
select is(
  (select gift_offer from public.v_settlement_products
    where settlement_id = '9f9f9f9f-0000-0000-0000-0000000000f1' and title = 'Gift Jacket'),
  'Winter Test', 'and says which offer it was a gift of');
select is(
  (select coalesce(gift_offer, 'paid') || ' ' || total_egp from public.v_settlement_products
    where settlement_id = '9f9f9f9f-0000-0000-0000-0000000000f1' and title = 'Gift Sweatpants'),
  'paid 675.00', 'The piece the customer paid for is listed as before');

select * from finish();
rollback;
