-- ---------------------------------------------------------------------------
-- Shipping paid in advance.
--
-- The owner, 2026-12-27: people pay the shipping in advance, by Instapay,
-- and the statements could not say so - the courier collects less than the
-- order says, "collected" was lowered by hand, and the message showed a
-- collection difference for money that had simply come another way.
--
-- An order now says how much of its shipping was paid in advance
-- (shipping_prepaid_egp). shipping_egp stays what the customer is charged
-- for shipping - Shopify keeps writing it - and everything that asks what the
-- courier collects takes the advance off: the booking, the parcel still on
-- the road, the statement line. The advance is money in of its own, on the
-- day it was recorded.
--
-- No order, shipment or statement is changed by this migration.
-- ---------------------------------------------------------------------------

alter table public.orders
  add column shipping_prepaid_egp numeric(12, 2) not null default 0 check (shipping_prepaid_egp >= 0),
  add column shipping_prepaid_at  timestamptz,
  add column shipping_prepaid_by  uuid references public.staff (id);

comment on column public.orders.shipping_prepaid_egp is
  'Of shipping_egp, what the customer paid in advance by Instapay. The courier collects the rest.';

-- --- Recording it ----------------------------------------------------------

create or replace function public.set_order_shipping_prepaid(p_order_id uuid, p_amount_egp numeric)
returns public.orders
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order    public.orders;
  v_shipment public.shipments;
  v_amount   numeric(12, 2) := round(coalesce(p_amount_egp, 0), 2);
begin
  if not (public.has_permission('orders.edit') or public.is_service_request()) then
    raise exception 'You may not change an order''s shipping' using errcode = 'insufficient_privilege';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  if v_order.cancelled_at is not null or v_order.fulfillment_status = 'cancelled' then
    raise exception 'Order % is cancelled', v_order.order_number using errcode = 'check_violation';
  end if;

  -- Paid for online, or in the shop: there is nothing left for a courier to collect.
  if v_order.payment_method is distinct from 'cod' then
    raise exception 'Order % is not paid at the door, so nothing of it is paid in advance', v_order.order_number
      using errcode = 'check_violation', hint = 'not_cash_on_delivery';
  end if;

  if v_amount < 0 or v_amount > v_order.shipping_egp then
    raise exception 'The advance is between nothing and the shipping, %', v_order.shipping_egp
      using errcode = 'invalid_parameter_value', hint = 'advance_over_shipping';
  end if;

  if v_amount = v_order.shipping_prepaid_egp then
    return v_order;
  end if;

  -- The label says what the courier collects. Once the parcel has left with
  -- it, or its money is on a statement, the amount is no longer ours to change.
  select * into v_shipment
    from public.shipments
   where order_id = p_order_id and direction = 'outbound' and status <> 'cancelled'
   order by created_at desc
   limit 1;

  if v_shipment.id is not null and v_shipment.status <> 'awaiting_pickup' then
    raise exception 'Order % has already left, with the amount to collect on its label', v_order.order_number
      using errcode = 'check_violation', hint = 'already_shipped';
  end if;

  if exists (select 1 from public.settlement_lines where order_id = p_order_id) then
    raise exception 'Order % is on a courier statement', v_order.order_number
      using errcode = 'check_violation', hint = 'order_on_settlement';
  end if;

  update public.orders
     set shipping_prepaid_egp = v_amount,
         shipping_prepaid_at  = case when v_amount > 0 then now() end,
         shipping_prepaid_by  = case when v_amount > 0 then auth.uid() end,
         -- Nothing left to collect is nothing owed.
         payment_status       = case when v_amount > 0 and total_egp + shipping_egp - v_amount = 0
                                     then 'paid' else payment_status end::public.payment_status
   where id = p_order_id
  returning * into v_order;

  -- Booked and still here: the courier is told the new amount.
  if v_shipment.id is not null then
    update public.shipments
       set cod_amount_egp = v_order.total_egp + v_order.shipping_egp - v_amount
     where id = v_shipment.id;
  end if;

  insert into public.order_events (order_id, event_type, details, staff_id)
  values (p_order_id, 'shipping_prepaid', jsonb_build_object('amount_egp', v_amount), auth.uid());

  return v_order;
