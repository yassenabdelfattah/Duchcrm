-- ---------------------------------------------------------------------------
-- An exchanged piece counted once, and a second exchange keeping its credit.
--
-- What matters: a replacement exchanged again is credited what was paid for
-- its piece across the chain, not nothing; and a statement lists the piece an
-- exchange brought back as a minus row worth the credit it gave, so the
-- customer's pieces add up to what they hold.
-- ---------------------------------------------------------------------------

begin;
select plan(6);

insert into public.locations (id, name, type, is_default, is_active)
values ('c6c6c6c6-0000-0000-0000-000000000001', 'Chain Shop', 'store', false, true);

insert into public.products (id, title)
values ('c6c6c6c6-0000-0000-0000-000000000002', 'Chain Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values
  ('c6c6c6c6-0000-0000-0000-00000000000a', 'c6c6c6c6-0000-0000-0000-000000000002', 'CJ-M',  'M',  1500.00),
  ('c6c6c6c6-0000-0000-0000-00000000000b', 'c6c6c6c6-0000-0000-0000-000000000002', 'CJ-L',  'L',  1500.00),
  ('c6c6c6c6-0000-0000-0000-00000000000c', 'c6c6c6c6-0000-0000-0000-000000000002', 'CJ-XL', 'XL', 1500.00);

select public.record_stock_movements(
  'c6c6c6c6-0000-0000-0000-000000000001', 'production_in',
  '[{"variant_id":"c6c6c6c6-0000-0000-0000-00000000000a","quantity_delta":10},
    {"variant_id":"c6c6c6c6-0000-0000-0000-00000000000b","quantity_delta":10},
    {"variant_id":"c6c6c6c6-0000-0000-0000-00000000000c","quantity_delta":10}]'::jsonb
);

create or replace function pg_temp.delivered_order(p_key text, p_items jsonb)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  v_id := (public.create_store_sale(
    p_location_id => 'c6c6c6c6-0000-0000-0000-000000000001',
    p_payment_method => 'cod',
    p_items => p_items, p_idempotency_key => p_key,
    p_channel => 'dm', p_shipping_egp => 70)).id;
  update public.orders set fulfillment_status = 'delivered' where id = v_id;
  return v_id;
end;
$$;

create or replace function pg_temp.line_of(p_order uuid, p_sku text) returns uuid language sql as $$
  select id from public.order_line_items where order_id = p_order and sku = p_sku;
$$;

create or replace function pg_temp.swap(p_order uuid, p_back text, p_items jsonb, p_key text)
returns jsonb language sql as $$
  select public.create_exchange(
    p_order_id          => p_order,
    p_return_lines      => jsonb_build_array(jsonb_build_object(
                             'order_line_item_id', pg_temp.line_of(p_order, p_back), 'quantity', 1)),
    p_replacement_items => p_items,
    p_reason            => 'wrong_size',
    p_in_store          => false,
    p_shipping_egp      => 70,
    p_idempotency_key   => p_key);
$$;

create temporary table t (k text primary key, v jsonb) on commit drop;

-- --- A replacement exchanged again: XL, then L, then M -------------------------

insert into t values ('a', to_jsonb(pg_temp.delivered_order('chain-order-a',
  '[{"variant_id":"c6c6c6c6-0000-0000-0000-00000000000c","quantity":1}]'::jsonb)));

insert into t values ('b', pg_temp.swap((select (v #>> '{}')::uuid from t where k = 'a'), 'CJ-XL',
  '[{"variant_id":"c6c6c6c6-0000-0000-0000-00000000000b","quantity":1}]'::jsonb, 'chain-swap-b'));

select is((select (v ->> 'amount_due_egp')::numeric from t where k = 'b'), 70.00,
  'The first exchange costs the customer the courier fee');

update public.orders set fulfillment_status = 'delivered'
 where id = (select (v ->> 'replacement_order_id')::uuid from t where k = 'b');

insert into t values ('c', pg_temp.swap((select (v ->> 'replacement_order_id')::uuid from t where k = 'b'), 'CJ-L',
  '[{"variant_id":"c6c6c6c6-0000-0000-0000-00000000000a","quantity":1}]'::jsonb, 'chain-swap-c'));

select is((select (v ->> 'credit_egp')::numeric from t where k = 'c'), 1500.00,
  'A replacement exchanged again is credited what was paid for its piece');
select is((select (v ->> 'amount_due_egp')::numeric from t where k = 'c'), 70.00,
  'so the second exchange costs the courier fee too, not the jacket again');

-- --- On a statement: an M sent back for an L, and an XL bought with it ---------

insert into t values ('d', to_jsonb(pg_temp.delivered_order('chain-order-d',
  '[{"variant_id":"c6c6c6c6-0000-0000-0000-00000000000a","quantity":1}]'::jsonb)));

insert into t values ('e', pg_temp.swap((select (v #>> '{}')::uuid from t where k = 'd'), 'CJ-M',
  '[{"variant_id":"c6c6c6c6-0000-0000-0000-00000000000b","quantity":1},
    {"variant_id":"c6c6c6c6-0000-0000-0000-00000000000c","quantity":1}]'::jsonb, 'chain-swap-e'));

update public.orders set fulfillment_status = 'delivered'
 where id = (select (v ->> 'replacement_order_id')::uuid from t where k = 'e');

insert into public.courier_settlements (id, reference)
values ('c6c6c6c6-0000-0000-0000-0000000000f1', 'CHAIN-STATEMENT');
insert into public.settlement_lines (settlement_id, order_id, tracking_number, outcome, collected_egp, fee_egp)
select 'c6c6c6c6-0000-0000-0000-0000000000f1', (v ->> 'replacement_order_id')::uuid, 'CHAIN-1', 'delivered', 1570, 70
  from t where k = 'e';

select is(
  (select row(quantity, total_egp)::text from public.v_settlement_products
    where settlement_id = 'c6c6c6c6-0000-0000-0000-0000000000f1' and not exchanged_back),
  '(2,3000.00)', 'The replacement''s pieces are listed as before');
select is(
  (select row(title, quantity, total_egp)::text from public.v_settlement_products
    where settlement_id = 'c6c6c6c6-0000-0000-0000-0000000000f1' and exchanged_back),
  '("Chain Jacket",-1,-1500.00)', 'The piece sent back is a minus row worth its credit');
select is(
  (select sum(quantity)::integer from public.v_settlement_products
    where settlement_id = 'c6c6c6c6-0000-0000-0000-0000000000f1'),
  1, 'so the statement adds one piece to the one the customer already had');

select * from finish();
rollback;
