-- ---------------------------------------------------------------------------
-- A starting balance can be corrected or taken away.
--
-- What matters: the black puffer jacket's case - a right count saved as of
-- the wrong moment - is fixed by moving its date, after which the sales
-- count against it; a number changes the size's balance in place; a size
-- left empty no longer has one; a date left out keeps each size's own; no
-- stock moves; and only whoever may adjust stock can do it.
-- ---------------------------------------------------------------------------

begin;
select plan(9);

insert into auth.users (id, email, aud, role) values
  ('fdfdfdfd-0000-0000-0000-00000000000b', 'edit-balance-stock@test.local',   'authenticated', 'authenticated'),
  ('fdfdfdfd-0000-0000-0000-00000000000d', 'edit-balance-packing@test.local', 'authenticated', 'authenticated');

update public.staff set role = 'stock_manager', is_active = true where id = 'fdfdfdfd-0000-0000-0000-00000000000b';
update public.staff set role = 'packing',       is_active = true where id = 'fdfdfdfd-0000-0000-0000-00000000000d';

insert into public.locations (id, name, type, is_default, is_active)
values ('fdfdfdfd-0000-0000-0000-000000000001', 'Edit Balance Shop', 'store', false, true);

insert into public.products (id, title) values ('fdfdfdfd-0000-0000-0000-000000000002', 'Edit Puffer');
insert into public.variants (id, product_id, sku, price_egp) values
  ('fdfdfdfd-0000-0000-0000-0000000000a1', 'fdfdfdfd-0000-0000-0000-000000000002', 'EPUF-M', 3000),
  ('fdfdfdfd-0000-0000-0000-0000000000a2', 'fdfdfdfd-0000-0000-0000-000000000002', 'EPUF-L', 3000);

-- Thirteen M arrived on the 27th; eleven sold since. Two L arrived.
insert into public.stock_movements (variant_id, location_id, quantity_delta, reason, created_at) values
  ('fdfdfdfd-0000-0000-0000-0000000000a1', 'fdfdfdfd-0000-0000-0000-000000000001',  13, 'production_in', '2026-09-27 12:00+02'),
  ('fdfdfdfd-0000-0000-0000-0000000000a1', 'fdfdfdfd-0000-0000-0000-000000000001', -11, 'online_order',  '2026-10-10 12:00+02'),
  ('fdfdfdfd-0000-0000-0000-0000000000a2', 'fdfdfdfd-0000-0000-0000-000000000001',   2, 'production_in', '2026-09-27 12:00+02');

set local role authenticated;
set local request.jwt.claims = '{"sub":"fdfdfdfd-0000-0000-0000-00000000000b"}';

-- Typed in today, with no date: "13 of M right now", when there are 2.
select public.set_stock_baselines(
  '[{"variant_id":"fdfdfdfd-0000-0000-0000-0000000000a1","quantity":13},
    {"variant_id":"fdfdfdfd-0000-0000-0000-0000000000a2","quantity":2}]'::jsonb, null, 'typed today');

select is(
  (select gap from public.v_stock_balance where variant_id = 'fdfdfdfd-0000-0000-0000-0000000000a1'),
  -11,
  'Dated now, the sales are not counted and eleven look missing'
);

select set_config('request.jwt.claims', '', true);
set local role authenticated;
set local request.jwt.claims = '{"sub":"fdfdfdfd-0000-0000-0000-00000000000d"}';

select throws_ok(
  $$ select public.edit_stock_baselines('[{"variant_id":"fdfdfdfd-0000-0000-0000-0000000000a1","quantity":13}]'::jsonb) $$,
  '42501', null,
  'A packing user cannot change a starting balance'
);

select set_config('request.jwt.claims', '', true);
set local role authenticated;
set local request.jwt.claims = '{"sub":"fdfdfdfd-0000-0000-0000-00000000000b"}';

-- Moved to the day after they arrived: the eleven sold now count against it.
select is(
  public.edit_stock_baselines(
    '[{"variant_id":"fdfdfdfd-0000-0000-0000-0000000000a1","quantity":13}]'::jsonb,
    '2026-09-28 00:00+02', ''),
  1,
  'One size corrected'
);

select is(
  (select row(starting, sold, expected, on_hand, gap, note)::text from public.v_stock_balance
    where variant_id = 'fdfdfdfd-0000-0000-0000-0000000000a1'),
  '(13,-11,2,2,0,)',
  'Dated after they arrived, M adds up: 13 - 11 = 2 on the shelf, nothing missing; the note was cleared'
);

select is(
  (select count(*)::int from public.stock_baselines where variant_id = 'fdfdfdfd-0000-0000-0000-0000000000a1'),
  1,
  'Changed in place, not added beside'
);

-- A second balance typed for M later, then the first moved back in time:
-- the edit holds; the replaced one cannot come back on top.
select public.set_stock_baselines('[{"variant_id":"fdfdfdfd-0000-0000-0000-0000000000a1","quantity":40}]'::jsonb, '2026-10-01 00:00+02');
select public.edit_stock_baselines('[{"variant_id":"fdfdfdfd-0000-0000-0000-0000000000a1","quantity":13}]'::jsonb, '2026-09-28 00:00+02');
select is(
  (select row(starting, gap)::text from public.v_stock_balance where variant_id = 'fdfdfdfd-0000-0000-0000-0000000000a1'),
  '(13,0)',
  'An edit leaves one balance for the size, even moved back before another'
);

-- No date: L keeps its own; a new number only.
select public.edit_stock_baselines('[{"variant_id":"fdfdfdfd-0000-0000-0000-0000000000a2","quantity":3}]'::jsonb);
select is(
  (select row(starting, note)::text from public.v_stock_balance where variant_id = 'fdfdfdfd-0000-0000-0000-0000000000a2'),
  '(3,"typed today")',
  'A date and a note left out are kept'
);

-- Emptied: L no longer has a balance.
select public.edit_stock_baselines('[{"variant_id":"fdfdfdfd-0000-0000-0000-0000000000a2","quantity":null}]'::jsonb);
select is(
  (select count(*)::int from public.stock_baselines where variant_id = 'fdfdfdfd-0000-0000-0000-0000000000a2'),
  0,
  'A size left empty has no starting balance any more'
);

select is(
  (select sum(quantity)::int from public.stock_levels where location_id = 'fdfdfdfd-0000-0000-0000-000000000001'),
  4,
  'Correcting and removing balances moved no stock'
);

select * from finish();
rollback;
