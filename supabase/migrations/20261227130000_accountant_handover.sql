-- ---------------------------------------------------------------------------
-- Handing the money over to the accountant.
--
-- The owner, 2026-12-27: the statements were made to follow the money with
-- the courier, and still are - but what goes to the accountant is all the
-- sales: the statements, and the shop's orders added by hand afterwards, on
-- paper. Nothing remembered what had been sent, so the paper was the only
-- record, and it and the CRM drifted apart (114 against 119 jackets).
--
-- A handover is that bulk, kept: the money that came in and was handed over
-- together - courier transfers, shop sales, orders collected another way,
-- shipping paid in advance, and the refunds paid out of it. Each of those is
-- on one handover only, so nothing is handed over twice, and whatever is on
-- none is still with the owner. It starts on 2026-12-04, the day after the
-- last statement that had gone to the accountant on paper.
--
-- Nothing is changed by this migration but the new tables.
-- ---------------------------------------------------------------------------

create table public.handover_settings (
  only_row  boolean primary key default true check (only_row),
  starts_on date not null
);

comment on table public.handover_settings is
  'One row: the day handovers start. Money that came in before it was handed over on paper.';

insert into public.handover_settings (starts_on) values ('2026-12-04');

create table public.handovers (
  id         uuid primary key default gen_random_uuid(),
  number     integer generated always as identity,
  closed_at  timestamptz not null default now(),
  closed_by  uuid references public.staff (id),
  note       text,
  total_egp  numeric(12, 2) not null
);

comment on table public.handovers is
  'A bulk of money handed to the accountant: what was in it is in handover_items.';

-- What was handed over, as it stood: the same rows as v_report_money_in.
create table public.handover_items (
  handover_id uuid not null references public.handovers (id) on delete cascade,
  source      text not null,
  ref_id      uuid not null,
  order_id    uuid,
  label       text,
  received_on date not null,
  amount_egp  numeric(12, 2) not null,
  -- On one handover only.
  primary key (source, ref_id)
);

create index handover_items_handover_idx on public.handover_items (handover_id);

alter table public.handover_settings enable row level security;
alter table public.handovers enable row level security;
alter table public.handover_items enable row level security;

create policy handover_settings_select on public.handover_settings
  for select to authenticated using ((select public.has_permission('settlements.manage')));
create policy handovers_select on public.handovers
  for select to authenticated using ((select public.has_permission('settlements.manage')));
create policy handover_items_select on public.handover_items
  for select to authenticated using ((select public.has_permission('settlements.manage')));

grant select on public.handover_settings, public.handovers, public.handover_items to authenticated;
grant all on public.handover_settings, public.handovers, public.handover_items to service_role;

-- --- What is still to hand over ---------------------------------------------

create or replace view public.v_handover_open
with (security_invoker = on) as
select
  m.source,
  m.ref_id,
  m.order_id,
  m.label,
  m.received_on,
  m.amount_egp,
  coalesce(o.ship_name, c.full_name) as customer_name
from public.v_report_money_in m
left join public.orders o on o.id = m.order_id
left join public.customers c on c.id = o.customer_id
where m.received_on >= (select starts_on from public.handover_settings)
  and not exists (
    select 1 from public.handover_items i
     where i.source = m.source and i.ref_id = m.ref_id);

comment on view public.v_handover_open is
  'Money that came in since handovers started and is on none of them: still with the owner.';

create or replace view public.v_handovers
with (security_invoker = on) as
select
  h.id,
  h.number,
  h.closed_at,
  h.note,
  h.total_egp,
  s.full_name as closed_by_name,
  (select count(*) from public.handover_items i where i.handover_id = h.id)::integer as item_count,
  (select min(i.received_on) from public.handover_items i where i.handover_id = h.id) as from_day,
  (select max(i.received_on) from public.handover_items i where i.handover_id = h.id) as to_day
from public.handovers h
left join public.staff s on s.id = h.closed_by;

-- --- The pieces behind the money ---------------------------------------------

-- An order's pieces at what was paid for them, for an order whose money did
-- not come on a courier statement: the pieces kept, and on an exchange's
-- replacement the piece sent back for it, as a minus worth its credit. They
-- add up to what the order's goods brought in.
create or replace view public.v_order_products
with (security_invoker = on) as
select
  li.order_id,
  li.title,
  li.unit_price_egp,
  sum(li.quantity - r.refused)::integer as quantity,
  sum(round(public.order_line_unit_worth(li.id) * (li.quantity - r.refused), 2)) as total_egp,
  b.batch,
  false as exchanged_back
from public.order_line_items li
join public.orders o on o.id = li.order_id
-- A piece refused at the door was never kept, whatever became of the order.
cross join lateral (
  select public.order_line_refused(li.id) as refused
) r
cross join lateral (
  select case when li.variant_id is null then 1
              else greatest(public.piece_batch(li.variant_id, public.line_left_on(li.id)), 1) end
           as batch
) b
where li.quantity > r.refused
group by li.order_id, li.title, li.unit_price_egp, b.batch
union all
select
  o.id,
  li.title,
  li.unit_price_egp,
  -sum(rl.quantity_expected)::integer,
  -sum(round(o.discount_egp * w.worth / t.worth, 2)),
  b.batch,
  true
