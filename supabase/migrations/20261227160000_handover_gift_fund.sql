-- ---------------------------------------------------------------------------
-- A handover the owner's way: gifts from the gift fund, shipping he covers.
--
-- The owner, 2026-12-27: the accountant collects the money for an offer's
-- gifts too - it is paid from the gift fund - and the shipping Accurate
-- charges above what customers paid is paid by us. So neither comes off what
-- is handed over: a handover is the cash, and beside it what the gift fund
-- and we put in. His own sheet for 2026-12-27 came to that, and the page
-- ended on the cash alone.
--
-- An order's pieces now also say what they list at, and which are an offer's
-- gifts; and a closed handover keeps, with its cash, what the gift fund and
-- the shipping added.
--
-- No order or statement is changed by this migration.
-- ---------------------------------------------------------------------------

-- As in 20261227130000. Appended: list_total_egp, the pieces at their price
-- before the order's discount (a gift piece at its price, whatever took it to
-- nothing), and gift_offer, the offer a piece was a gift of.
create or replace view public.v_order_products
with (security_invoker = on) as
select
  li.order_id,
  li.title,
  li.unit_price_egp,
  sum(li.quantity - r.refused)::integer as quantity,
  sum(round(public.order_line_unit_worth(li.id) * (li.quantity - r.refused), 2)) as total_egp,
  b.batch,
  false as exchanged_back,
  sum(case when g.offer_name is not null
           then round(li.unit_price_egp * (li.quantity - r.refused), 2)
           else round(li.total_egp * (li.quantity - r.refused) / li.quantity, 2) end) as list_total_egp,
  g.offer_name as gift_offer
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
-- The gift named for the line. Where a gift read from a discount names no
-- line, it is the line that discount took to nothing.
left join lateral (
  select f.name as offer_name
    from public.order_offer_gifts og
    join public.offers f on f.id = og.offer_id
   where og.order_line_item_id = li.id
      or (og.order_line_item_id is null and og.order_id = li.order_id
          and li.total_egp = 0 and li.unit_price_egp > 0)
   limit 1
) g on true
where li.quantity > r.refused
group by li.order_id, li.title, li.unit_price_egp, b.batch, g.offer_name
union all
select
  o.id,
  li.title,
  li.unit_price_egp,
  -sum(rl.quantity_expected)::integer,
  -sum(round(o.discount_egp * w.worth / t.worth, 2)),
  b.batch,
  true,
  -sum(round(o.discount_egp * w.worth / t.worth, 2)),
  null::text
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

-- --- What a closed handover was made of --------------------------------------

alter table public.handovers
  add column gift_fund_egp        numeric(12, 2) not null default 0,
  add column shipping_covered_egp numeric(12, 2) not null default 0;

comment on column public.handovers.total_egp is
  'The cash: what the rows handed over brought in.';
comment on column public.handovers.gift_fund_egp is
  'Put in from the gift fund for the offer gifts among the pieces, as the page worked it out.';
comment on column public.handovers.shipping_covered_egp is
  'Shipping the courier charged above what customers paid, covered by us, as the page worked it out.';

-- As in 20261227130000, keeping what the gift fund and the shipping added.
drop function public.close_handover(jsonb, text);

create function public.close_handover(
  p_items                jsonb,
  p_note                 text default null,
  p_gift_fund_egp        numeric default 0,
  p_shipping_covered_egp numeric default 0
)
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

  insert into public.handovers (closed_by, note, total_egp, gift_fund_egp, shipping_covered_egp)
  values (auth.uid(), nullif(trim(p_note), ''), v_total,
          round(coalesce(p_gift_fund_egp, 0), 2), round(coalesce(p_shipping_covered_egp, 0), 2))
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

revoke execute on function public.close_handover(jsonb, text, numeric, numeric) from public, anon;
grant execute on function public.close_handover(jsonb, text, numeric, numeric) to authenticated, service_role;

comment on function public.close_handover(jsonb, text, numeric, numeric) is
  'Keeps a bulk of money handed to the accountant: the rows asked for, all still open, as they stand, '
  'with what the gift fund and the shipping added to it.';

-- As in 20261227130000. Appended: gift_fund_egp, shipping_covered_egp.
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
  (select max(i.received_on) from public.handover_items i where i.handover_id = h.id) as to_day,
  h.gift_fund_egp,
  h.shipping_covered_egp
from public.handovers h
left join public.staff s on s.id = h.closed_by;
