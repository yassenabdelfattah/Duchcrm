-- ---------------------------------------------------------------------------
-- A refund paid out of a statement's money.
--
-- The owner, 2026-12-27: a customer who collected a piece and paid for it
-- can ask to return it, and that should fix the statements and be easy to
-- track. The owner pays such a refund out of money a statement brings in -
-- nothing is taken out of the vault - so the statement it was paid from is
-- where it belongs.
--
-- A return's refund can now be placed on a statement
-- (returns.refunded_from_settlement_id). It is not one of the courier's
-- lines: what the courier transferred is unchanged, and the statement still
-- closes against it. The statement's products take the returned pieces off,
-- as a minus row worth the refund (`refunded_back`), and the message for the
-- accountant ends on what is left after the refunds.
--
-- No return, order or statement is changed by this migration.
-- ---------------------------------------------------------------------------

alter table public.returns
  add column refunded_from_settlement_id uuid references public.courier_settlements (id) on delete set null;

create index returns_refunded_from_settlement_idx
  on public.returns (refunded_from_settlement_id)
  where refunded_from_settlement_id is not null;

comment on column public.returns.refunded_from_settlement_id is
  'The courier statement whose money paid this return''s refund, when it was paid that way.';

-- --- Placing a refund on a statement, and taking it off --------------------

create or replace function public.pay_refund_from_statement(p_settlement_id uuid, p_return_id uuid)
returns public.returns
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_settlement public.courier_settlements;
  v_return     public.returns;
begin
  if not (public.is_admin() or public.has_permission('settlements.manage') or public.is_service_request()) then
    raise exception 'Only an admin or stock manager may edit a settlement'
      using errcode = 'insufficient_privilege';
  end if;

  select * into v_settlement from public.courier_settlements where id = p_settlement_id;
  if not found then
    raise exception 'Unknown statement %', p_settlement_id using errcode = 'no_data_found';
  end if;

  select * into v_return from public.returns where id = p_return_id for update;
  if not found then
    raise exception 'Unknown return %', p_return_id using errcode = 'no_data_found';
  end if;

  if v_return.refund_egp <= 0 then
    raise exception 'Nothing is owed back on this return' using errcode = 'check_violation', hint = 'no_refund';
  end if;

  if v_return.refunded_from_settlement_id = p_settlement_id then
    return v_return;
  end if;

  if v_return.refunded_from_settlement_id is not null then
    raise exception 'This refund is already on another statement'
      using errcode = 'check_violation', hint = 'refund_on_statement';
  end if;

  update public.returns
     set refunded_from_settlement_id = p_settlement_id,
         -- Placing it is saying it was paid, when nobody had said so yet.
         refunded_at = coalesce(refunded_at, now()),
         refunded_by = coalesce(refunded_by, auth.uid())
   where id = p_return_id
  returning * into v_return;

  insert into public.order_events (order_id, event_type, note, details, staff_id)
  values (v_return.order_id, 'return_refunded', v_settlement.reference,
          jsonb_build_object('amount_egp', v_return.refund_egp,
                             'settlement_id', p_settlement_id,
                             'settlement_reference', v_settlement.reference),
          auth.uid());

  return v_return;
end;
$$;

create or replace function public.remove_refund_from_statement(p_return_id uuid)
returns public.returns
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_return public.returns;
begin
  if not (public.is_admin() or public.has_permission('settlements.manage') or public.is_service_request()) then
    raise exception 'Only an admin or stock manager may edit a settlement'
      using errcode = 'insufficient_privilege';
  end if;

  -- Off the statement only: the refund stays paid.
  update public.returns
     set refunded_from_settlement_id = null
   where id = p_return_id
  returning * into v_return;

  if not found then
    raise exception 'Unknown return %', p_return_id using errcode = 'no_data_found';
  end if;

  return v_return;
end;
$$;

revoke execute on function public.pay_refund_from_statement(uuid, uuid) from public, anon;
grant execute on function public.pay_refund_from_statement(uuid, uuid) to authenticated, service_role;
revoke execute on function public.remove_refund_from_statement(uuid) from public, anon;
grant execute on function public.remove_refund_from_statement(uuid) to authenticated, service_role;

comment on function public.pay_refund_from_statement(uuid, uuid) is
  'Says a return''s refund was paid out of a statement''s money, and marks it paid if it was not.';
comment on function public.remove_refund_from_statement(uuid) is
  'Takes a refund off the statement it was placed on. The refund stays paid.';

-- --- Reading them -----------------------------------------------------------

-- Every refund owed or paid on a return, with the statement it was paid from.
create or replace view public.v_return_refunds
with (security_invoker = on) as
select
  r.id as return_id,
  r.refunded_from_settlement_id as settlement_id,
  o.id as order_id,
  o.order_number,
  coalesce(o.ship_name, c.full_name) as customer_name,
  ( select string_agg(rl.sku || ' ×' || greatest(rl.quantity_received, rl.quantity_expected), ', ' order by rl.sku)
      from public.return_lines rl
     where rl.return_id = r.id) as items,
  r.refund_egp,
  r.refunded_at,
  (coalesce(r.received_at, r.created_at) at time zone 'Africa/Cairo')::date as returned_on
from public.returns r
join public.orders o on o.id = r.order_id
left join public.customers c on c.id = o.customer_id
where r.refund_egp > 0;