from public.orders o
join public.returns r on r.replacement_order_id = o.id and r.type = 'exchange'
join public.return_lines rl on rl.return_id = r.id
join public.order_line_items li on li.id = rl.order_line_item_id
cross join lateral (
  select public.order_line_unit_worth(li.id) * rl.quantity_expected as worth
) w
cross join lateral (
  select sum(public.order_line_unit_worth(rl2.order_line_item_id) * rl2.quantity_expected) as worth
    from public.return_lines rl2
   where rl2.return_id = r.id
) t
cross join lateral (
  select case when li.variant_id is null then 1
              else greatest(public.piece_batch(li.variant_id, public.line_left_on(li.id)), 1) end
           as batch
) b
where o.exchange_for_order_id is not null
  and o.discount_egp > 0
  and rl.quantity_expected > 0
  and t.worth > 0
group by o.id, li.title, li.unit_price_egp, b.batch;

comment on view public.v_order_products is
  'An order''s pieces at what was paid for them, with the piece an exchange brought back as a minus.';

-- The pieces of a return whose money was paid back, as a minus worth the refund.
create or replace view public.v_return_refund_products
with (security_invoker = on) as
select
  r.id as return_id,
  li.title,
  li.unit_price_egp,
  (-sum(greatest(rl.quantity_received, rl.quantity_expected)))::integer as quantity,
  -sum(round(r.refund_egp * w.worth / t.worth, 2)) as total_egp,
  b.batch
from public.returns r
join public.return_lines rl on rl.return_id = r.id
join public.order_line_items li on li.id = rl.order_line_item_id
cross join lateral (
  select public.order_line_unit_worth(li.id) * greatest(rl.quantity_received, rl.quantity_expected) as worth
) w
cross join lateral (
  select sum(public.order_line_unit_worth(rl2.order_line_item_id)
             * greatest(rl2.quantity_received, rl2.quantity_expected)) as worth
    from public.return_lines rl2
   where rl2.return_id = r.id
) t
cross join lateral (
  select case when li.variant_id is null then 1
              else greatest(public.piece_batch(li.variant_id, public.line_left_on(li.id)), 1) end
           as batch
) b
where r.refund_egp > 0
  and t.worth > 0
  and greatest(rl.quantity_received, rl.quantity_expected) > 0
group by r.id, li.title, li.unit_price_egp, b.batch;

-- --- Closing one, and undoing it --------------------------------------------

create or replace function public.close_handover(p_items jsonb, p_note text default null)
returns public.handovers
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_handover public.handovers;
  v_asked    integer;
  v_found    integer;
  v_total    numeric(12, 2);
begin
  if not (public.is_admin() or public.has_permission('settlements.manage') or public.is_service_request()) then
    raise exception 'Only an admin or stock manager may hand money over'
      using errcode = 'insufficient_privilege';
  end if;

  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Choose what is being handed over' using errcode = 'invalid_parameter_value';
  end if;

  -- One at a time: two closing together could each take the same row.
  lock table public.handover_items in share row exclusive mode;

  select count(*) into v_asked
    from (select distinct i ->> 'source', (i ->> 'ref_id')::uuid from jsonb_array_elements(p_items) i) asked;

  select count(*), coalesce(sum(m.amount_egp), 0)
    into v_found, v_total
    from public.v_handover_open m
   where exists (
     select 1 from jsonb_array_elements(p_items) i
      where i ->> 'source' = m.source and (i ->> 'ref_id')::uuid = m.ref_id);

  -- Something asked for is not open any more: handed over already, or its
  -- statement went back to draft. Closing a part of what was on the screen
  -- would not be what was agreed to.
  if v_found <> v_asked then
    raise exception 'What is still to hand over has changed. Open it again.'
      using errcode = 'check_violation', hint = 'handover_changed';
  end if;

  insert into public.handovers (closed_by, note, total_egp)
  values (auth.uid(), nullif(trim(p_note), ''), v_total)
  returning * into v_handover;

  insert into public.handover_items (handover_id, source, ref_id, order_id, label, received_on, amount_egp)
  select v_handover.id, m.source, m.ref_id, m.order_id, m.label, m.received_on, m.amount_egp
    from public.v_handover_open m
   where exists (
     select 1 from jsonb_array_elements(p_items) i
      where i ->> 'source' = m.source and (i ->> 'ref_id')::uuid = m.ref_id);

  return v_handover;
end;
$$;

create or replace function public.delete_handover(p_handover_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not (public.is_admin() or public.has_permission('settlements.manage') or public.is_service_request()) then
    raise exception 'Only an admin or stock manager may hand money over'
      using errcode = 'insufficient_privilege';
  end if;

  -- Its items go with it, and are open to hand over again.
  delete from public.handovers where id = p_handover_id;
  if not found then
    raise exception 'Unknown handover %', p_handover_id using errcode = 'no_data_found';
  end if;
end;
$$;

revoke execute on function public.close_handover(jsonb, text) from public, anon;
grant execute on function public.close_handover(jsonb, text) to authenticated, service_role;
revoke execute on function public.delete_handover(uuid) from public, anon;
grant execute on function public.delete_handover(uuid) to authenticated, service_role;

comment on function public.close_handover(jsonb, text) is
  'Keeps a bulk of money handed to the accountant: the rows asked for, all still open, as they stand.';
comment on function public.delete_handover(uuid) is
  'Undoes a handover: its rows are open to hand over again.';
