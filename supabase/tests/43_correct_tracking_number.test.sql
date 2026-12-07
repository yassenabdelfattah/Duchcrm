-- ---------------------------------------------------------------------------
-- A shipment number can be corrected after the parcel has left.
--
-- What matters: the number on an order out with Accurate can be put right by
-- whoever ships orders; the change is in the order's history, old and new,
-- with who made it; a number another parcel carries is refused; our own
-- driver's delivery has no number to change; an empty number is refused; and
-- the same number again changes nothing.
-- ---------------------------------------------------------------------------

begin;
select plan(7);

insert into public.locations (id, name, type, is_active)
values ('a9a9a9a9-0000-0000-0000-000000000001', 'Tracking Shop', 'store', true);

insert into auth.users (id, email, aud, role) values
  ('a9a9a9a9-0000-0000-0000-00000000000a', 'tracking-packing@test.local', 'authenticated', 'authenticated');
update public.staff set role = 'packing', is_active = true
 where id = 'a9a9a9a9-0000-0000-0000-00000000000a';

-- 1 and 2 out with Accurate; 3 out with our own driver.
insert into public.orders (
  id, order_number, channel, fulfillment_status, payment_status,
  location_id, payment_method, subtotal_egp, shipping_egp, total_egp
)
select ('a9a9a9a9-0000-0000-0000-0000000000a' || n)::uuid, 'TRACK-' || n, 'online', 'in_transit', 'pending',
       'a9a9a9a9-0000-0000-0000-000000000001', 'cod', 1000, 70, 1000
  from generate_series(1, 3) n;

insert into public.shipments (order_id, courier, tracking_number, direction, status, cod_amount_egp, handed_over_at)
select ('a9a9a9a9-0000-0000-0000-0000000000a' || n)::uuid,
       case when n = 3 then 'own' else 'accurate' end,
       case when n = 3 then null else 'ACC-TRK-' || n end,
       'outbound', 'in_transit', 1070, now() - interval '2 days'
  from generate_series(1, 3) n;

set local role authenticated;
set local request.jwt.claims = '{"sub":"a9a9a9a9-0000-0000-0000-00000000000a"}';

select is(
  (public.correct_tracking_number('a9a9a9a9-0000-0000-0000-0000000000a1', '  ACC-TRK-1X ')).tracking_number,
  'ACC-TRK-1X',
  'A packer corrects the number on a parcel already with Accurate'
);

select is(
  (select row(details ->> 'from', details ->> 'to', staff_id::text)::text from public.order_events
    where order_id = 'a9a9a9a9-0000-0000-0000-0000000000a1' and event_type = 'tracking_corrected'),
  '(ACC-TRK-1,ACC-TRK-1X,a9a9a9a9-0000-0000-0000-00000000000a)',
  'The history says the old number, the new one, and who changed it'
);

select throws_ok(
  $$ select public.correct_tracking_number('a9a9a9a9-0000-0000-0000-0000000000a2', 'ACC-TRK-1X') $$,
  '23505', null,
  'A number another parcel carries is refused'
);

select throws_ok(
  $$ select public.correct_tracking_number('a9a9a9a9-0000-0000-0000-0000000000a3', 'ACC-TRK-3') $$,
  '23514', null,
  'Our own driver''s delivery has no number to change'
);

select throws_ok(
  $$ select public.correct_tracking_number('a9a9a9a9-0000-0000-0000-0000000000a2', '   ') $$,
  '22023', null,
  'An empty number is refused'
);

select public.correct_tracking_number('a9a9a9a9-0000-0000-0000-0000000000a1', 'ACC-TRK-1X');
select is(
  (select count(*)::int from public.order_events
    where order_id = 'a9a9a9a9-0000-0000-0000-0000000000a1' and event_type = 'tracking_corrected'),
  1,
  'The same number again changes nothing'
);

select is(
  (select tracking_number from public.shipments where order_id = 'a9a9a9a9-0000-0000-0000-0000000000a2'),
  'ACC-TRK-2',
  'The other parcel keeps its number'
);

select * from finish();
rollback;
