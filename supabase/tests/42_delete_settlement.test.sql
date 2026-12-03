-- ---------------------------------------------------------------------------
-- A statement can be deleted while it is open.
--
-- What matters: a reviewed statement is not deleted until it is reopened;
-- deleting one takes back every payment its review made - the orders it
-- marked paid are unpaid again - and leaves alone an order paid some other
-- way; its lines go with it; and only whoever manages statements can do it.
-- ---------------------------------------------------------------------------

begin;
select plan(7);

insert into public.locations (id, name, type, is_active)
values ('a8a8a8a8-0000-0000-0000-000000000001', 'Delete Statement Shop', 'store', true);

insert into auth.users (id, email, aud, role) values
  ('a8a8a8a8-0000-0000-0000-00000000000a', 'delete-stmt-sales@test.local', 'authenticated', 'authenticated');
update public.staff set role = 'sales', is_active = true
 where id = 'a8a8a8a8-0000-0000-0000-00000000000a';

-- Three delivered parcels of 1000 and 70 shipping; the third already paid.
insert into public.orders (
  id, order_number, channel, fulfillment_status, payment_status,
  location_id, payment_method, subtotal_egp, shipping_egp, total_egp
)
select ('a8a8a8a8-0000-0000-0000-0000000000a' || n)::uuid, 'DELSTMT-' || n, 'online', 'delivered',
       (case when n = 3 then 'paid' else 'pending' end)::public.payment_status,
       'a8a8a8a8-0000-0000-0000-000000000001', 'cod', 1000, 70, 1000
  from generate_series(1, 3) n;

insert into public.shipments (order_id, courier, tracking_number, direction, status, cod_amount_egp, handed_over_at)
select ('a8a8a8a8-0000-0000-0000-0000000000a' || n)::uuid, 'accurate', 'ACC-DEL-' || n, 'outbound', 'delivered', 1070,
       now() - interval '3 days'
  from generate_series(1, 3) n;

insert into public.courier_settlements (id, reference, statement_date, received_at, net_received_egp) values
  ('a8a8a8a8-0000-0000-0000-0000000000f1', 'ACC-DEL-STMT', current_date, current_date, 3000.00),
  ('a8a8a8a8-0000-0000-0000-0000000000f2', 'ACC-DEL-DRAFT', current_date, current_date, null);

select public.add_settlement_line('a8a8a8a8-0000-0000-0000-0000000000f1', 'ACC-DEL-' || n, 'delivered')
  from generate_series(1, 3) n;

select is(
  (public.review_settlement('a8a8a8a8-0000-0000-0000-0000000000f1') ->> 'orders_marked_paid')::int,
  2,
  'Reviewed: the two unpaid deliveries are paid'
);

select throws_ok(
  $$ select public.delete_settlement('a8a8a8a8-0000-0000-0000-0000000000f1') $$,
  '23514', null,
  'A reviewed statement is not deleted'
);

-- Whoever does not manage statements cannot delete one, even an open one.
set local role authenticated;
set local request.jwt.claims = '{"sub":"a8a8a8a8-0000-0000-0000-00000000000a"}';

select throws_ok(
  $$ select public.delete_settlement('a8a8a8a8-0000-0000-0000-0000000000f2') $$,
  '42501', null,
  'A sales user cannot delete a statement'
);

select set_config('request.jwt.claims', '', true);
reset role;

select public.reopen_settlement('a8a8a8a8-0000-0000-0000-0000000000f1');
select public.delete_settlement('a8a8a8a8-0000-0000-0000-0000000000f1');

select is(
  (select count(*)::int from public.courier_settlements where id = 'a8a8a8a8-0000-0000-0000-0000000000f1'),
  0,
  'Reopened, it is deleted'
);

select is(
  (select count(*)::int from public.settlement_lines where settlement_id = 'a8a8a8a8-0000-0000-0000-0000000000f1'),
  0,
  'Its lines went with it'
);

select is(
  (select array_agg(payment_status::text order by order_number) from public.orders where order_number like 'DELSTMT-%'),
  array['pending', 'pending', 'paid'],
  'The two it paid wait for their money again; the one paid another way stays paid'
);

select is(
  (select count(*)::int from public.courier_settlements where id = 'a8a8a8a8-0000-0000-0000-0000000000f2'),
  1,
  'The other statement is untouched'
);

select * from finish();
rollback;
