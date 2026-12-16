-- ---------------------------------------------------------------------------
-- Offers: each order's gift, read from Shopify or added by hand, against the
-- offer's budget.
--
-- What matters: a discount in Shopify titled as the offer - automatic, or
-- typed by hand in any case and spread over the order - is that order's
-- gift, worth what it took off; the gift piece is known when one line
-- carries it; a discount with another title is not, and is added by hand; an
-- order from before the offer is not its gift; Shopify taking the discount
-- away takes the gift away; a cancelled order gives its gift's value back;
-- the budget says what is used and left; a gift from Shopify is not removed
-- by hand; and only who may manage products sets up an offer.
-- ---------------------------------------------------------------------------

begin;
select plan(11);

insert into public.locations (id, name, type, is_active)
values ('abababab-0000-0000-0000-000000000001', 'Offer Shop', 'store', true);

insert into auth.users (id, email, aud, role) values
  ('abababab-0000-0000-0000-00000000000a', 'offer-stock@test.local',   'authenticated', 'authenticated'),
  ('abababab-0000-0000-0000-00000000000b', 'offer-packing@test.local', 'authenticated', 'authenticated');
update public.staff set role = 'stock_manager', is_active = true where id = 'abababab-0000-0000-0000-00000000000a';
update public.staff set role = 'packing',       is_active = true where id = 'abababab-0000-0000-0000-00000000000b';

-- Five website orders: 1 automatic gift, 2 typed by hand and spread, 3 a
-- discount with another title, 4 cancelled, 5 placed before the offer.
insert into public.orders (
  id, order_number, channel, fulfillment_status, payment_status, cancelled_at,
  location_id, payment_method, subtotal_egp, shipping_egp, total_egp, shopify_order_id, created_at
)
select ('abababab-0000-0000-0000-0000000000a' || n)::uuid, 'OFFER-' || n, 'online',
       (case when n = 4 then 'cancelled' else 'in_transit' end)::public.fulfillment_status, 'pending',
       case when n = 4 then now() end,
       'abababab-0000-0000-0000-000000000001', 'cod', 2700, 70, 2000, 990000 + n,
       case when n = 5 then '2026-11-20 12:00+02'::timestamptz else '2026-12-10 12:00+02'::timestamptz end
  from generate_series(1, 5) n;

insert into public.order_line_items (order_id, sku, title, quantity, unit_price_egp, total_egp)
select ('abababab-0000-0000-0000-0000000000a' || n)::uuid, sku, title, 1, price, price
  from generate_series(1, 5) n,
       (values ('PUF-L', 'Grey Puffer Jacket', 2000), ('BSB-M', 'Brown Baseball Leather Jacket', 700)) l(sku, title, price);

-- What Shopify sent, as it sends it.
create function pg_temp.sent(p_n int, p_title text, p_type text, p_spread boolean, p_webhook text)
returns void language sql as $$
  insert into public.webhook_events (shopify_webhook_id, topic, payload, status)
  values (p_webhook, 'orders/updated', jsonb_build_object(
    'id', 990000 + p_n,
    'name', 'OFFER-' || p_n,
    -- Shopify's own clock: each copy newer than the one before.
    'updated_at', clock_timestamp(),
    'discount_applications', case when p_title is null then '[]'::jsonb
                                  else jsonb_build_array(jsonb_build_object('title', p_title, 'type', p_type)) end,
    'line_items', jsonb_build_array(
      jsonb_build_object('sku', 'PUF-L', 'title', 'Grey Puffer Jacket', 'price', '2000.00', 'quantity', 1,
        'discount_allocations', case when p_title is not null and p_spread
          then jsonb_build_array(jsonb_build_object('amount', '518.52', 'discount_application_index', 0)) else '[]'::jsonb end),
      jsonb_build_object('sku', 'BSB-M', 'title', 'Brown Baseball Leather Jacket', 'price', '700.00', 'quantity', 1,
        'discount_allocations', case when p_title is null then '[]'::jsonb
          when p_spread then jsonb_build_array(jsonb_build_object('amount', '181.48', 'discount_application_index', 0))
          else jsonb_build_array(jsonb_build_object('amount', '700.00', 'discount_application_index', 0)) end))),
    'processed');
$$;

