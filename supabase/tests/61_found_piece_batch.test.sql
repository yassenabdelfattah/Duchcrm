-- ---------------------------------------------------------------------------
-- A found piece keeps the batch its stock count named.
--
-- What matters: after a second batch has arrived a piece is the second
-- batch's by its day; one a count found and named for the first batch is the
-- first batch's when it is sold; and once more pieces have left than were
-- found, they are the second batch's again.
-- ---------------------------------------------------------------------------

begin;
select plan(3);

insert into public.locations (id, name, type, is_default, is_active)
values ('8a8a8a8a-0000-0000-0000-000000000001', 'Found Shop', 'store', false, true);

insert into public.products (id, title)
values ('8a8a8a8a-0000-0000-0000-000000000002', 'Found Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000002', 'FJ-M', 'M', 500.00);

-- The second batch was said to start twelve days ago.
delete from public.factory_batches;
insert into public.factory_batches (number, starts_on)
values (2, (now() at time zone 'Africa/Cairo')::date - 12);

-- The first batch sixty days ago, the second ten days ago; and one of the
-- first found two days ago.
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, reference_type, note, created_at, idempotency_key)
values
  ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000001', 10, 'production_in', 'bulk_receive', null, now() - interval '60 days', 'found-batch-1:0'),
  ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000001', 10, 'production_in', 'bulk_receive', null, now() - interval '10 days', 'found-batch-2:0');

select is(
  public.piece_batch('8a8a8a8a-0000-0000-0000-00000000000a', (now() at time zone 'Africa/Cairo')::date),
  2, 'After the second batch has arrived, a piece is the second batch''s');

insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, reference_type, note, created_at, idempotency_key)
values
  ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000001', 1, 'adjustment', 'stock_count', 'Found in shop, batch 1', now() - interval '2 days', 'found-count:0');

-- Sold today.
select public.create_store_sale(
  p_location_id => '8a8a8a8a-0000-0000-0000-000000000001', p_payment_method => 'cash',
  p_items => '[{"variant_id":"8a8a8a8a-0000-0000-0000-00000000000a","quantity":1}]'::jsonb,
  p_idempotency_key => 'found-sale-one');

select is(
  public.piece_batch('8a8a8a8a-0000-0000-0000-00000000000a', (now() at time zone 'Africa/Cairo')::date),
  1, 'The found piece is the first batch''s when it is sold');

-- And another: one was found, two have left.
select public.create_store_sale(
  p_location_id => '8a8a8a8a-0000-0000-0000-000000000001', p_payment_method => 'cash',
  p_items => '[{"variant_id":"8a8a8a8a-0000-0000-0000-00000000000a","quantity":1}]'::jsonb,
  p_idempotency_key => 'found-sale-two');

select is(
  public.piece_batch('8a8a8a8a-0000-0000-0000-00000000000a', (now() at time zone 'Africa/Cairo')::date),
  2, 'Once more have left than were found, they are the second batch''s again');

select * from finish();
rollback;
