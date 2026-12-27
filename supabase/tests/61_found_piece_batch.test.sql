-- ---------------------------------------------------------------------------
-- A found piece keeps the batch its stock count named.
--
-- What matters: after a second batch has arrived a piece is the second
-- batch's by its day; one a count found and named for the first batch is the
-- first batch's when it is sold, and the piece sold after it is not.
-- ---------------------------------------------------------------------------

begin;
select plan(3);

insert into public.locations (id, name, type, is_default, is_active)
values ('8a8a8a8a-0000-0000-0000-000000000001', 'Found Shop', 'store', false, true);

insert into public.products (id, title)
values ('8a8a8a8a-0000-0000-0000-000000000002', 'Found Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000002', 'FJ-M', 'M', 500.00);

-- The first batch sixty days ago, the second ten days ago.
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, reference_type, created_at, idempotency_key)
values
  ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000001', 10, 'production_in', 'bulk_receive', now() - interval '60 days', 'found-batch-1:0'),
  ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000001', 10, 'production_in', 'bulk_receive', now() - interval '10 days', 'found-batch-2:0');

select is(
  public.piece_batch('8a8a8a8a-0000-0000-0000-00000000000a', (now() at time zone 'Africa/Cairo')::date),
  2, 'After the second batch has arrived, a piece is the second batch''s');

-- One of the first batch found two days ago, and sold yesterday; another sold today.
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, reference_type, note, created_at, idempotency_key)
values
  ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000001', 1, 'adjustment', 'stock_count', 'Found in shop, batch 1', now() - interval '2 days', 'found-count:0');
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, reference_type, reference_id, created_at, idempotency_key)
values
  ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000001', -1, 'store_sale', 'order', gen_random_uuid()::text, now() - interval '1 day', 'found-sale-1:0'),
  ('8a8a8a8a-0000-0000-0000-00000000000a', '8a8a8a8a-0000-0000-0000-000000000001', -1, 'store_sale', 'order', gen_random_uuid()::text, now(), 'found-sale-2:0');

select is(
  public.piece_batch('8a8a8a8a-0000-0000-0000-00000000000a', ((now() - interval '1 day') at time zone 'Africa/Cairo')::date),
  1, 'The found piece is the first batch''s when it is sold');

select is(
  public.piece_batch('8a8a8a8a-0000-0000-0000-00000000000a', (now() at time zone 'Africa/Cairo')::date),
  2, 'and the piece sold after it is the second batch''s again');

select * from finish();
rollback;