end;
$$;

revoke execute on function public.set_order_shipping_prepaid(uuid, numeric) from public, anon;
grant execute on function public.set_order_shipping_prepaid(uuid, numeric) to authenticated, service_role;

comment on function public.set_order_shipping_prepaid(uuid, numeric) is
  'Records how much of an order''s shipping was paid in advance by Instapay, before the parcel leaves.';

-- --- What the courier collects ---------------------------------------------

-- As it stood, less the shipping paid in advance.
CREATE OR REPLACE FUNCTION public.ship_order(p_order_id uuid, p_tracking_number text)
 RETURNS shipments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_order    public.orders;
  v_existing public.shipments;
  v_shipment public.shipments;
  v_tracking text := nullif(trim(p_tracking_number), '');
begin
  if not (public.has_permission('orders.ship') or public.is_service_request()) then
    raise exception 'You may not ship orders' using errcode = 'insufficient_privilege';
  end if;

  -- A parcel with no number cannot be chased if it goes missing.
  if v_tracking is null then
    raise exception 'Enter the courier''s shipment number'
      using errcode = 'invalid_parameter_value';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  if v_order.cancelled_at is not null or v_order.fulfillment_status = 'cancelled' then
    raise exception 'Order % is cancelled', v_order.order_number
      using errcode = 'check_violation';
  end if;

  if v_order.fulfillment_status in ('awaiting_confirmation', 'confirmed', 'ready_to_pack', 'packed') then
    -- Booked, not handed over: the parcel is still here. Same amount the
    -- courier collects as before - the goods plus the shipping the customer
    -- agreed to pay; a prepaid order collects nothing.
    insert into public.shipments (
      order_id, tracking_number, direction, status, cod_amount_egp
    )
    values (
      p_order_id, v_tracking, 'outbound', 'awaiting_pickup',
      case when v_order.payment_method = 'cod'
           then v_order.total_egp + v_order.shipping_egp - least(v_order.shipping_prepaid_egp, v_order.shipping_egp)
           else 0 end
    )
    returning * into v_shipment;

  elsif v_order.fulfillment_status = 'awaiting_pickup' then
    -- Already booked and still here: a corrected number replaces the old one.
    select * into v_existing
      from public.shipments
     where order_id = p_order_id and direction = 'outbound' and status <> 'cancelled'
     order by created_at desc
     limit 1
     for update;

    if v_existing.id is null or v_existing.courier = 'own' or v_existing.handed_over_at is not null then
      raise exception 'Order % is already out', v_order.order_number
        using errcode = 'check_violation';
    end if;

    update public.shipments
       set tracking_number = v_tracking,
           status          = 'awaiting_pickup'
     where id = v_existing.id
    returning * into v_shipment;

  else
    raise exception 'Order % is already out (it is %)', v_order.order_number, v_order.fulfillment_status
      using errcode = 'check_violation';
  end if;

  -- The status trigger writes the order_events row, with who did it.
  update public.orders
     set fulfillment_status = 'awaiting_pickup'
   where id = p_order_id
     and fulfillment_status <> 'awaiting_pickup';

  return v_shipment;
end;
$function$;

-- As it stood, less the shipping paid in advance.
CREATE OR REPLACE FUNCTION public.start_own_delivery(p_order_id uuid, p_driver_name text)
 RETURNS shipments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_order    public.orders;
  v_existing public.shipments;
  v_shipment public.shipments;
