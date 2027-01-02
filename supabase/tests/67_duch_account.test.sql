-- ---------------------------------------------------------------------------
-- The Duch account: only profit.view reads or writes it, and only an expense
-- can be marked paid back.
-- ---------------------------------------------------------------------------

begin;
select plan(5);

insert into public.roles (id, name_ar, permissions) values
  ('fafafafa-0000-0000-0000-0000000000e1', 'حساب تجريبي', array['profit.view']),
  ('fafafafa-0000-0000-0000-0000000000e2', 'بلا حساب تجريبي', array['reports.read', 'orders.read']);
insert into auth.users (id, email, aud, role) values
  ('fafafafa-0000-0000-0000-00000000000a', 'account-owner@test.local', 'authenticated', 'authenticated'),
  ('fafafafa-0000-0000-0000-00000000000b', 'account-none@test.local', 'authenticated', 'authenticated');
update public.staff set role_id = 'fafafafa-0000-0000-0000-0000000000e1', is_active = true where id = 'fafafafa-0000-0000-0000-00000000000a';
update public.staff set role_id = 'fafafafa-0000-0000-0000-0000000000e2', is_active = true where id = 'fafafafa-0000-0000-0000-00000000000b';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"fafafafa-0000-0000-0000-00000000000a","role":"authenticated"}', true);

select lives_ok(
  $$insert into public.account_entries (kind, happened_on, description, amount_egp) values
      ('gift_money', '2026-12-31', 'January gifts', 10000),
      ('expense', '2026-12-31', 'Flyers', 2000)$$,
  'profit.view records gift money and an expense');
select lives_ok(
  $$insert into public.account_counts (counted_on, amount_egp) values ('2027-01-02', 55810)$$,
  'and what was found in the account');
select lives_ok(
  $$update public.account_entries set settled_on = '2027-01-05' where kind = 'expense'$$,
  'an expense is marked paid back');
select throws_ok(
  $$update public.account_entries set settled_on = '2027-01-05' where kind = 'gift_money'$$,
  '23514', null, 'gift money is not');

select set_config('request.jwt.claims', '{"sub":"fafafafa-0000-0000-0000-00000000000b","role":"authenticated"}', true);
select is(
  (select count(*)::int from public.account_entries) + (select count(*)::int from public.account_counts), 0,
  'without profit.view nothing is read');

select * from finish();
rollback;
