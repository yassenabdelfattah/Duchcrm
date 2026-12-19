-- Free shipping over 2,000 is set up in Shopify as a delivery rate (0 EGP per
-- zone), not as a discount. Such an order carries a delivery line costing
-- nothing and no record of the fee it replaced, so the free-shipping offer
-- never saw it. A 0 EGP delivery line is now read as free shipping, and the
-- fee waived is the one usually charged for that governorate (the most common
-- delivery fee on recent Shopify orders there). Nothing already stored changes:
-- only orders that arrive or change in Shopify from now on are read this way.

-- The delivery fee most often charged on recent Shopify orders to an area.
create or replace function public.usual_shipping_fee(p_governorate text)
returns numeric
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select mode() within group (order by o.shipping_egp)
       from public.orders o
      where o.shopify_order_id is not null and o.shipping_egp > 0 and o.cancelled_at is null
        and o.created_at > now() - interval '120 days'
        and lower(btrim(o.ship_governorate)) = lower(btrim(p_governorate))),
    (select mode() within group (order by o.shipping_egp)
       from public.orders o
      where o.shopify_order_id is not null and o.shipping_egp > 0 and o.cancelled_at is null
        and o.created_at > now() - interval '120 days'),
    80
  )::numeric(12, 2);
$$;

revoke all on function public.usual_shipping_fee(text) from public, anon, authenticated;
grant execute on function public.usual_shipping_fee(text) to service_role;