begin
  if not (public.has_permission('orders.ship') or public.is_service_request()) then
    raise exception 'You may not send an order out' using errcode = 'insufficient_privilege';
  end if;

  if nullif(trim(p_driver_name), '') is null then
    raise exception 'Say who is delivering it' using errcode = 'invalid_parameter_value';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  if v_order.cancelled_at is not null or v_order.fulfillment_status = 'cancelled' then
    raise exception 'Order % is cancelled', v_order.order_number
      using errcode = 'check_violation';
  end if;

  select * into v_existing
    from public.shipments
   where order_id = p_order_id and direction = 'outbound'
   order by created_at desc
   limit 1
   for update;

  if v_order.fulfillment_status = 'awaiting_pickup'
     and v_existing.id is not null
     and v_existing.courier <> 'own'
     and v_existing.handed_over_at is null then
    -- Created for the courier but never collected: switch it to our driver.
    update public.shipments
       set status = 'cancelled',
           note = coalesce(note || ' ', '') || '[Went with our own driver instead]'
     where id = v_existing.id;
  elsif v_order.fulfillment_status not in ('awaiting_confirmation', 'confirmed', 'ready_to_pack', 'packed') then
    raise exception 'Order % is already out, or the courier already has it', v_order.order_number
      using errcode = 'check_violation';
  end if;

  -- Same amount a courier would collect: the goods plus the shipping the
  -- customer agreed to pay. A prepaid order collects nothing.
  insert into public.shipments (
    order_id, courier, driver_name, direction, status, cod_amount_egp, handed_over_at
  )
  values (
    p_order_id, 'own', trim(p_driver_name), 'outbound', 'out_for_delivery',
    case when v_order.payment_method = 'cod'
         then v_order.total_egp + v_order.shipping_egp - least(v_order.shipping_prepaid_egp, v_order.shipping_egp)
         else 0 end,
    now()
  )
  returning * into v_shipment;

  update public.orders
     set fulfillment_status = 'out_for_delivery'
   where id = p_order_id;

  return v_shipment;
end;
$function$;

-- The shipping still to pay at the door.
CREATE OR REPLACE FUNCTION public.settlement_door_shipping(p_shipment_id uuid)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select case when sh.cod_amount_egp = 0 then 0 else greatest(o.shipping_egp - o.shipping_prepaid_egp, 0) end
    from public.shipments sh
    join public.orders o on o.id = sh.order_id
   where sh.id = p_shipment_id;
$function$;

-- --- Money -----------------------------------------------------------------

-- As it stood: a delivered parcel holds what was collected at the door.
create or replace view public.v_money_with_couriers with (security_invoker = on) as
 SELECT s.id AS shipment_id,
    o.id AS order_id,
    o.order_number,
    s.courier,
    s.tracking_number,
    s.driver_name,
        CASE
            WHEN o.fulfillment_status = 'delivered'::fulfillment_status THEN 'collected'::text
            ELSE 'out'::text
        END AS state,
        CASE
            WHEN o.fulfillment_status = 'delivered'::fulfillment_status THEN o.total_egp + o.shipping_egp - least(o.shipping_prepaid_egp, o.shipping_egp) - order_returned_off_egp(o.id)
            ELSE s.cod_amount_egp
        END::numeric(12,2) AS amount_egp,
    COALESCE(s.delivered_at, s.handed_over_at) AS since,
    EXTRACT(epoch FROM now() - COALESCE(s.delivered_at, s.handed_over_at)) / 86400::numeric AS days,
    COALESCE(o.ship_name, c.full_name) AS customer_name
   FROM shipments s
     JOIN orders o ON o.id = s.order_id
     LEFT JOIN customers c ON c.id = o.customer_id
  WHERE s.direction = 'outbound'::shipment_direction AND s.status <> 'cancelled'::shipment_status AND s.cod_amount_egp > 0::numeric AND o.payment_status = 'pending'::payment_status AND o.cancelled_at IS NULL AND o.archived_at IS NULL AND (o.fulfillment_status = 'delivered'::fulfillment_status AND s.courier <> 'own'::text AND NOT (EXISTS ( SELECT 1
           FROM settlement_lines sl
             JOIN courier_settlements cs ON cs.id = sl.settlement_id
          WHERE sl.order_id = o.id AND cs.status <> 'draft'::settlement_status)) OR (o.fulfillment_status = ANY (ARRAY['in_transit'::fulfillment_status, 'out_for_delivery'::fulfillment_status])) AND s.handed_over_at IS NOT NULL);

