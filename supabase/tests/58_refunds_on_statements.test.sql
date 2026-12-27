-- ---------------------------------------------------------------------------
-- A refund paid out of a statement's money.
--
-- What matters: placing a return's refund on a statement marks it paid and
-- takes its pieces off that statement's products as a minus row worth the
-- refund; a refund is on one statement only; taking it off leaves it paid.
-- ---------------------------------------------------------------------------

begin;
select plan(9);

insert into public.locations (id, name, type, is_default, is_active)
values ('4d4d4d4d-0000-0000-0000-000000000001', 'Refund Shop', 'store', false, true);

insert into public.products (id, title)
values ('4d4d4d4d-0000-0000-0000-000000000002', 'Refund Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values ('4d4d4d4d-0000-0000-0000-00000000000a', '4d4d4d4d-0000-0000-0000-000000000002', 'RJ-M', 'M', 500.00);

select public.record_stock_movements(
  '4d4d4d4d-0000-0000-0000-000000000001', 'production_in',
  '[{"variant_id":"4d4d4d4d-0000-0000-0000-00000000000a","quantity_delta":5}]'::jsonb
);

-- Delivered and paid for; then sent back, checked in, and 500 owed to the customer.
create temporary table t on commit drop as
select (public.create_store_sale(
  p_location_id => '4d4d4d4d-0000-0000-0000-000000000001',
  p_payment_method => 'cod',
  p_items => '[{"variant_id":"4d4d4d4d-0000-0000-0000-00000000000a","quantity":1}]'::jsonb,
  p_idempotency_key => 'refund-on-statement', p_channel => 'dm')).id as order_id;

update public.orders set fulfillment_status = 'delivered', payment_status = 'paid'
 where id = (select order_id from t);

insert into public.returns (id, order_id, type, reason, status, value_egp, refund_egp, received_at)
select '4d4d4d4d-0000-0000-0000-0000000000c1', order_id, 'post_delivery', 'wrong_size', 'received', 500, 500, now()
  from t;

insert into public.return_lines (return_id, order_line_item_id, variant_id, sku, quantity_expected, quantity_received, quantity_resellable)
select '4d4d4d4d-0000-0000-0000-0000000000c1', li.id, li.variant_id, li.sku, 1, 1, 1
  from public.order_line_items li
 where li.order_id = (select order_id from t);

insert into public.courier_settlements (id, reference)
values
  ('4d4d4d4d-0000-0000-0000-0000000000f1', 'REFUND-STATEMENT'),
  ('4d4d4d4d-0000-0000-0000-0000000000f2', 'OTHER-STATEMENT');

select is(
  (select settlement_id from public.v_return_refunds
    where return_id = '4d4d4d4d-0000-0000-0000-0000000000c1'),
  null, 'A refund owed is on no statement to begin with');

-- --- Placing it ---------------------------------------------------------------

select public.pay_refund_from_statement(
  '4d4d4d4d-0000-0000-0000-0000000000f1', '4d4d4d4d-0000-0000-0000-0000000000c1');

select ok(
  (select refunded_at is not null and refunded_from_settlement_id = '4d4d4d4d-0000-0000-0000-0000000000f1'
     from public.returns where id = '4d4d4d4d-0000-0000-0000-0000000000c1'),
  'Placing it on a statement marks it paid, from that statement');

select is(
  (select row(title, quantity, total_egp)::text from public.v_settlement_products
    where settlement_id = '4d4d4d4d-0000-0000-0000-0000000000f1' and refunded_back),
  '("Refund Jacket",-1,-500.00)', 'Its piece is a minus row on the statement, worth the refund');

select ok(
  exists (select 1 from public.order_events
           where order_id = (select order_id from t) and event_type = 'return_refunded'
             and details ->> 'settlement_reference' = 'REFUND-STATEMENT'),
  'and the order''s history says which statement paid it');

select lives_ok(
  $$ select public.pay_refund_from_statement(
       '4d4d4d4d-0000-0000-0000-0000000000f1', '4d4d4d4d-0000-0000-0000-0000000000c1') $$,
  'Saying it twice is saying it once');

select throws_ok(
  $$ select public.pay_refund_from_statement(
       '4d4d4d4d-0000-0000-0000-0000000000f2', '4d4d4d4d-0000-0000-0000-0000000000c1') $$,
  '23514', null, 'A refund is on one statement only');

-- --- Taking it off -------------------------------------------------------------

select public.remove_refund_from_statement('4d4d4d4d-0000-0000-0000-0000000000c1');

select ok(
  (select refunded_at is not null and refunded_from_settlement_id is null
     from public.returns where id = '4d4d4d4d-0000-0000-0000-0000000000c1'),
  'Taken off the statement, the refund stays paid');

select is(
  (select count(*)::integer from public.v_settlement_products
    where settlement_id = '4d4d4d4d-0000-0000-0000-0000000000f1'),
  0, 'and its piece is off the statement''s products');

select lives_ok(
  $$ select public.pay_refund_from_statement(
       '4d4d4d4d-0000-0000-0000-0000000000f2', '4d4d4d4d-0000-0000-0000-0000000000c1') $$,
  'so it can go on another statement');

select * from finish();
rollback;
