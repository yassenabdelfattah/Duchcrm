-- ---------------------------------------------------------------------------
-- A starting balance per size, and the gap: pieces nobody can account for.
--
-- What matters: saving a starting balance moves no stock; what the shelf
-- should hold follows the starting balance plus everything recorded since -
-- made, sold, came back, taken out - and not what was there before it; a
-- count that found pieces missing, or a starting balance under what the
-- system held, is the gap; the newest balance of a size is the one used; and
-- only whoever may adjust stock can save one. The factory is a reason for
-- taking stock out.
-- ---------------------------------------------------------------------------

begin;
select plan(8);

insert into auth.users (id, email, aud, role) values
  ('fcfcfcfc-0000-0000-0000-00000000000b', 'baseline-stock@test.local',   'authenticated', 'authenticated'),
  ('fcfcfcfc-0000-0000-0000-00000000000d', 'baseline-packing@test.local', 'authenticated', 'authenticated');

update public.staff set role = 'stock_manager', is_active = true where id = 'fcfcfcfc-0000-0000-0000-00000000000b';
update public.staff set role = 'packing',       is_active = true where id = 'fcfcfcfc-0000-0000-0000-00000000000d';

insert into public.locations (id, name, type, is_default, is_active)
values ('fcfcfcfc-0000-0000-0000-000000000001', 'Baseline Shop', 'store', false, true);

insert into public.products (id, title) values ('fcfcfcfc-0000-0000-0000-000000000002', 'Baseline Hoodie');
insert into public.variants (id, product_id, sku, price_egp) values
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000002', 'BASE-M', 1000),
  ('fcfcfcfc-0000-0000-0000-0000000000a2', 'fcfcfcfc-0000-0000-0000-000000000002', 'BASE-L', 1000);

-- Before the starting balance: ten made. They are not counted against it.
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, created_at) values
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000001', 10, 'production_in', '2026-11-01 10:00+02'),
  ('fcfcfcfc-0000-0000-0000-0000000000a2', 'fcfcfcfc-0000-0000-0000-000000000001',  4, 'production_in', '2026-11-01 10:00+02');

set local role authenticated;
set local request.jwt.claims = '{"sub":"fcfcfcfc-0000-0000-0000-00000000000d"}';

select throws_ok(
  $$ select public.set_stock_baselines('[{"variant_id":"fcfcfcfc-0000-0000-0000-0000000000a1","quantity":10}]'::jsonb) $$,
  '42501', null,
  'A packing user cannot set a starting balance'
);

select set_config('request.jwt.claims', '', true);
set local role authenticated;
set local request.jwt.claims = '{"sub":"fcfcfcfc-0000-0000-0000-00000000000b"}';

-- An earlier balance of M, then the one that counts: 10 of M, and 3 of L
-- where the system held 4 - one L was already missing.
select public.set_stock_baselines('[{"variant_id":"fcfcfcfc-0000-0000-0000-0000000000a1","quantity":99}]'::jsonb, '2026-11-02 00:00+02', 'old');
select is(
  public.set_stock_baselines(
    '[{"variant_id":"fcfcfcfc-0000-0000-0000-0000000000a1","quantity":10},
      {"variant_id":"fcfcfcfc-0000-0000-0000-0000000000a2","quantity":3}]'::jsonb,
    '2026-11-05 00:00+02', 'Count on the 5th'),
  2,
  'Two starting balances saved'
);

select is(
  (select sum(quantity)::int from public.stock_levels where location_id = 'fcfcfcfc-0000-0000-0000-000000000001'),
  14,
  'Saving starting balances moves no stock'
);

select throws_ok(
  $$ select public.set_stock_baselines('[{"variant_id":"fcfcfcfc-0000-0000-0000-0000000000a1","quantity":-1}]'::jsonb) $$,
  '22023', null,
  'A starting balance cannot be negative'
);

select set_config('request.jwt.claims', '', true);
reset role;

-- Since the 5th, for M: 6 made, 4 sold, 1 came back, 2 to the factory, 1 of
-- them back. Then a count found one fewer than the system held.
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, created_at) values
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000001',  6, 'production_in',    '2026-11-06 10:00+02'),
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000001', -3, 'online_order',     '2026-11-07 10:00+02'),
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000001', -1, 'store_sale',       '2026-11-07 11:00+02'),
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000001',  1, 'return',           '2026-11-08 10:00+02'),
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000001', -2, 'stock_out',        '2026-11-09 10:00+02'),
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000001',  1, 'stock_out_return', '2026-11-10 10:00+02'),
  ('fcfcfcfc-0000-0000-0000-0000000000a1', 'fcfcfcfc-0000-0000-0000-000000000001', -1, 'adjustment',       '2026-11-11 10:00+02');

set local role authenticated;
set local request.jwt.claims = '{"sub":"fcfcfcfc-0000-0000-0000-00000000000b"}';

select is(
  (select row(starting, made, sold, came_back, taken_out, counted)::text from public.v_stock_balance
    where variant_id = 'fcfcfcfc-0000-0000-0000-0000000000a1'),
  '(10,6,-4,1,-1,-1)',
  'M: the newest starting balance, and only what moved since it, by kind'
);

select is(
  (select row(expected, on_hand, gap)::text from public.v_stock_balance
    where variant_id = 'fcfcfcfc-0000-0000-0000-0000000000a1'),
  '(12,11,-1)',
  'M should hold 10 + 6 - 4 + 1 - 1 = 12; it holds 11; one piece is unaccounted for'
);

select is(
  (select row(expected, on_hand, gap)::text from public.v_stock_balance
    where variant_id = 'fcfcfcfc-0000-0000-0000-0000000000a2'),
  '(3,4,1)',
  'L: counted 3 where the system held 4 - the system has one more than the shelf'
);

select set_config('request.jwt.claims', '', true);
reset role;

select ok(
  'factory' = any (enum_range(null::public.stock_out_reason)::text[]),
  'The factory is a reason for taking stock out'
);

select * from finish();
rollback;
