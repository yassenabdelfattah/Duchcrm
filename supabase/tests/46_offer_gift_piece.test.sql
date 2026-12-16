-- ---------------------------------------------------------------------------
-- An offer gift's piece can be named by hand, and keeps the name.
--
-- What matters: a gift spread over the whole order (#1706) names no piece;
-- naming one by hand sticks when Shopify sends the order again, while the
-- value still follows Shopify; a piece from another order is refused;
-- Shopify taking the discount away still takes the gift away; and only who
-- may edit orders names a piece.
-- ---------------------------------------------------------------------------

begin;
select plan(6);

insert into public.locations (id, name, type, is_active)
values ('acacacac-0000-0000-0000-000000000001', 'Piece Shop', 'store', true);

insert into auth.users (id, email, aud, role) values
  ('acacacac-0000-0000-0000-00000000000a', 'piece-sales@test.local',   'authenticated', 'authenticated'),
  ('acacacac-0000-0000-0000-00000000000b', 'piece-packing@test.local', 'authenticated', 'authenticated');
update public.staff set role = 'sales',   is_active = true where id = 'acacacac-0000-0000-0000-00000000000a';
update public.staff set role = 'packing', is_active = true where id = 'acacacac-0000-0000-0000-00000000000b';

insert into public.orders (
  id, order_number, channel, fulfillment_status, payment_status,
  location_id, payment_method, subtotal_egp, shipping_egp, total_egp, shopify_order_id, created_at
)
select ('acacacac-0000-0000-0000-0000000000a' || n)::uuid, 'PIECE-' || n, 'online', 'in_transit', 'pending',
       'acacacac-0000-0000-0000-000000000001', 'cod', 2700, 70, 2000, 980000 + n, '2026-12-10 12:00+02'
  from generate_series(1, 2) n;

insert into public.order_line_items (id, order_id, sku, title, quantity, unit_price_egp, total_egp) values
  ('acacacac-0000-0000-0000-0000000000b1', 'acacacac-0000-0000-0000-0000000000a1', 'PUF-L', 'Brown Puffer Jacket', 1, 2000, 2000),
  ('acacacac-0000-0000-0000-0000000000b2', 'acacacac-0000-0000-0000-0000000000a1', 'BSB-M', 'Beige Baseball Leather Jacket', 1, 700, 700),
  ('acacacac-0000-0000-0000-0000000000b3', 'acacacac-0000-0000-0000-0000000000a2', 'BSB-M', 'Beige Baseball Leather Jacket', 1, 700, 700);

insert into public.offers (id, name, shopify_discount_title, budget_egp, starts_on)
values ('acacacac-0000-0000-0000-0000000000f1', 'Winter Offer', 'WINTER OFFER', 10000, '2026-12-01');

-- What Shopify sent: a discount typed by hand, spread over the order.
create function pg_temp.sent(p_discount numeric, p_webhook text)
returns void language sql as $$
  insert into public.webhook_events (shopify_webhook_id, topic, payload, status)
  values (p_webhook, 'orders/updated', jsonb_build_object(
    'id', 980001, 'updated_at', clock_timestamp(),
    'discount_applications', case when p_discount is null then '[]'::jsonb
                                  else jsonb_build_array(jsonb_build_object('title', 'WINTER OFFER', 'type', 'manual')) end,
    'line_items', jsonb_build_array(
      jsonb_build_object('sku', 'PUF-L', 'title', 'Brown Puffer Jacket',
        'discount_allocations', case when p_discount is null then '[]'::jsonb
          else jsonb_build_array(jsonb_build_object('amount', round(p_discount * 0.74, 2), 'discount_application_index', 0)) end),
      jsonb_build_object('sku', 'BSB-M', 'title', 'Beige Baseball Leather Jacket',
        'discount_allocations', case when p_discount is null then '[]'::jsonb
          else jsonb_build_array(jsonb_build_object('amount', p_discount - round(p_discount * 0.74, 2), 'discount_application_index', 0)) end))),
    'processed');
$$;

select pg_temp.sent(700, 'piece-wh-1');

select is(
  (select order_line_item_id from public.order_offer_gifts where order_id = 'acacacac-0000-0000-0000-0000000000a1'),
  null::uuid,
  'Spread over the order, the gift names no piece'
);

set local role authenticated;
set local request.jwt.claims = '{"sub":"acacacac-0000-0000-0000-00000000000b"}';
select throws_ok(
  format('select public.set_offer_gift_piece(%L, %L)',
         (select id from public.order_offer_gifts where order_id = 'acacacac-0000-0000-0000-0000000000a1'),
         'acacacac-0000-0000-0000-0000000000b2'),
  '42501', null,
  'A packer cannot name the piece'
);

select set_config('request.jwt.claims', '', true);
set local role authenticated;
set local request.jwt.claims = '{"sub":"acacacac-0000-0000-0000-00000000000a"}';

select throws_ok(
  format('select public.set_offer_gift_piece(%L, %L)',
         (select id from public.order_offer_gifts where order_id = 'acacacac-0000-0000-0000-0000000000a1'),
         'acacacac-0000-0000-0000-0000000000b3'),
  '22023', null,
  'A piece from another order is refused'
);

select is(
  (public.set_offer_gift_piece(
     (select id from public.order_offer_gifts where order_id = 'acacacac-0000-0000-0000-0000000000a1'),
     'acacacac-0000-0000-0000-0000000000b2')).gift_title,
  'Beige Baseball Leather Jacket',
  'Whoever edits orders names the piece'
);

select set_config('request.jwt.claims', '', true);
reset role;

-- Shopify sends the order again, the discount changed to 650.
select pg_temp.sent(650, 'piece-wh-2');
select is(
  (select row(value_egp, gift_title, piece_by_hand)::text from public.order_offer_gifts
    where order_id = 'acacacac-0000-0000-0000-0000000000a1'),
  '(650.00,"Beige Baseball Leather Jacket",t)',
  'Sent again: the value follows Shopify, the piece named by hand stays'
);

select pg_temp.sent(null, 'piece-wh-3');
select is(
  (select count(*)::int from public.order_offer_gifts where order_id = 'acacacac-0000-0000-0000-0000000000a1'),
  0,
  'Shopify taking the discount away still takes the gift away'
);

select * from finish();
rollback;