-- As it stood, with the shipping paid in advance as money of its own, on the
-- day it was recorded, and off what the order brought in another way.
create or replace view public.v_report_money_in with (security_invoker = on) as
 SELECT 'courier_transfer'::text AS source,
    COALESCE(s.received_at, s.statement_date, (s.created_at AT TIME ZONE 'Africa/Cairo'::text)::date) AS received_on,
    s.id AS ref_id,
    s.reference AS label,
    NULL::uuid AS order_id,
    COALESCE(s.net_received_egp, t.net_egp, 0::numeric)::numeric(12,2) AS amount_egp
   FROM courier_settlements s
     LEFT JOIN v_settlement_totals t ON t.settlement_id = s.id
  WHERE s.status <> 'draft'::settlement_status
UNION ALL
 SELECT
        CASE
            WHEN sh.id IS NULL THEN 'shop'::text
            WHEN sh.courier = 'own'::text THEN 'own_driver'::text
            WHEN sh.cod_amount_egp = 0::numeric THEN 'paid_before_shipping'::text
            ELSE 'courier_by_hand'::text
        END AS source,
    (COALESCE(p.paid_at, o.created_at) AT TIME ZONE 'Africa/Cairo'::text)::date AS received_on,
    o.id AS ref_id,
    o.order_number AS label,
    o.id AS order_id,
    (o.total_egp + o.shipping_egp - least(o.shipping_prepaid_egp, o.shipping_egp) - order_returned_off_egp(o.id))::numeric(12,2) AS amount_egp
   FROM orders o
     LEFT JOIN LATERAL ( SELECT s.id,
            s.courier,
            s.cod_amount_egp
           FROM shipments s
          WHERE s.order_id = o.id AND s.direction = 'outbound'::shipment_direction AND s.status <> 'cancelled'::shipment_status
          ORDER BY s.created_at DESC
         LIMIT 1) sh ON true
     LEFT JOIN LATERAL ( SELECT max(e.created_at) AS paid_at
           FROM order_events e
          WHERE e.order_id = o.id AND e.event_type = 'payment_change'::text AND e.to_payment = 'paid'::payment_status) p ON true
  WHERE o.payment_status = 'paid'::payment_status AND o.archived_at IS NULL AND o.cancelled_at IS NULL AND o.fulfillment_status <> 'cancelled'::fulfillment_status AND NOT (EXISTS ( SELECT 1
           FROM settlement_lines sl
             JOIN courier_settlements cs ON cs.id = sl.settlement_id
          WHERE sl.order_id = o.id AND sl.collected_egp > 0::numeric AND cs.status <> 'draft'::settlement_status))
UNION ALL
 SELECT 'refund'::text AS source,
    (r.refunded_at AT TIME ZONE 'Africa/Cairo'::text)::date AS received_on,
    r.id AS ref_id,
    o.order_number AS label,
    o.id AS order_id,
    - r.refund_egp AS amount_egp
   FROM returns r
     JOIN orders o ON o.id = r.order_id
  WHERE r.refund_egp > 0::numeric AND r.refunded_at IS NOT NULL AND o.archived_at IS NULL
UNION ALL
 SELECT 'refund'::text AS source,
    (o.exchange_refunded_at AT TIME ZONE 'Africa/Cairo'::text)::date AS received_on,
    o.id AS ref_id,
    o.order_number AS label,
    o.id AS order_id,
    - o.exchange_refund_egp AS amount_egp
   FROM orders o
  WHERE o.exchange_refund_egp > 0::numeric AND o.exchange_refunded_at IS NOT NULL AND o.archived_at IS NULL