comment on view public.v_return_refunds is
  'Returns with money owed back to the customer: whether it was paid, and from which statement.';

-- As in 20261227100000, with the pieces of a refund paid from the statement
-- taken off. Appended: refunded_back.
create or replace view public.v_settlement_products
with (security_invoker = on) as
 SELECT sl.settlement_id,
    li.title,
    li.unit_price_egp,
    sum(li.quantity - r.refused)::integer AS quantity,
    sum(
        CASE
            WHEN g.offer_name IS NOT NULL THEN round(li.unit_price_egp * (li.quantity - r.refused)::numeric, 2)
            ELSE round(li.total_egp * (li.quantity - r.refused)::numeric / li.quantity::numeric, 2)
        END) AS total_egp,
    b.batch,
    g.offer_name AS gift_offer,
    false AS exchanged_back,
    false AS refunded_back
   FROM settlement_lines sl
     JOIN orders o ON o.id = sl.order_id
     JOIN order_line_items li ON li.order_id = sl.order_id
     CROSS JOIN LATERAL ( SELECT
                CASE
                    WHEN o.fulfillment_status = 'delivered'::fulfillment_status THEN order_line_refused(li.id)
                    ELSE 0
                END AS refused) r
     CROSS JOIN LATERAL ( SELECT
                CASE
                    WHEN li.variant_id IS NULL THEN 1
                    ELSE GREATEST(piece_batch(li.variant_id, line_left_on(li.id)), 1)
                END AS batch) b
     LEFT JOIN LATERAL ( SELECT f.name AS offer_name
           FROM order_offer_gifts og
             JOIN offers f ON f.id = og.offer_id
          WHERE og.order_line_item_id = li.id
         LIMIT 1) g ON true
  WHERE sl.outcome = 'delivered'::settlement_outcome AND sl.collected_egp > 0::numeric AND li.quantity > r.refused
  GROUP BY sl.settlement_id, li.title, li.unit_price_egp, b.batch, g.offer_name
UNION ALL
 SELECT sl.settlement_id,
    li.title,
    li.unit_price_egp,
    - sum(rl.quantity_expected)::integer AS quantity,
    - sum(round(o.discount_egp * w.worth / t.worth, 2)) AS total_egp,
    b.batch,
    NULL::text AS gift_offer,
    true AS exchanged_back,
    false AS refunded_back
   FROM settlement_lines sl
     JOIN orders o ON o.id = sl.order_id
     JOIN returns r ON r.replacement_order_id = o.id AND r.type = 'exchange'::return_type
     JOIN return_lines rl ON rl.return_id = r.id
     JOIN order_line_items li ON li.id = rl.order_line_item_id
     CROSS JOIN LATERAL ( SELECT order_line_unit_worth(li.id) * rl.quantity_expected::numeric AS worth) w
     CROSS JOIN LATERAL ( SELECT sum(order_line_unit_worth(rl2.order_line_item_id) * rl2.quantity_expected::numeric) AS worth
           FROM return_lines rl2
          WHERE rl2.return_id = r.id) t
     CROSS JOIN LATERAL ( SELECT
                CASE
                    WHEN li.variant_id IS NULL THEN 1
                    ELSE GREATEST(piece_batch(li.variant_id, line_left_on(li.id)), 1)
                END AS batch) b
  WHERE sl.outcome = 'delivered'::settlement_outcome AND sl.collected_egp > 0::numeric AND o.exchange_for_order_id IS NOT NULL AND o.discount_egp > 0::numeric AND rl.quantity_expected > 0 AND t.worth > 0::numeric
  GROUP BY sl.settlement_id, li.title, li.unit_price_egp, b.batch
UNION ALL
 SELECT r.refunded_from_settlement_id AS settlement_id,
    li.title,
    li.unit_price_egp,
    (- sum(GREATEST(rl.quantity_received, rl.quantity_expected)))::integer AS quantity,
    - sum(round(r.refund_egp * w.worth / t.worth, 2)) AS total_egp,
    b.batch,
    NULL::text AS gift_offer,
    false AS exchanged_back,
    true AS refunded_back
   FROM returns r
     JOIN return_lines rl ON rl.return_id = r.id
     JOIN order_line_items li ON li.id = rl.order_line_item_id
     CROSS JOIN LATERAL ( SELECT order_line_unit_worth(li.id) * GREATEST(rl.quantity_received, rl.quantity_expected)::numeric AS worth) w
     CROSS JOIN LATERAL ( SELECT sum(order_line_unit_worth(rl2.order_line_item_id) * GREATEST(rl2.quantity_received, rl2.quantity_expected)::numeric) AS worth
           FROM return_lines rl2
          WHERE rl2.return_id = r.id) t
     CROSS JOIN LATERAL ( SELECT
                CASE
                    WHEN li.variant_id IS NULL THEN 1
                    ELSE GREATEST(piece_batch(li.variant_id, line_left_on(li.id)), 1)
                END AS batch) b
  WHERE r.refunded_from_settlement_id IS NOT NULL AND r.refund_egp > 0::numeric AND t.worth > 0::numeric AND GREATEST(rl.quantity_received, rl.quantity_expected) > 0
  GROUP BY r.refunded_from_settlement_id, li.title, li.unit_price_egp, b.batch;

comment on column public.v_settlement_products.refunded_back is
  'True for the pieces of a refund paid out of the statement''s money: a minus row worth the refund.';
