-- ---------------------------------------------------------------------------
-- Which factory batch a piece on a statement came from.
--
-- What matters: receipts close together are one batch, a handful of pieces
-- received on their own join the batch before, a piece belongs to the newest
-- batch that had arrived when it left the shelf, and the statement's product
-- list shows a row per batch.
-- ---------------------------------------------------------------------------

begin;
select plan(9);

insert into public.locations (id, name, type, is_default, is_active)
values ('b2b2b2b2-0000-0000-0000-000000000001', 'Batch Shop', 'store', false, true);

insert into public.products (id, title)
values ('b2b2b2b2-0000-0000-0000-000000000002', 'Batch Puffer');

insert into public.variants (id, product_id, sku, size, price_egp)
values
  ('b2b2b2b2-0000-0000-0000-00000000000a', 'b2b2b2b2-0000-0000-0000-000000000002', 'BP-M', 'M', 1500.00),
  ('b2b2b2b2-0000-0000-0000-00000000000b', 'b2b2b2b2-0000-0000-0000-000000000002', 'BP-L', 'L', 1500.00);

-- First batch 90 days ago, one piece on its own 60 days ago, the second
-- batch over two days 10 and 8 days ago (only L on the first of them).
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, created_at)
values
  ('b2b2b2b2-0000-0000-0000-00000000000a', 'b2b2b2b2-0000-0000-0000-000000000001', 20, 'production_in', now() - interval '90 days'),
  ('b2b2b2b2-0000-0000-0000-00000000000b', 'b2b2b2b2-0000-0000-0000-000000000001', 20, 'production_in', now() - interval '90 days'),
  ('b2b2b2b2-0000-0000-0000-00000000000a', 'b2b2b2b2-0000-0000-0000-000000000001', 1, 'production_in', now() - interval '60 days'),
  ('b2b2b2b2-0000-0000-0000-00000000000b', 'b2b2b2b2-0000-0000-0000-000000000001', 1, 'production_in', now() - interval '10 days'),
  ('b2b2b2b2-0000-0000-0000-00000000000a', 'b2b2b2b2-0000-0000-0000-000000000001', 5, 'production_in', now() - interval '8 days');

-- The second batch was said to start twelve days ago.
delete from public.factory_batches;
insert into public.factory_batches (number, starts_on)
values (2, (now() at time zone 'Africa/Cairo')::date - 12);

create or replace function pg_temp.batch_on(p_days_ago integer) returns integer language sql as $$
  select public.piece_batch('b2b2b2b2-0000-0000-0000-00000000000a',
                            (now() at time zone 'Africa/Cairo')::date - p_days_ago);
$$;

select is(pg_temp.batch_on(100), 0, 'Nothing had arrived 100 days ago');
-- The day after: ninety days back can be a different day in Cairo, across a change of clocks.
select is(pg_temp.batch_on(89), 1, 'The first batch, once it had arrived');
select is(pg_temp.batch_on(50), 1, 'A single piece on its own a month later joins the first batch');
select is(pg_temp.batch_on(9), 2, 'The second batch, once the product had received from it');
select is(
  public.piece_batch('b2b2b2b2-0000-0000-0000-00000000000b', (now() at time zone 'Africa/Cairo')::date - 9),
  2, 'and counts for every size of the product');

-- Sold today, after the second batch arrived.
create temporary table t on commit drop as
select (public.create_store_sale(
  p_location_id => 'b2b2b2b2-0000-0000-0000-000000000001',
  p_payment_method => 'cod',
  p_items => '[{"variant_id":"b2b2b2b2-0000-0000-0000-00000000000a","quantity":1}]'::jsonb,
  p_idempotency_key => 'statement-batch-new', p_channel => 'dm')).id as order_id;

select is(
  public.line_left_on((select id from public.order_line_items where order_id = (select order_id from t))),
  (now() at time zone 'Africa/Cairo')::date,
  'A line left the shelf the day the ledger took it off');

-- An L sold today too; an L that had left 30 days ago would be the first batch.
insert into t
select (public.create_store_sale(
  p_location_id => 'b2b2b2b2-0000-0000-0000-000000000001',
  p_payment_method => 'cod',
  p_items => '[{"variant_id":"b2b2b2b2-0000-0000-0000-00000000000b","quantity":1}]'::jsonb,
  p_idempotency_key => 'statement-batch-l', p_channel => 'dm')).id;
select is(
  public.piece_batch('b2b2b2b2-0000-0000-0000-00000000000b', (now() at time zone 'Africa/Cairo')::date - 30),
  1, 'A piece that left 30 days ago is from the first batch');

update public.orders set fulfillment_status = 'delivered' where id in (select order_id from t);
insert into public.courier_settlements (id, reference)
values ('b2b2b2b2-0000-0000-0000-0000000000f1', 'BATCH-STATEMENT');
insert into public.settlement_lines (settlement_id, order_id, tracking_number, outcome, collected_egp, fee_egp)
select 'b2b2b2b2-0000-0000-0000-0000000000f1', order_id, 'BATCH-' || row_number() over (), 'delivered', 1500, 70
  from t;

select is(
  (select string_agg(title || ' x' || quantity || ' batch ' || batch, ', ' order by batch)
     from public.v_settlement_products where settlement_id = 'b2b2b2b2-0000-0000-0000-0000000000f1'),
  'Batch Puffer x2 batch 2',
  'Both left the shelf after the second batch arrived, so both show as the second batch');

select has_column('public', 'v_settlement_products', 'batch', 'The statement''s products say their batch');

select * from finish();
rollback;
