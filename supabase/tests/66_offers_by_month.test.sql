-- ---------------------------------------------------------------------------
-- Offers by month: a gift belongs to the month its order was placed in, the
-- month we are in starts from zero, and the months before stay to look at.
-- ---------------------------------------------------------------------------

begin;
select plan(5);

insert into public.locations (id, name, type, is_active)
values ('cdcdcdcd-0000-0000-0000-000000000001', 'Monthly Offer Shop', 'store', true);

insert into public.offers (id, name, budget_egp, starts_on, kind)
values ('cdcdcdcd-0000-0000-0000-0000000000f1', 'Monthly Test Offer', 1000, '2026-01-01', 'gift');

-- One order two months back, two this month (one of them cancelled). Mid-month
-- by Cairo's own date, so no clock edge moves an order across the 1st.
insert into public.orders (id, order_number, channel, fulfillment_status, payment_status, cancelled_at,
                           location_id, payment_method, subtotal_egp, shipping_egp, total_egp, created_at)
select ('cdcdcdcd-0000-0000-0000-0000000000a' || n)::uuid, 'MONTHLY-' || n, 'online',
       (case when n = 3 then 'cancelled' else 'delivered' end)::public.fulfillment_status,
       (case when n = 3 then 'pending' else 'paid' end)::public.payment_status,
       case when n = 3 then now() end,
       'cdcdcdcd-0000-0000-0000-000000000001', 'cod', 2000, 70, 2000,
       ((date_trunc('month', now() at time zone 'Africa/Cairo') - (case when n = 1 then interval '2 months' else interval '0' end)
          + interval '12 hours') at time zone 'Africa/Cairo')
  from generate_series(1, 3) n;

insert into public.order_offer_gifts (offer_id, order_id, gift_title, value_egp, source)
select 'cdcdcdcd-0000-0000-0000-0000000000f1', ('cdcdcdcd-0000-0000-0000-0000000000a' || n)::uuid, 'Gift ' || n,
       (array[700, 300, 550])[n], 'manual'
  from generate_series(1, 3) n;

select is(
  (select row(used_egp, left_egp, gifts, gifts_back)::text from public.v_offer_budget_month
    where offer_id = 'cdcdcdcd-0000-0000-0000-0000000000f1'),
  '(300.00,700.00,1,1)',
  'This month counts only this month''s orders: 300 used of 1,000, one gift out and one given back');

select is(
  (select top_gift_egp::text from public.v_offer_budget_month where offer_id = 'cdcdcdcd-0000-0000-0000-0000000000f1'),
  '700.00',
  'It still knows the dearest gift it ever gave');

select is(
  (select count(*)::int from public.v_offer_months where offer_id = 'cdcdcdcd-0000-0000-0000-0000000000f1'),
  2,
  'Each month with orders is kept');

select is(
  (select row(used_egp, gifts)::text from public.v_offer_months
    where offer_id = 'cdcdcdcd-0000-0000-0000-0000000000f1'
      and month = (date_trunc('month', now() at time zone 'Africa/Cairo') - interval '2 months')::date),
  '(700.00,1)',
  'The month before last holds its own 700');

select is(
  (select used_egp::text from public.v_offer_budget where offer_id = 'cdcdcdcd-0000-0000-0000-0000000000f1'),
  '1000.00',
  'The offer''s whole life is still counted where it was');

select * from finish();
rollback;