-- The offer, set up by whoever manages products; a packer cannot.
set local role authenticated;
set local request.jwt.claims = '{"sub":"abababab-0000-0000-0000-00000000000b"}';
select throws_ok(
  $$ select public.save_offer(null, 'Winter Offer', 'WINTER OFFER', 10000, '2026-12-01') $$,
  '42501', null,
  'A packer cannot set up an offer'
);
select set_config('request.jwt.claims', '', true);
set local role authenticated;
set local request.jwt.claims = '{"sub":"abababab-0000-0000-0000-00000000000a"}';
create temporary table the_offer on commit drop as
  select (public.save_offer(null, 'Winter Offer', 'WINTER OFFER', 10000, '2026-12-01')).id;
select set_config('request.jwt.claims', '', true);
reset role;

select pg_temp.sent(1, 'WINTER OFFER', 'automatic', false, 'offer-wh-1');
select pg_temp.sent(2, 'winter offer ', 'manual', true, 'offer-wh-2');
select pg_temp.sent(3, 'Custom discount', 'manual', true, 'offer-wh-3');
select pg_temp.sent(4, 'WINTER OFFER', 'automatic', false, 'offer-wh-4');
select pg_temp.sent(5, 'WINTER OFFER', 'automatic', false, 'offer-wh-5');

select is(
  (select row(value_egp, source, gift_title)::text from public.v_offer_gifts where order_number = 'OFFER-1'),
  '(700.00,shopify,"Brown Baseball Leather Jacket")',
  'An automatic discount titled as the offer is the gift, and its piece is known'
);

select is(
  (select row(value_egp, gift_title is null)::text from public.v_offer_gifts where order_number = 'OFFER-2'),
  '(700.00,t)',
  'A discount typed by hand under the offer''s title, spread over the order, is the gift too'
);

select is(
  (select count(*)::int from public.order_offer_gifts g join public.orders o on o.id = g.order_id
    where o.order_number in ('OFFER-3', 'OFFER-5')),
  0,
  'A discount with another title, and an order from before the offer, are not its gift'
);

-- OFFER-3's gift added by hand, by whoever edits orders.
set local role authenticated;
set local request.jwt.claims = '{"sub":"abababab-0000-0000-0000-00000000000a"}';
select is(
  (public.add_offer_gift('abababab-0000-0000-0000-0000000000a3', (select id from the_offer), 700,
     'Brown Baseball Leather Jacket', 'custom discount in Shopify')).source,
  'manual',
  'A gift given another way is added by hand'
);
select set_config('request.jwt.claims', '', true);
reset role;

select is(
  (select order_line_item_id is not null from public.order_offer_gifts g join public.orders o on o.id = g.order_id
    where o.order_number = 'OFFER-3'),
  true,
  'Named, the piece added by hand is found on the order'
);

select is(
  (select state from public.v_offer_gifts where order_number = 'OFFER-4'),
  'cancelled',
  'A cancelled order''s gift does not count'
);

-- Shopify sends OFFER-1 again, its discount taken away.
select pg_temp.sent(1, null, null, false, 'offer-wh-1b');
select is(
  (select count(*)::int from public.v_offer_gifts where order_number = 'OFFER-1'),
  0,
  'The discount taken away in Shopify takes the gift away'
);

select is(
  (select row(used_egp, left_egp, gifts, gifts_back)::text from public.v_offer_budget where offer_id = (select id from the_offer)),
  '(1400.00,8600.00,2,1)',
  'The budget: 700 + 700 used, 8,600 left, two gifts out and one given back'
);

set local role authenticated;
set local request.jwt.claims = '{"sub":"abababab-0000-0000-0000-00000000000a"}';
select throws_ok(
  format('select public.remove_offer_gift(%L)',
         (select g.id from public.order_offer_gifts g join public.orders o on o.id = g.order_id where o.order_number = 'OFFER-2')),
  '23514', null,
  'A gift read from Shopify is not removed by hand'
);

select lives_ok(
  format('select public.remove_offer_gift(%L)',
         (select g.id from public.order_offer_gifts g join public.orders o on o.id = g.order_id where o.order_number = 'OFFER-3')),
  'A gift added by hand is removed by hand'
);

select * from finish();
rollback;
