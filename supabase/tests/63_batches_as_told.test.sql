-- ---------------------------------------------------------------------------
-- A batch starts when the owner says so.
--
-- What matters: a receipt long after the last is still of the batch that is
-- running, however quiet the weeks between; a product that has received
-- nothing from a batch is not of it; and the next batch starts on the day it
-- is said to.
-- ---------------------------------------------------------------------------

begin;
select plan(5);

insert into public.locations (id, name, type, is_default, is_active)
values ('ab12ab12-0000-0000-0000-000000000001', 'Told Shop', 'store', false, true);

insert into public.products (id, title)
values
  ('ab12ab12-0000-0000-0000-000000000002', 'Told Jacket'),
  ('ab12ab12-0000-0000-0000-000000000003', 'Old Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values
  ('ab12ab12-0000-0000-0000-00000000000a', 'ab12ab12-0000-0000-0000-000000000002', 'TJ-M', 'M', 500.00),
  ('ab12ab12-0000-0000-0000-00000000000b', 'ab12ab12-0000-0000-0000-000000000003', 'OJ-M', 'M', 500.00);

-- The second batch was said to start eighty days ago.
delete from public.factory_batches;
insert into public.factory_batches (number, starts_on)
values (2, (now() at time zone 'Africa/Cairo')::date - 80);

-- Told Jacket: the first batch 120 days ago, then 75 and 20 days ago - eight
-- quiet weeks between the last two. Old Jacket: only 120 days ago.
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, created_at)
values
  ('ab12ab12-0000-0000-0000-00000000000a', 'ab12ab12-0000-0000-0000-000000000001', 10, 'production_in', now() - interval '120 days'),
  ('ab12ab12-0000-0000-0000-00000000000a', 'ab12ab12-0000-0000-0000-000000000001', 10, 'production_in', now() - interval '75 days'),
  ('ab12ab12-0000-0000-0000-00000000000a', 'ab12ab12-0000-0000-0000-000000000001', 10, 'production_in', now() - interval '20 days'),
  ('ab12ab12-0000-0000-0000-00000000000b', 'ab12ab12-0000-0000-0000-000000000001', 10, 'production_in', now() - interval '120 days');

create or replace function pg_temp.batch_of(p_variant text, p_days_ago integer) returns integer language sql as $$
  select public.piece_batch(('ab12ab12-0000-0000-0000-00000000000' || p_variant)::uuid,
                            (now() at time zone 'Africa/Cairo')::date - p_days_ago);
$$;

select is(pg_temp.batch_of('a', 100), 1, 'Before the second batch''s day, a piece is the first batch''s');
select is(pg_temp.batch_of('a', 70), 2, 'From its day, once the product has received from it, the second''s');
select is(pg_temp.batch_of('a', 0), 2, 'A receipt after eight quiet weeks is still the second batch, not a third');
select is(pg_temp.batch_of('b', 0), 1, 'A product that received nothing from the second batch is still the first''s');

-- The third batch is said to start thirty days ago.
insert into public.factory_batches (number, starts_on)
values (3, (now() at time zone 'Africa/Cairo')::date - 30);

select is(pg_temp.batch_of('a', 0), 3, 'The next batch starts on the day it is said to');

select * from finish();
rollback;
