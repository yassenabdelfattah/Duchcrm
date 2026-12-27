-- ---------------------------------------------------------------------------
-- Handing the money over to the accountant.
--
-- What matters: money that came in since handovers started is open until it
-- is on one; closing keeps the rows asked for, as they stand; a row is on one
-- handover only; undoing a handover opens its rows again; and an order's
-- pieces add up to what its goods brought in.
-- ---------------------------------------------------------------------------

begin;
select plan(11);

-- Handovers start well before these orders, whatever day the suite runs.
update public.handover_settings set starts_on = current_date - 30;

insert into public.locations (id, name, type, is_default, is_active)
values ('6e6e6e6e-0000-0000-0000-000000000001', 'Handover Shop', 'store', false, true);

insert into public.products (id, title)
values ('6e6e6e6e-0000-0000-0000-000000000002', 'Handover Jacket');

insert into public.variants (id, product_id, sku, size, price_egp)
values ('6e6e6e6e-0000-0000-0000-00000000000a', '6e6e6e6e-0000-0000-0000-000000000002', 'HJ-M', 'M', 500.00);

select public.record_stock_movements(
  '6e6e6e6e-0000-0000-0000-000000000001', 'production_in',
  '[{"variant_id":"6e6e6e6e-0000-0000-0000-00000000000a","quantity_delta":9}]'::jsonb
);

-- Two shop sales paid at the counter: two jackets with 100 off, and one jacket.
create temporary table t (k text primary key, id uuid) on commit drop;
insert into t values ('a', (public.create_store_sale(
  p_location_id => '6e6e6e6e-0000-0000-0000-000000000001', p_payment_method => 'cash',
  p_items => '[{"variant_id":"6e6e6e6e-0000-0000-0000-00000000000a","quantity":2}]'::jsonb,
  p_idempotency_key => 'handover-sale-a', p_discount_egp => 100)).id);
insert into t values ('b', (public.create_store_sale(
  p_location_id => '6e6e6e6e-0000-0000-0000-000000000001', p_payment_method => 'cash',
  p_items => '[{"variant_id":"6e6e6e6e-0000-0000-0000-00000000000a","quantity":1}]'::jsonb,
  p_idempotency_key => 'handover-sale-b')).id);

select is(
  (select count(*)::integer from public.v_handover_open where order_id in (select id from t)),
  2, 'Money that came in is open to hand over');

select is(
  (select row(quantity, total_egp)::text from public.v_order_products where order_id = (select id from t where k = 'a')),
  '(2,900.00)', 'An order''s pieces add up to what its goods brought in');

-- --- Closing ------------------------------------------------------------------

create temporary table h on commit drop as
select * from public.close_handover(
  jsonb_build_array(jsonb_build_object('source', 'shop', 'ref_id', (select id from t where k = 'a'))),
  'first bulk');

select is((select total_egp from h), 900.00, 'A handover keeps the total of what was asked for');
select is((select note from h), 'first bulk', 'and its note');

select is(
  (select row(source, amount_egp)::text from public.handover_items where handover_id = (select id from h)),
  '(shop,900.00)', 'with each row as it stood');

select is(
  (select array_agg(order_id) from public.v_handover_open where order_id in (select id from t)),
  array[(select id from t where k = 'b')], 'What was handed over is no longer open; the rest still is');

select throws_ok(
  $$ select public.close_handover(
       jsonb_build_array(jsonb_build_object('source', 'shop', 'ref_id', (select id from t where k = 'a')))) $$,
  '23514', null, 'A row is on one handover only');

select throws_ok(
  $$ select public.close_handover('[]'::jsonb) $$,
  '22023', null, 'An empty handover is not one');

select is(
  (select row(item_count, total_egp)::text from public.v_handovers where id = (select id from h)),
  '(1,900.00)', 'The list of handovers says how much each was');

-- --- Undoing ------------------------------------------------------------------

select public.delete_handover((select id from h));

select is(
  (select count(*)::integer from public.v_handover_open where order_id in (select id from t)),
  2, 'Undone, its rows are open again');

-- --- Before handovers started ---------------------------------------------------

-- A week ahead: well past today, whichever side of midnight Cairo is on.
update public.handover_settings set starts_on = current_date + 7;

select is(
  (select count(*)::integer from public.v_handover_open where order_id in (select id from t)),
  0, 'Money from before handovers started is not asked for');

select * from finish();
rollback;