UNION ALL
 SELECT 'shipping_advance'::text AS source,
    (o.shipping_prepaid_at AT TIME ZONE 'Africa/Cairo'::text)::date AS received_on,
    o.id AS ref_id,
    o.order_number AS label,
    o.id AS order_id,
    o.shipping_prepaid_egp::numeric(12,2) AS amount_egp
   FROM orders o
  WHERE o.shipping_prepaid_egp > 0::numeric AND o.shipping_prepaid_at IS NOT NULL AND o.archived_at IS NULL;

-- As it stood. Appended: shipping_prepaid_egp.
create or replace view public.v_order_list with (security_invoker = on) as
 SELECT o.id,
    o.order_number,
    o.channel,
    o.created_at,
    o.fulfillment_status,
    o.payment_status,
    o.payment_method,
    o.subtotal_egp,
    o.discount_egp,
    o.shipping_egp,
    o.total_egp,
    o.cancelled_at,
    o.note,
    o.customer_id,
    COALESCE(o.ship_name, c.full_name) AS customer_name,
    COALESCE(o.ship_phone, c.phone) AS customer_phone,
    NULLIF(concat_ws('، '::text, NULLIF(TRIM(BOTH FROM COALESCE(o.ship_address_line1, c.address_line1)), ''::text), NULLIF(TRIM(BOTH FROM COALESCE(o.ship_address_line2, c.address_line2)), ''::text), NULLIF(TRIM(BOTH FROM COALESCE(o.ship_city, c.city)), ''::text), NULLIF(TRIM(BOTH FROM COALESCE(o.ship_governorate, c.governorate)), ''::text)), ''::text) AS customer_address,
    s.id AS shipment_id,
    s.tracking_number,
    s.courier,
    s.driver_name,
    s.status AS shipment_status,
    s.handed_over_at,
    s.delivered_at,
    s.cod_amount_egp,
    COALESCE(li.lines, '[]'::jsonb) AS items,
    COALESCE(li.unit_count, 0) AS unit_count,
        CASE
            WHEN o.cancelled_at IS NOT NULL OR o.fulfillment_status = 'cancelled'::fulfillment_status THEN 'cancelled'::text
            WHEN o.fulfillment_status = ANY (ARRAY['awaiting_confirmation'::fulfillment_status, 'confirmed'::fulfillment_status, 'ready_to_pack'::fulfillment_status, 'packed'::fulfillment_status, 'awaiting_pickup'::fulfillment_status]) THEN 'to_ship'::text
            WHEN o.fulfillment_status = ANY (ARRAY['in_transit'::fulfillment_status, 'out_for_delivery'::fulfillment_status]) THEN 'on_the_road'::text
            WHEN o.fulfillment_status = 'delivered'::fulfillment_status THEN 'delivered'::text
            ELSE 'back'::text
        END AS stage,
    COALESCE(
        CASE
            WHEN o.fulfillment_status = ANY (ARRAY['in_transit'::fulfillment_status, 'out_for_delivery'::fulfillment_status]) THEN s.handed_over_at
            ELSE NULL::timestamp with time zone
        END, ( SELECT max(e.created_at) AS max
           FROM order_events e
          WHERE e.order_id = o.id AND e.to_fulfillment = o.fulfillment_status), o.created_at) AS stage_since,
    o.shopify_order_id,
    (EXISTS ( SELECT 1
           FROM shopify_order_outbox q
          WHERE q.order_id = o.id)) AS shopify_pending,
    o.exchange_for_order_id,
    ( SELECT x.order_number
           FROM orders x
          WHERE x.id = o.exchange_for_order_id) AS exchange_for_order_number,
    o.exchange_refund_egp,
    o.exchange_refunded_at,
    ( SELECT string_agg(x.order_number, '، '::text ORDER BY x.created_at) AS string_agg
           FROM orders x
          WHERE x.exchange_for_order_id = o.id AND x.cancelled_at IS NULL) AS exchanged_in,
    o.cancelled_at IS NOT NULL OR o.fulfillment_status = 'cancelled'::fulfillment_status OR (o.fulfillment_status = ANY (ARRAY['delivered'::fulfillment_status, 'returned'::fulfillment_status])) AND (o.fulfillment_status = 'returned'::fulfillment_status OR (o.payment_status = ANY (ARRAY['paid'::payment_status, 'refunded'::payment_status, 'partially_refunded'::payment_status]))) AND NOT (o.exchange_refund_egp > 0::numeric AND o.exchange_refunded_at IS NULL) AND NOT (EXISTS ( SELECT 1
           FROM returns r
          WHERE r.order_id = o.id AND ((r.status = ANY (ARRAY['expected'::return_status, 'in_transit'::return_status, 'discrepancy'::return_status])) OR r.refund_egp > 0::numeric AND r.refunded_at IS NULL))) AS is_closed,
    COALESCE(o.ship_governorate, c.governorate) AS customer_governorate,
        CASE
            WHEN o.fulfillment_status = 'delivered'::fulfillment_status THEN order_returned_off_egp(o.id)
            ELSE 0::numeric
        END AS returned_off_egp,
    COALESCE(( SELECT sum(r.refund_egp) AS sum
           FROM returns r
          WHERE r.order_id = o.id AND r.refunded_at IS NULL), 0::numeric) AS return_refund_owed_egp,
    COALESCE(( SELECT sum(r.refund_egp) AS sum
           FROM returns r
          WHERE r.order_id = o.id AND r.refunded_at IS NOT NULL), 0::numeric) AS return_refunded_egp,
    o.shipping_prepaid_egp
   FROM orders o
     LEFT JOIN customers c ON c.id = o.customer_id
     LEFT JOIN LATERAL ( SELECT sh.id,
            sh.order_id,
            sh.courier,
            sh.tracking_number,
            sh.direction,
            sh.status,
            sh.collects_return,
            sh.zone,
            sh.subzone,
            sh.service_type,
            sh.cod_amount_egp,
            sh.handed_over_at,
            sh.delivered_at,
            sh.failed_at,
            sh.returned_at,
            sh.last_tracked_at,
            sh.note,
            sh.created_at,
            sh.updated_at,
            sh.driver_name
           FROM shipments sh
          WHERE sh.order_id = o.id AND sh.direction = 'outbound'::shipment_direction AND sh.status <> 'cancelled'::shipment_status
          ORDER BY sh.created_at DESC
         LIMIT 1) s ON true
     LEFT JOIN LATERAL ( SELECT jsonb_agg(jsonb_build_object('sku', l.sku, 'title', l.title, 'variant_title', l.variant_title, 'quantity', l.quantity, 'unit_price_egp', l.unit_price_egp, 'total_egp', l.total_egp, 'returned', ( SELECT COALESCE(sum(rl.quantity_expected), 0::bigint) AS "coalesce"
                   FROM return_lines rl
                     JOIN returns r ON r.id = rl.return_id
                  WHERE rl.order_line_item_id = l.id AND r.type <> 'exchange'::return_type AND (r.status = ANY (ARRAY['received'::return_status, 'discrepancy'::return_status, 'closed'::return_status]))), 'coming_back', ( SELECT COALESCE(sum(rl.quantity_expected), 0::bigint) AS "coalesce"
                   FROM return_lines rl
                     JOIN returns r ON r.id = rl.return_id
                  WHERE rl.order_line_item_id = l.id AND r.type <> 'exchange'::return_type AND (r.status = ANY (ARRAY['expected'::return_status, 'in_transit'::return_status])))) ORDER BY l.created_at) AS lines,
            sum(l.quantity)::integer AS unit_count
           FROM order_line_items l
          WHERE l.order_id = o.id) li ON true
  WHERE o.archived_at IS NULL;

