-- ---------------------------------------------------------------------------
-- Website visits: one row a day, and only profit.view reads or writes them.
-- ---------------------------------------------------------------------------

begin;
select plan(5);

insert into public.roles (id, name_ar, permissions) values
  ('f9f9f9f9-0000-0000-0000-0000000000e1', 'تسويق تجريبي', array['profit.view']),
  ('f9f9f9f9-0000-0000-0000-0000000000e2', 'بلا تسويق تجريبي', array['reports.read', 'orders.read']);
insert into auth.users (id, email, aud, role) values
  ('f9f9f9f9-0000-0000-0000-00000000000a', 'visits-owner@test.local', 'authenticated', 'authenticated'),
  ('f9f9f9f9-0000-0000-0000-00000000000b', 'visits-none@test.local', 'authenticated', 'authenticated');
update public.staff set role_id = 'f9f9f9f9-0000-0000-0000-0000000000e1', is_active = true where id = 'f9f9f9f9-0000-0000-0000-00000000000a';
update public.staff set role_id = 'f9f9f9f9-0000-0000-0000-0000000000e2', is_active = true where id = 'f9f9f9f9-0000-0000-0000-00000000000b';

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"f9f9f9f9-0000-0000-0000-00000000000a","role":"authenticated"}', true);

select lives_ok(
  $$insert into public.site_visits (day, sessions) values ('2026-10-01', 120), ('2026-10-02', 80)$$,
  'profit.view writes a day''s visits');
select is((select sum(sessions)::int from public.site_visits where day between '2026-10-01' and '2026-10-02'), 200,
  'and reads them back');
select throws_ok(
  $$insert into public.site_visits (day, sessions) values ('2026-10-01', 5)$$,
  '23505', null, 'a day is held once');
select throws_ok(
  $$insert into public.site_visits (day, sessions) values ('2026-10-03', -1)$$,
  '23514', null, 'visits are never below zero');

select set_config('request.jwt.claims', '{"sub":"f9f9f9f9-0000-0000-0000-00000000000b","role":"authenticated"}', true);
select is((select count(*)::int from public.site_visits), 0, 'without profit.view nothing is read');

select * from finish();
rollback;