-- Free delivery given as a rate: every delivery line on the order costs
-- nothing and nothing was taken off one. A store pickup is not free delivery.
-- Returns {waived, title}; waived is 0 when this is not such an order.
create or replace function public.shopify_free_rate(p_payload jsonb, p_governorate text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_lines  jsonb;
  v_ship   jsonb;
  v_title  text;
begin
  if jsonb_typeof(p_payload -> 'shipping_lines') <> 'array' then
    return jsonb_build_object('waived', 0, 'title', null);
  end if;

  select coalesce(jsonb_agg(s), '[]'::jsonb) into v_lines
    from jsonb_array_elements(p_payload -> 'shipping_lines') s
   where coalesce(s ->> 'is_removed', 'false') <> 'true';

  v_ship := public.shopify_shipping(p_payload);

  if jsonb_array_length(v_lines) = 0
     or (v_ship ->> 'paid')::numeric <> 0
     or (v_ship ->> 'waived')::numeric <> 0
     or exists (
       select 1 from jsonb_array_elements(v_lines) s
        where coalesce(s ->> 'title', '') ~* 'pick ?up|استلام'
           or coalesce(s ->> 'code', '') ~* 'pick ?up'
     ) then
    return jsonb_build_object('waived', 0, 'title', null);
  end if;

  select string_agg(distinct btrim(coalesce(nullif(s ->> 'title', ''), s ->> 'code')), ' | ')
    into v_title
    from jsonb_array_elements(v_lines) s
   where btrim(coalesce(nullif(s ->> 'title', ''), s ->> 'code', '')) <> '';

  return jsonb_build_object('waived', public.usual_shipping_fee(p_governorate), 'title', v_title);
end;
$$;

revoke all on function public.shopify_free_rate(jsonb, text) from public, anon, authenticated;
grant execute on function public.shopify_free_rate(jsonb, text) to service_role;

CREATE OR REPLACE FUNCTION public.ingest_shopify_order(p_payload jsonb, p_location_id uuid DEFAULT NULL::uuid)
 RETURNS orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_shopify_id   bigint;
  v_order        public.orders;
  v_location_id  uuid;
  v_customer_id  uuid;
  v_item         jsonb;
  v_variant      public.variants;
  v_quantity     integer;
  v_unit_price   numeric(12, 2);
  v_line_discount numeric(12, 2);
  v_line_total   numeric(12, 2);
  v_subtotal     numeric(12, 2) := 0;
  v_shipping     numeric(12, 2);
  v_discount     numeric(12, 2);
  v_line_discounts numeric(12, 2) := 0;
  v_free_ship    jsonb;
  v_free_rate    jsonb;
  v_gateways     text;
  v_payment      public.payment_method;
  v_payment_stat public.payment_status;
  v_movements    jsonb := '[]'::jsonb;
  v_unmatched    jsonb := '[]'::jsonb;
  v_ship         jsonb;
begin
  if not public.is_service_request() and not public.is_admin() then
    raise exception 'Shopify orders are ingested by the webhook service'
      using errcode = 'insufficient_privilege';
  end if;

  v_shopify_id := nullif(p_payload ->> 'id', '')::bigint;
  if v_shopify_id is null then
    raise exception 'Payload has no order id' using errcode = 'invalid_parameter_value';
  end if;

  -- The replay path. Shopify redelivers, and a second delivery must not
  -- create a second order or deduct the stock again.
  select * into v_order from public.orders where shopify_order_id = v_shopify_id;
  if found then
    return v_order;
  end if;

  -- An explicitly named location wins. Otherwise ship from the default one.
  v_location_id := p_location_id;

  if v_location_id is null then
    select id into v_location_id
      from public.locations
     where is_default and is_active
     limit 1;
  end if;

  if v_location_id is null then
    raise exception 'No default location is configured to ship from'
      using errcode = 'no_data_found';
  end if;

  v_customer_id := public.upsert_shopify_customer(p_payload);
  -- Who this parcel goes to, which need not be who the customer record is:
  -- #1532 was one person on another customer's number.
  v_ship := public.shopify_ship_to(p_payload);

  -- Shipping sits in a money set rather than a plain field.
  v_shipping := coalesce(
    nullif(p_payload #>> '{total_shipping_price_set,shop_money,amount}', '')::numeric,
    0
  );
  -- That figure is before any discount on the delivery (free shipping over
  -- 2,000): the customer pays what is left of it, and the rest is a fee we
  -- waived, kept apart so it is neither shipping paid nor a product discount.
  v_free_ship := public.shopify_shipping(p_payload);
  v_shipping := greatest(v_shipping - (v_free_ship ->> 'waived')::numeric, 0);
  -- total_discounts is every discount on the order, the ones on single
  -- lines included. Those are already off their line, so only what is left
  -- is the order's own discount; taking all of it here as well took the
  -- WINTER OFFER gift off #1703, #1712, #1725 and #1729 twice.
  v_discount := coalesce(nullif(p_payload ->> 'total_discounts', '')::numeric, 0);

  -- Gateway names are an array and a store can have several. Matching on the
  -- text of all of them is more robust than guessing one exact label, since
  -- the COD gateway is named differently on every store.
  select coalesce(string_agg(lower(value #>> '{}'), ','), '')
    into v_gateways
    from jsonb_array_elements(coalesce(p_payload -> 'payment_gateway_names', '[]'::jsonb));

  v_payment := case
    when v_gateways ~ 'cash|cod|delivery' then 'cod'
    when v_gateways ~ 'instapay'          then 'instapay'
    when v_gateways ~ 'bank|transfer'     then 'bank_transfer'
    when v_gateways = ''                  then 'cod'
    else 'card'
  end::public.payment_method;

  v_payment_stat := case lower(coalesce(p_payload ->> 'financial_status', 'pending'))
    when 'paid'               then 'paid'
    when 'partially_refunded' then 'partially_refunded'
    when 'refunded'           then 'refunded'
    when 'voided'             then 'failed'
    else 'pending'
  end::public.payment_status;

  -- Every order here is phoned to confirm before it ships, so that is where a
  -- new one starts rather than going straight into the packing queue.
  insert into public.orders (
    order_number, channel, fulfillment_status, payment_status, location_id,
    customer_id, payment_method, currency, shipping_egp, discount_egp,
    shopify_order_id, source_detail, note,
    ship_name, ship_phone, ship_address_line1, ship_address_line2, ship_city, ship_governorate,
    ship_from_shopify
  )
  values (
    coalesce(nullif(p_payload ->> 'name', ''), public.next_order_number('online')),
    'online', 'awaiting_confirmation', v_payment_stat,
    v_location_id, v_customer_id, v_payment,
    coalesce(nullif(p_payload ->> 'currency', ''), 'EGP'),
    v_shipping, v_discount, v_shopify_id,
    nullif(p_payload ->> 'name', ''),
    nullif(p_payload ->> 'note', ''),
    v_ship ->> 'name', v_ship ->> 'phone', v_ship ->> 'address_line1', v_ship ->> 'address_line2',
    v_ship ->> 'city', v_ship ->> 'governorate',
    v_ship
  )
  returning * into v_order;

  for v_item in select * from jsonb_array_elements(coalesce(p_payload -> 'line_items', '[]'::jsonb))
  loop
    v_variant := null;

    if nullif(v_item ->> 'variant_id', '') is not null then
      select * into v_variant from public.variants
       where shopify_variant_id = (v_item ->> 'variant_id')::bigint;
    end if;

    if v_variant.id is null and nullif(v_item ->> 'sku', '') is not null then
      select * into v_variant from public.variants where sku = v_item ->> 'sku';
    end if;

    v_quantity      := coalesce(nullif(v_item ->> 'quantity', '')::integer, 0);
    v_unit_price    := coalesce(nullif(v_item ->> 'price', '')::numeric, 0);
    v_line_discount := coalesce(nullif(v_item ->> 'total_discount', '')::numeric, 0);
    v_line_total    := round(v_unit_price * v_quantity, 2) - v_line_discount;

    if v_quantity <= 0 then
      continue;
    end if;

    insert into public.order_line_items (
      order_id, variant_id, sku, title, quantity,
      unit_price_egp, discount_egp, total_egp
    )
    values (
      v_order.id, v_variant.id,
      coalesce(nullif(v_item ->> 'sku', ''), 'UNKNOWN'),
      coalesce(nullif(v_item ->> 'title', ''), 'Unknown item'),
      v_quantity, v_unit_price, v_line_discount, greatest(v_line_total, 0)
    );

    v_subtotal := v_subtotal + greatest(v_line_total, 0);
    v_line_discounts := v_line_discounts + v_line_discount;

    if v_variant.id is null then
      -- Recorded rather than rejected. The customer has bought something, and
      -- an order we refuse to import is an order nobody packs.
      v_unmatched := v_unmatched || jsonb_build_object(
        'sku', v_item ->> 'sku',
        'title', v_item ->> 'title',
        'shopify_variant_id', v_item ->> 'variant_id'
      );
    elsif v_variant.track_inventory then
      v_movements := v_movements || jsonb_build_object(
        'variant_id', v_variant.id,
        'quantity_delta', -v_quantity
      );
    end if;
  end loop;

  v_discount := least(greatest(v_discount - v_line_discounts - (v_free_ship ->> 'waived')::numeric, 0),
                      round(v_subtotal, 2));

  -- Free delivery set up as a rate rather than a discount (0 EGP over
  -- 2,000) leaves no figure for the fee: the usual one for the area stands in.
  if (v_free_ship ->> 'waived')::numeric = 0 then
    v_free_rate := public.shopify_free_rate(p_payload, v_order.ship_governorate);
  end if;

  update public.orders
     set subtotal_egp = round(v_subtotal, 2),
         discount_egp = v_discount,
         total_egp    = greatest(round(v_subtotal - v_discount, 2), 0),
         shopify_discounts_egp = public.shopify_order_discounts(p_payload),
         shipping_discount_egp = greatest((v_free_ship ->> 'waived')::numeric,
                                          coalesce((v_free_rate ->> 'waived')::numeric, 0)),
         shipping_discount_title = coalesce(v_free_ship ->> 'title', v_free_rate ->> 'title')
   where id = v_order.id
  returning * into v_order;

  -- Shopify has already taken this off its own count at checkout, so our
  -- number and theirs land on the same figure and the outbound push that
  -- follows is a harmless no-op.
  if jsonb_array_length(v_movements) > 0 then
    perform public.record_stock_movements(
      p_location_id     => v_location_id,
      p_reason          => 'online_order',
      p_movements       => v_movements,
      p_reference_type  => 'shopify_order',
      p_reference_id    => v_shopify_id::text,
      p_note            => null,
      p_idempotency_key => 'shopify_order:' || v_shopify_id::text
    );
  end if;

  if jsonb_array_length(v_unmatched) > 0 then
    perform public.open_sync_issue(
      'missing_in_crm', null, v_location_id, null, null,
      jsonb_build_object(
        'reason', 'order_contains_unknown_variants',
        'order_number', v_order.order_number,
        'shopify_order_id', v_shopify_id,
        'items', v_unmatched
      ),
      'webhook'
    );
  end if;

  return v_order;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_shopify_order_lines(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_shopify_id  bigint;
  v_updated_at  timestamptz;
  v_order       public.orders;
  v_item        jsonb;
  v_variant     public.variants;
  v_key         text;
  v_qty         integer;
  v_ordered     integer;
  v_price       numeric(12, 2);
  v_line_disc   numeric(12, 2);
  v_line_total  numeric(12, 2);
  v_subtotal    numeric(12, 2) := 0;
  v_shipping    numeric(12, 2);
  v_shopify     jsonb := '{}'::jsonb;
  v_crm         jsonb;
  v_before      jsonb;
  v_after       jsonb := '{}'::jsonb;
  v_delta       integer;
  v_movements   jsonb := '[]'::jsonb;
  v_touched     uuid[] := '{}';
  v_shop_disc   numeric(12, 2);
  v_new_disc    numeric(12, 2);
  v_disc_changed boolean;
  v_free_ship   jsonb;
  v_ship_disc   numeric(12, 2);
  v_free_rate   jsonb;
  v_ship_waived numeric(12, 2);
  v_ship_title  text;
  v_follow      boolean;
begin
  if not public.is_service_request() and not public.is_admin() then
    raise exception 'Shopify order changes are applied by the webhook service'
      using errcode = 'insufficient_privilege';
  end if;

  v_shopify_id := nullif(p_payload ->> 'id', '')::bigint;
  if v_shopify_id is null then
    raise exception 'Payload has no order id' using errcode = 'invalid_parameter_value';
  end if;
  v_updated_at := nullif(p_payload ->> 'updated_at', '')::timestamptz;

  select * into v_order from public.orders where shopify_order_id = v_shopify_id for update;

  if not found then
    -- Placed before the CRM existed: history, not a missed order. Its stock
    -- was in the opening count, so importing it would take it out twice -
    -- which is what tidying old orders in Shopify did on 2026-10-22.
    if nullif(p_payload ->> 'created_at', '')::timestamptz < coalesce(
         (select (s.value #>> '{}')::timestamptz from public.settings s where s.key = 'shopify_orders_since'),
         '-infinity'::timestamptz)
    then
      return jsonb_build_object('result', 'before_crm', 'order_number', p_payload ->> 'name');
    end if;

    -- Missed orders/create: this is the order's first appearance.
    v_order := public.ingest_shopify_order(p_payload);
    update public.orders set shopify_updated_at = v_updated_at where id = v_order.id;
    return jsonb_build_object(
      'result', 'created',
      'order_id', v_order.id,
      'order_number', v_order.order_number,
      'variant_ids', coalesce((
        select jsonb_agg(distinct li.variant_id)
          from public.order_line_items li
         where li.order_id = v_order.id and li.variant_id is not null
      ), '[]'::jsonb)
    );
  end if;

  if v_updated_at is not null
     and v_order.shopify_updated_at is not null
     and v_updated_at <= v_order.shopify_updated_at
  then
    return jsonb_build_object('result', 'stale', 'order_number', v_order.order_number);
  end if;

  update public.orders
     set shopify_updated_at = coalesce(v_updated_at, now())
   where id = v_order.id
  returning * into v_order;

  -- An address fix in Shopify reaches the order. A correction typed here
  -- stays until Shopify's own ship-to changes again.
  perform public.take_shopify_ship_to(v_order.id, p_payload);

  if v_order.cancelled_at is not null then
    return jsonb_build_object('result', 'cancelled', 'order_number', v_order.order_number);
  end if;

  -- Cancelled in Shopify: its lines all going to nothing is the cancellation,
  -- not an edit to follow or to flag. orders/cancelled says what it means here
  -- - closing a returned order flagged two false alarms on 2026-10-24.
  if nullif(p_payload ->> 'cancelled_at', '') is not null then
    return jsonb_build_object('result', 'cancelled_in_shopify', 'order_number', v_order.order_number);
  end if;

  -- A change made here has not reached Shopify yet, so what Shopify says is
  -- out of date. The queued job will make Shopify match.
  if exists (select 1 from public.shopify_order_outbox where order_id = v_order.id) then
    return jsonb_build_object('result', 'crm_change_pending', 'order_number', v_order.order_number);
  end if;

  -- What Shopify says the order holds now. current_quantity leaves out what
  -- an edit removed; quantity is what was first ordered.
  for v_item in select * from jsonb_array_elements(coalesce(p_payload -> 'line_items', '[]'::jsonb))
  loop
    v_qty := coalesce(nullif(v_item ->> 'current_quantity', '')::integer,
                      nullif(v_item ->> 'quantity', '')::integer, 0);
    continue when v_qty <= 0;

    v_variant := null;
    if nullif(v_item ->> 'variant_id', '') is not null then
      select * into v_variant from public.variants
       where shopify_variant_id = (v_item ->> 'variant_id')::bigint;
    end if;
    if v_variant.id is null and nullif(v_item ->> 'sku', '') is not null then
      select * into v_variant from public.variants where sku = v_item ->> 'sku';
    end if;

    v_key := coalesce(v_variant.id::text, 'sku:' || coalesce(nullif(v_item ->> 'sku', ''), 'UNKNOWN'));
    v_shopify := jsonb_set(v_shopify, array[v_key], to_jsonb(coalesce((v_shopify ->> v_key)::integer, 0) + v_qty));
  end loop;

  select coalesce(jsonb_object_agg(t.k, t.q), '{}'::jsonb)
    into v_crm
    from (
      select coalesce(li.variant_id::text, 'sku:' || li.sku) as k, sum(li.quantity)::integer as q
        from public.order_line_items li
       where li.order_id = v_order.id
       group by 1
    ) t;

  -- Shopify's discounts now, and the part of them that is the order's own
  -- rather than on a line. A discount added by editing the order in Shopify
  -- (how the WINTER OFFER gift went on #1706) is only in the order's figure.
  v_shop_disc := public.shopify_order_discounts(p_payload);
  select greatest(v_shop_disc - coalesce(sum(round(
           coalesce(nullif(x.i ->> 'total_discount', '')::numeric, 0) * x.q
           / greatest(coalesce(nullif(x.i ->> 'quantity', '')::integer, x.q), 1), 2)), 0), 0)
    into v_new_disc
    from (
      select i, coalesce(nullif(i ->> 'current_quantity', '')::integer,
                         nullif(i ->> 'quantity', '')::integer, 0) as q
        from jsonb_array_elements(coalesce(p_payload -> 'line_items', '[]'::jsonb)) i
    ) x
   where x.q > 0;
  -- A discount on the delivery (free shipping) is in Shopify's figure too,
  -- but it is the fee waived, not a discount on the goods.
  v_free_ship := public.shopify_shipping(p_payload);
  v_ship_disc := (v_free_ship ->> 'waived')::numeric;
  v_new_disc  := greatest(v_new_disc - v_ship_disc, 0);
  -- Or free delivery as a 0 EGP rate: the area's usual fee is what was waived.
  v_ship_waived := v_ship_disc;
  v_ship_title  := v_free_ship ->> 'title';
  if v_ship_disc = 0 then
    v_free_rate   := public.shopify_free_rate(p_payload, v_order.ship_governorate);
    v_ship_waived := (v_free_rate ->> 'waived')::numeric;
    v_ship_title  := v_free_rate ->> 'title';
  end if;
  -- Changed only against what Shopify said before, never against the CRM's
  -- own figure: a discount given here in the order editor is not undone by
  -- the next address fix in Shopify. Unknown before (orders from before this
  -- was kept) is learned, not acted on.
  v_disc_changed := v_order.shopify_discounts_egp is not null
                    and v_order.shopify_discounts_egp <> v_shop_disc;

  -- Shopify is followed only while the order is still in the building and
  -- its money is not counted.
  v_follow := v_order.fulfillment_status in ('awaiting_confirmation', 'confirmed', 'ready_to_pack', 'packed')
              and v_order.payment_status <> 'paid'
              and not exists (select 1 from public.settlement_lines where order_id = v_order.id);

  -- The usual case: an address fix, a tag, or our own edit coming back -
  -- a discount sent from here arrives as one Shopify changed, at the figure
  -- the CRM already has.
  if v_crm = v_shopify
     and (not v_disc_changed
          or (v_new_disc = v_order.discount_egp and v_ship_waived = v_order.shipping_discount_egp)) then
    update public.orders set shopify_discounts_egp = v_shop_disc where id = v_order.id;
    return jsonb_build_object('result', 'unchanged', 'order_number', v_order.order_number);
  end if;

  -- Only the discount changed, and no parcel has been booked: what the
  -- customer pays follows Shopify.
  if v_crm = v_shopify and v_follow
     and not exists (
       select 1 from public.shipments s
        where s.order_id = v_order.id and s.direction = 'outbound' and s.status <> 'cancelled'
     )
  then
    update public.orders
       set discount_egp = least(v_new_disc, subtotal_egp),
           total_egp    = greatest(subtotal_egp - least(v_new_disc, subtotal_egp), 0),
           shopify_discounts_egp = v_shop_disc,
           shipping_egp = coalesce((v_free_ship ->> 'paid')::numeric, shipping_egp),
           shipping_discount_egp = v_ship_waived,
           shipping_discount_title = v_ship_title
     where id = v_order.id
    returning * into v_order;

    insert into public.order_events (order_id, event_type, note, details)
    values (
      v_order.id, 'edited', 'Discount changed in Shopify',
      jsonb_build_object('source', 'shopify', 'discount_egp', v_order.discount_egp,
                         'total_egp', v_order.total_egp)
    );

    return jsonb_build_object('result', 'discount_updated', 'order_number', v_order.order_number);
  end if;

  -- The parcel has left, or its money is counted (or, for a discount, a
  -- parcel is booked with the old amount). Nothing in a van moves stock
  -- (DECISIONS #3), and the courier collects what the label says, so a
  -- person decides what this change means.
  if not v_follow or v_crm = v_shopify then
    update public.orders set shopify_discounts_egp = v_shop_disc where id = v_order.id;
    perform public.open_sync_issue(
      'order_changed_in_shopify', null, v_order.location_id, null, null,
      jsonb_build_object(
        'order_id',           v_order.id,
        'order_number',       v_order.order_number,
        'fulfillment_status', v_order.fulfillment_status,
        'shopify_items', coalesce((
          select jsonb_agg((i ->> 'sku') || ' x' || (i ->> 'current_quantity'))
            from jsonb_array_elements(coalesce(p_payload -> 'line_items', '[]'::jsonb)) i
           where coalesce(nullif(i ->> 'current_quantity', '')::integer, 0) > 0
        ), '[]'::jsonb),
        'crm_items', coalesce((
          select jsonb_agg(li.sku || ' x' || li.quantity order by li.sku)
            from public.order_line_items li
           where li.order_id = v_order.id
        ), '[]'::jsonb),
        'money_changed', v_disc_changed,
        'crm_total',     v_order.total_egp + v_order.shipping_egp,
        'shopify_total', coalesce(nullif(p_payload ->> 'current_total_price', '')::numeric,
                                  nullif(p_payload ->> 'total_price', '')::numeric)
      ),
      'webhook'
    );
    return jsonb_build_object('result', 'flagged', 'order_number', v_order.order_number);
  end if;

  -- Follow it. Captured before the lines are rewritten: what the order held,
  -- per tracked variant.
  select coalesce(jsonb_object_agg(t.variant_id::text, t.quantity), '{}'::jsonb)
    into v_before
    from (
      select li.variant_id, sum(li.quantity)::integer as quantity
        from public.order_line_items li
        join public.variants v on v.id = li.variant_id
       where li.order_id = v_order.id and v.track_inventory
       group by li.variant_id
    ) t;

  delete from public.order_line_items where order_id = v_order.id;

  for v_item in select * from jsonb_array_elements(coalesce(p_payload -> 'line_items', '[]'::jsonb))
  loop
    v_qty := coalesce(nullif(v_item ->> 'current_quantity', '')::integer,
                      nullif(v_item ->> 'quantity', '')::integer, 0);
    continue when v_qty <= 0;
    v_ordered := greatest(coalesce(nullif(v_item ->> 'quantity', '')::integer, v_qty), 1);

    v_variant := null;
    if nullif(v_item ->> 'variant_id', '') is not null then
      select * into v_variant from public.variants
       where shopify_variant_id = (v_item ->> 'variant_id')::bigint;
    end if;
    if v_variant.id is null and nullif(v_item ->> 'sku', '') is not null then
      select * into v_variant from public.variants where sku = v_item ->> 'sku';
    end if;

    v_price      := coalesce(nullif(v_item ->> 'price', '')::numeric, 0);
    -- A line's discount was for the quantity first ordered.
    v_line_disc  := round(coalesce(nullif(v_item ->> 'total_discount', '')::numeric, 0) * v_qty / v_ordered, 2);
    v_line_total := greatest(round(v_price * v_qty, 2) - v_line_disc, 0);

    insert into public.order_line_items (
      order_id, variant_id, sku, title, variant_title,
      quantity, unit_price_egp, discount_egp, total_egp
    )
    values (
      v_order.id, v_variant.id,
      coalesce(nullif(v_item ->> 'sku', ''), 'UNKNOWN'),
      coalesce(nullif(v_item ->> 'title', ''), 'Unknown item'),
      nullif(v_item ->> 'variant_title', ''),
      v_qty, v_price, v_line_disc, v_line_total
    );

    v_subtotal := v_subtotal + v_line_total;

    if v_variant.id is not null and v_variant.track_inventory then
      v_after := jsonb_set(
        v_after,
        array[v_variant.id::text],
        to_jsonb(coalesce((v_after ->> v_variant.id::text)::integer, 0) + v_qty)
      );
    end if;
  end loop;

  -- Stock comes back for what left the order and goes out for what joined it.
  for v_key in select jsonb_object_keys(v_before || v_after)
  loop
    v_delta := coalesce((v_before ->> v_key)::integer, 0) - coalesce((v_after ->> v_key)::integer, 0);
    if v_delta <> 0 then
      v_movements := v_movements || jsonb_build_object('variant_id', v_key::uuid, 'quantity_delta', v_delta);
      v_touched := v_touched || v_key::uuid;
    end if;
  end loop;

  -- The shipping still on the order; an edit can remove a line and add one.
  -- What the customer pays for it: free shipping leaves nothing.
  v_shipping := coalesce((v_free_ship ->> 'paid')::numeric, v_order.shipping_egp);

  update public.orders
     set subtotal_egp = round(v_subtotal, 2),
         discount_egp = least(v_new_disc, round(v_subtotal, 2)),
         total_egp    = greatest(round(v_subtotal - least(v_new_disc, v_subtotal), 2), 0),
         shopify_discounts_egp = v_shop_disc,
         shipping_egp = round(v_shipping, 2),
         shipping_discount_egp = v_ship_waived,
         shipping_discount_title = v_ship_title
   where id = v_order.id
  returning * into v_order;

  if jsonb_array_length(v_movements) > 0 then
    perform public.record_stock_movements(
      p_location_id     => v_order.location_id,
      p_reason          => 'adjustment'::public.stock_movement_reason,
      p_movements       => v_movements,
      p_reference_type  => 'shopify_order_edit',
      p_reference_id    => v_shopify_id::text,
      p_note            => 'Order ' || v_order.order_number || ' edited in Shopify',
      p_idempotency_key => 'shopify-edit:' || v_shopify_id::text || ':'
                           || coalesce(v_updated_at::text, clock_timestamp()::text)
    );
  end if;

  insert into public.order_events (order_id, event_type, note, details)
  values (
    v_order.id, 'items_edited', 'Edited in Shopify',
    jsonb_build_object('source', 'shopify', 'subtotal_egp', v_subtotal, 'movements', v_movements)
  );

  return jsonb_build_object(
    'result', 'updated',
    'order_id', v_order.id,
    'order_number', v_order.order_number,
    'variant_ids', to_jsonb(v_touched)
  );
end;
$function$;