-- As it stood. Appended: shipping_prepaid_egp.
create or replace view public.v_packing_queue with (security_invoker = on) as
 SELECT o.id AS order_id,
    o.order_number,
    o.channel,
    o.fulfillment_status,
    o.payment_status,
    o.payment_method,
    o.total_egp,
    o.shipping_egp,
    o.note,
    o.created_at,
    o.hold_until,
    o.confirmation_outcome,
    o.confirmation_attempts,
    c.id AS customer_id,
    COALESCE(o.ship_name, c.full_name) AS customer_name,
    COALESCE(o.ship_phone, c.phone) AS customer_phone,
    COALESCE(o.ship_address_line1, c.address_line1) AS address_line1,
    COALESCE(o.ship_city, c.city) AS city,
    COALESCE(o.ship_governorate, c.governorate) AS governorate,
    c.requires_prepayment,
    EXTRACT(epoch FROM now() - o.created_at) / 3600::numeric AS age_hours,
    ( SELECT COALESCE(sum(li.quantity), 0::bigint) AS "coalesce"
           FROM order_line_items li
          WHERE li.order_id = o.id) AS unit_count,
    ( SELECT string_agg((li.sku || ' x'::text) || li.quantity, ', '::text ORDER BY li.created_at) AS string_agg
           FROM order_line_items li
          WHERE li.order_id = o.id) AS items,
    s.id AS shipment_id,
    s.tracking_number,
    s.cod_amount_egp,
    ( SELECT count(*) AS count
           FROM returns r
             JOIN orders o2 ON o2.id = r.order_id
          WHERE o2.customer_id = c.id AND r.type = 'failed_delivery'::return_type) AS customer_prior_refusals,
    s.courier,
    s.driver_name,
    s.handed_over_at,
    ( SELECT x.order_number
           FROM orders x
          WHERE x.id = o.exchange_for_order_id) AS exchange_for_order_number,
    ( SELECT string_agg((rl.sku || ' x'::text) || rl.quantity_expected, ', '::text ORDER BY rl.created_at) AS string_agg
           FROM returns r
             JOIN return_lines rl ON rl.return_id = r.id
          WHERE r.replacement_order_id = o.id AND r.type = 'exchange'::return_type AND (r.status = ANY (ARRAY['expected'::return_status, 'in_transit'::return_status]))) AS exchange_collect_items,
    o.shopify_order_id,
    order_customer_signals(o.id) AS customer_signals,
    o.shipping_prepaid_egp
   FROM orders o
     LEFT JOIN customers c ON c.id = o.customer_id
     LEFT JOIN LATERAL ( SELECT sh.id,
            sh.order_id,
            sh.courier,
            sh.tracking_number,
            sh.direction,
            sh.status,
            sh.collects_return,
            sh.zone,
            sh.subzone,
            sh.service_type,
            sh.cod_amount_egp,
            sh.handed_over_at,
            sh.delivered_at,
            sh.failed_at,
            sh.returned_at,
            sh.last_tracked_at,
            sh.note,
            sh.created_at,
            sh.updated_at,
            sh.driver_name
           FROM shipments sh
          WHERE sh.order_id = o.id AND sh.direction = 'outbound'::shipment_direction
          ORDER BY sh.created_at DESC
         LIMIT 1) s ON true
  WHERE ((o.fulfillment_status = ANY (ARRAY['awaiting_confirmation'::fulfillment_status, 'confirmed'::fulfillment_status, 'ready_to_pack'::fulfillment_status, 'packed'::fulfillment_status, 'awaiting_pickup'::fulfillment_status])) OR o.fulfillment_status = 'out_for_delivery'::fulfillment_status AND s.courier = 'own'::text) AND (o.hold_until IS NULL OR o.hold_until <= CURRENT_DATE);

-- As it stood: the shipping a customer paid is what they paid at the door and
-- what they paid in advance, so a parcel paid ahead is not read as shipped free.
create or replace view public.v_profit_courier with (security_invoker = on) as
 WITH line AS (
         SELECT sl.id AS line_id,
            sl.settlement_id,
            s.reference,
            s.status::text AS statement_status,
            COALESCE(s.received_at, s.statement_date, (s.created_at AT TIME ZONE 'Africa/Cairo'::text)::date) AS statement_on,
            sl.order_id,
            o.order_number,
            COALESCE((o.created_at AT TIME ZONE 'Africa/Cairo'::text)::date, s.received_at, s.statement_date, (s.created_at AT TIME ZONE 'Africa/Cairo'::text)::date) AS counted_on,
            sl.outcome::text AS outcome,
            sl.tracking_number,
            sl.collected_egp,
            sl.fee_egp,
            sl.customer_shipping_egp,
            sl.note,
                CASE
                    WHEN sl.customer_shipping_egp IS NULL THEN NULL::numeric
                    WHEN sh.cod_amount_egp = 0::numeric THEN COALESCE(o.shipping_egp, 0::numeric)
                    ELSE sl.customer_shipping_egp + LEAST(o.shipping_prepaid_egp, o.shipping_egp)
                END AS shipping_paid_egp,
            o.total_egp -
                CASE
                    WHEN o.fulfillment_status = 'delivered'::fulfillment_status THEN order_returned_off_egp(o.id)
                    ELSE 0::numeric
                END AS goods_egp
           FROM settlement_lines sl
             JOIN courier_settlements s ON s.id = sl.settlement_id
             LEFT JOIN orders o ON o.id = sl.order_id
             LEFT JOIN shipments sh ON sh.id = sl.shipment_id
        )
 SELECT line.line_id,
    line.settlement_id,
    line.reference,
    line.statement_status,
    line.statement_on,
    line.order_id,
    line.order_number,
    line.counted_on,
    line.tracking_number,
    line.note,
        CASE
            WHEN line.outcome = 'returned_refused'::text THEN 'refused'::text
            WHEN line.outcome = 'returned_no_response'::text THEN 'no_response'::text
            WHEN line.outcome = 'returned_other'::text THEN 'returned_other'::text
            WHEN line.outcome = 'adjustment'::text THEN 'adjustment'::text
            WHEN COALESCE(line.shipping_paid_egp, 0::numeric) = 0::numeric THEN 'free_shipping'::text
            ELSE 'fee_gap'::text
        END AS kind,
        CASE
            WHEN line.outcome = 'delivered'::text THEN line.fee_egp - COALESCE(line.shipping_paid_egp, 0::numeric)
            ELSE line.fee_egp - line.collected_egp
        END::numeric(12,2) AS cost_egp
   FROM line
  WHERE
        CASE
            WHEN line.outcome = 'delivered'::text THEN line.fee_egp - COALESCE(line.shipping_paid_egp, 0::numeric)
            ELSE line.fee_egp - line.collected_egp
        END <> 0::numeric
UNION ALL
 SELECT line.line_id,
    line.settlement_id,
    line.reference,
    line.statement_status,
    line.statement_on,
    line.order_id,
    line.order_number,
    line.counted_on,
    line.tracking_number,
    line.note,
    'collection_gap'::text AS kind,
    (line.goods_egp + line.customer_shipping_egp - line.collected_egp)::numeric(12,2) AS cost_egp
   FROM line
  WHERE line.outcome = 'delivered'::text AND line.collected_egp > 0::numeric AND line.customer_shipping_egp IS NOT NULL AND line.goods_egp IS NOT NULL AND (line.goods_egp + line.customer_shipping_egp - line.collected_egp) <> 0::numeric;
