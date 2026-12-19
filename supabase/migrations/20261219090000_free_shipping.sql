-- ---------------------------------------------------------------------------
-- Free shipping, tracked like an offer (the owner, 2026-12-19).
--
-- With the gift offer over, orders of 2,000 and more ship free: a "Free
-- shipping" discount in Shopify. Shopify reports such an order with its usual
-- fee as shipping, and the fee again among its discounts. Read as before, the
-- CRM would charge the fee for shipping and take it off the goods: the same
-- total, but the product sales 80 short and nothing to say which orders went
-- free.
--
-- Now a discount on the delivery is the fee waived, kept on the order
-- (shipping_discount_egp, and the discount's title): the customer pays no
-- shipping, the goods keep their price. An offer can be a free-shipping one,
-- matched to its discount's title; v_offer_shipping lists its orders with what
-- was waived and what the courier charged us for the parcel on its statement,
-- the real cost. Its budget, if it has one, warns like a gift offer's.
--
-- No order is changed by this migration: no order so far had a discount on
-- its delivery (checked 2026-12-19), so the new figures start at nothing.
-- ---------------------------------------------------------------------------

alter table public.orders
  add column if not exists shipping_discount_egp numeric(12, 2) not null default 0,
  add column if not exists shipping_discount_title text;

comment on column public.orders.shipping_discount_egp is
  'The delivery fee waived by a discount on the shipping (free shipping). shipping_egp is what the customer pays after it.';

alter table public.offers
  add column if not exists kind text not null default 'gift'
    check (kind in ('gift', 'free_shipping'));

comment on column public.offers.kind is
  'gift: a piece given free, counted per gift. free_shipping: the delivery fee waived, counted per order.';

-- The delivery on a Shopify order: what the customer pays for it (null when
-- the payload has no shipping lines), the fee waived by discounts on it, and
-- those discounts' titles.
create or replace function public.shopify_shipping(p_payload jsonb)
returns jsonb
language sql
immutable
set search_path = public, pg_temp
as $$
  with lines as (
    select greatest(coalesce(nullif(s ->> 'price', '')::numeric, 0), 0) as price,
           least(
             greatest(coalesce(nullif(s ->> 'price', '')::numeric, 0), 0),
             greatest(coalesce(
               (select sum(nullif(a ->> 'amount', '')::numeric)
                  from jsonb_array_elements(coalesce(s -> 'discount_allocations', '[]'::jsonb)) a),
               coalesce(nullif(s ->> 'price', '')::numeric, 0)
                 - coalesce(nullif(s ->> 'discounted_price', '')::numeric, nullif(s ->> 'price', '')::numeric, 0)
             ), 0)
           ) as waived
      from jsonb_array_elements(
             case when jsonb_typeof(p_payload -> 'shipping_lines') = 'array'
                  then p_payload -> 'shipping_lines' else '[]'::jsonb end) s
     where coalesce(s ->> 'is_removed', 'false') <> 'true'
  )
  select jsonb_build_object(
    'paid', case when jsonb_typeof(p_payload -> 'shipping_lines') = 'array'
                 then round((select coalesce(sum(price - waived), 0) from lines), 2) end,
    'waived', round((select coalesce(sum(waived), 0) from lines), 2),
    'title', (
      select string_agg(distinct btrim(coalesce(nullif(a ->> 'title', ''), nullif(a ->> 'code', ''), a ->> 'description')), ' | ')
        from jsonb_array_elements(coalesce(p_payload -> 'discount_applications', '[]'::jsonb)) a
       where a ->> 'target_type' = 'shipping_line'
         and (select coalesce(sum(waived), 0) from lines) > 0
    )
  );
$$;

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

  update public.orders
     set subtotal_egp = round(v_subtotal, 2),
         discount_egp = v_discount,
         total_egp    = greatest(round(v_subtotal - v_discount, 2), 0),
         shopify_discounts_egp = public.shopify_order_discounts(p_payload),
         shipping_discount_egp = (v_free_ship ->> 'waived')::numeric,
         shipping_discount_title = v_free_ship ->> 'title'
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
          or (v_new_disc = v_order.discount_egp and v_ship_disc = v_order.shipping_discount_egp)) then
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
           shipping_discount_egp = v_ship_disc,
           shipping_discount_title = v_free_ship ->> 'title'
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
         shipping_discount_egp = v_ship_disc,
         shipping_discount_title = v_free_ship ->> 'title'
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


CREATE OR REPLACE FUNCTION public.sync_offer_gifts_for_shopify_order(p_shopify_order_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_payload  jsonb;
  v_order    public.orders;
  v_day      date;
  v_offer    public.offers;
  v_indexes  int[];
  v_value    numeric(12, 2);
  v_line_sku text;
  v_line_ttl text;
  v_line_id  uuid;
  v_matched  uuid[] := '{}';
begin
  select * into v_order from public.orders where shopify_order_id = p_shopify_order_id;
  if not found then
    return;
  end if;

  -- Newest by Shopify's own clock: webhooks can arrive out of order.
  select payload into v_payload
    from public.webhook_events
   where topic like 'orders/%'
     and payload ->> 'id' = p_shopify_order_id::text
     and payload ? 'line_items'
   order by (payload ->> 'updated_at')::timestamptz desc nulls last, received_at desc
   limit 1;
  if v_payload is null then
    return;
  end if;

  v_day := (v_order.created_at at time zone 'Africa/Cairo')::date;

  for v_offer in
    select * from public.offers
     where shopify_discount_title is not null
       and kind = 'gift'
       and v_day >= starts_on
       and (ends_on is null or v_day <= ends_on)
  loop
    select array_agg(d.ordinality - 1)
      into v_indexes
      from jsonb_array_elements(coalesce(v_payload -> 'discount_applications', '[]'::jsonb)) with ordinality d
     where lower(btrim(d.value ->> 'title')) = lower(btrim(v_offer.shopify_discount_title));

    continue when v_indexes is null;

    select coalesce(sum((a ->> 'amount')::numeric), 0)
      into v_value
      from jsonb_array_elements(v_payload -> 'line_items') li,
           jsonb_array_elements(coalesce(li -> 'discount_allocations', '[]'::jsonb)) a
     where (a ->> 'discount_application_index')::int = any (v_indexes);

    continue when v_value <= 0;

    v_matched := v_matched || v_offer.id;

    -- The gift piece: the one line that carries (almost) all of it. A
    -- discount spread over every line names none.
    v_line_sku := null;
    v_line_ttl := null;
    v_line_id  := null;
    select li ->> 'sku', li ->> 'title'
      into v_line_sku, v_line_ttl
      from jsonb_array_elements(v_payload -> 'line_items') li
     where (select coalesce(sum((a ->> 'amount')::numeric), 0)
              from jsonb_array_elements(coalesce(li -> 'discount_allocations', '[]'::jsonb)) a
             where (a ->> 'discount_application_index')::int = any (v_indexes)) >= v_value * 0.99
     limit 1;

    if v_line_sku is not null then
      select id into v_line_id
        from public.order_line_items
       where order_id = v_order.id and sku = v_line_sku
       order by created_at
       limit 1;
    end if;

    -- In place: the value follows Shopify; the piece too, unless one was
    -- named by hand. A gift added by hand for this offer stays as it is.
    update public.order_offer_gifts
       set value_egp          = v_value,
           order_line_item_id = case when piece_by_hand then order_line_item_id else v_line_id end,
           gift_title         = case when piece_by_hand then gift_title else v_line_ttl end
     where order_id = v_order.id and offer_id = v_offer.id and source = 'shopify';

    if not found then
      insert into public.order_offer_gifts (offer_id, order_id, order_line_item_id, gift_title, value_egp, source, created_by)
      values (v_offer.id, v_order.id, v_line_id, v_line_ttl, v_value, 'shopify', null)
      on conflict (offer_id, order_id) do nothing;
    end if;
  end loop;

  -- Shopify no longer carries the discount: the gift was taken away.
  delete from public.order_offer_gifts
   where order_id = v_order.id and source = 'shopify' and not (offer_id = any (v_matched));
end;
$function$;


CREATE OR REPLACE FUNCTION public.sync_offer_gifts(p_offer_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_offer public.offers;
  v_id    bigint;
  v_count integer := 0;
begin
  select * into v_offer from public.offers where id = p_offer_id;
  -- Free shipping gives no gift: its orders are read off the orders.
  if not found or v_offer.kind <> 'gift' then
    return 0;
  end if;

  for v_id in
    select distinct (payload ->> 'id')::bigint
      from public.webhook_events
     where topic like 'orders/%'
       and payload ? 'line_items'
       and (payload ->> 'id') ~ '^\d+$'
       and received_at >= (v_offer.starts_on - 1)::timestamp at time zone 'Africa/Cairo'
  loop
    perform public.sync_offer_gifts_for_shopify_order(v_id);
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$function$;


CREATE OR REPLACE FUNCTION public.add_offer_gift(p_order_id uuid, p_offer_id uuid, p_value_egp numeric, p_gift_title text DEFAULT NULL::text, p_note text DEFAULT NULL::text)
 RETURNS order_offer_gifts
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_gift public.order_offer_gifts;
  v_line uuid;
begin
  if not (public.has_permission('orders.edit') or public.is_service_request()) then
    raise exception 'You may not add offer gifts' using errcode = 'insufficient_privilege';
  end if;

  if p_value_egp is null or p_value_egp <= 0 then
    raise exception 'A gift is worth more than nothing' using errcode = 'invalid_parameter_value';
  end if;

  if not exists (select 1 from public.offers where id = p_offer_id and kind = 'gift') then
    raise exception 'Only a gift offer takes gifts' using errcode = 'invalid_parameter_value', hint = 'not_gift_offer';
  end if;

  if exists (select 1 from public.order_offer_gifts where order_id = p_order_id and offer_id = p_offer_id) then
    raise exception 'This order already has this offer''s gift'
      using errcode = 'unique_violation', hint = 'already_gift';
  end if;

  -- The gift piece, when one line of the order is called what was typed.
  if nullif(btrim(p_gift_title), '') is not null then
    select id into v_line
      from public.order_line_items
     where order_id = p_order_id and lower(title) = lower(btrim(p_gift_title))
     order by created_at
     limit 1;
  end if;

  insert into public.order_offer_gifts (offer_id, order_id, order_line_item_id, gift_title, value_egp, source, note)
  values (p_offer_id, p_order_id, v_line, nullif(btrim(p_gift_title), ''), p_value_egp, 'manual', nullif(btrim(p_note), ''))
  returning * into v_gift;

  return v_gift;
end;
$function$;

-- --- An offer is a gift one or a free-shipping one ---------------------------

drop function if exists public.save_offer(uuid, text, text, numeric, date, date, boolean, integer);

create or replace function public.save_offer(
  p_id                     uuid,
  p_name                   text,
  p_shopify_discount_title text,
  p_budget_egp             numeric,
  p_starts_on              date,
  p_ends_on                date default null,
  p_is_active              boolean default true,
  p_warn_at_pct            integer default 80,
  p_kind                   text default null
)
returns public.offers
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_offer public.offers;
begin
  if not (public.has_permission('products.manage') or public.is_service_request()) then
    raise exception 'You may not manage offers' using errcode = 'insufficient_privilege';
  end if;

  if p_kind is not null and p_kind not in ('gift', 'free_shipping') then
    raise exception 'An offer is a gift or free shipping' using errcode = 'invalid_parameter_value';
  end if;

  if p_id is null then
    insert into public.offers (name, shopify_discount_title, budget_egp, starts_on, ends_on, is_active, warn_at_pct, kind)
    values (btrim(p_name), nullif(btrim(p_shopify_discount_title), ''), p_budget_egp, p_starts_on, p_ends_on,
            coalesce(p_is_active, true), coalesce(p_warn_at_pct, 80), coalesce(p_kind, 'gift'))
    returning * into v_offer;
  else
    -- What it counts cannot change once it has counted something.
    if p_kind is not null and exists (
         select 1 from public.offers f
          where f.id = p_id and f.kind <> p_kind
            and exists (select 1 from public.order_offer_gifts g where g.offer_id = f.id))
    then
      raise exception 'This offer has gifts; it cannot become another kind'
        using errcode = 'invalid_parameter_value', hint = 'kind_locked';
    end if;

    update public.offers
       set name                   = btrim(p_name),
           shopify_discount_title = nullif(btrim(p_shopify_discount_title), ''),
           budget_egp             = p_budget_egp,
           starts_on              = p_starts_on,
           ends_on                = p_ends_on,
           is_active              = coalesce(p_is_active, is_active),
           warn_at_pct            = coalesce(p_warn_at_pct, warn_at_pct),
           kind                   = coalesce(p_kind, kind)
     where id = p_id
    returning * into v_offer;
    if not found then
      raise exception 'Offer % not found', p_id using errcode = 'no_data_found';
    end if;
  end if;

  -- What Shopify already sent under its title, counted now.
  perform public.sync_offer_gifts(v_offer.id);
  return v_offer;
end;
$$;

revoke execute on function public.save_offer(uuid, text, text, numeric, date, date, boolean, integer, text) from public, anon;
grant execute on function public.save_offer(uuid, text, text, numeric, date, date, boolean, integer, text) to authenticated, service_role;

-- --- The orders a free-shipping offer covered --------------------------------

create or replace view public.v_offer_shipping
with (security_invoker = on) as
select
  f.id                                             as offer_id,
  f.name                                           as offer_name,
  o.id                                             as order_id,
  o.order_number,
  (o.created_at at time zone 'Africa/Cairo')::date as ordered_on,
  coalesce(o.ship_name, c.full_name)               as customer_name,
  o.subtotal_egp - o.discount_egp                  as goods_egp,
  o.shipping_discount_egp                          as waived_egp,
  o.shipping_discount_title                        as discount_title,
  -- What the courier charged us for the parcel, once its statement is in.
  fee.fee_egp                                      as courier_fee_egp,
  o.fulfillment_status::text                       as fulfillment_status,
  o.payment_status::text                           as payment_status,
  case
    when o.cancelled_at is not null or o.fulfillment_status = 'cancelled' then 'cancelled'
    when o.fulfillment_status in ('return_in_transit', 'returned') then 'returned'
    when o.payment_status = 'paid' then 'paid'
    else 'pending'
  end                                              as state
from public.offers f
join public.orders o
  on o.shipping_discount_egp > 0
 and (o.created_at at time zone 'Africa/Cairo')::date >= f.starts_on
 and (f.ends_on is null or (o.created_at at time zone 'Africa/Cairo')::date <= f.ends_on)
 and (f.shopify_discount_title is null
      or exists (select 1 from unnest(string_to_array(o.shipping_discount_title, ' | ')) t
                  where lower(btrim(t)) = lower(btrim(f.shopify_discount_title))))
left join public.customers c on c.id = o.customer_id
left join lateral (
  select sum(sl.fee_egp) as fee_egp from public.settlement_lines sl where sl.order_id = o.id
) fee on true
where f.kind = 'free_shipping';

comment on view public.v_offer_shipping is
  'Each order a free-shipping offer covered: the fee waived, and what the courier charged us for it. '
  'Pending or paid count against the budget; cancelled or returned did not ship free to a customer who kept it.';

-- As before, for either kind: a free-shipping offer counts the fees it waived
-- where a gift offer counts gifts. Two figures at the end for free shipping.
create or replace view public.v_offer_budget
with (security_invoker = on) as
with given as (
  select g.offer_id, g.id::text as id, g.value_egp, g.state, null::numeric as fee_egp
    from public.v_offer_gifts g
  union all
  select s.offer_id, s.order_id::text, s.waived_egp, s.state, s.courier_fee_egp
    from public.v_offer_shipping s
)
select
  f.id                                                                      as offer_id,
  f.name,
  f.shopify_discount_title,
  f.budget_egp,
  f.starts_on,
  f.ends_on,
  f.is_active,
  f.warn_at_pct,
  coalesce(sum(g.value_egp) filter (where g.state in ('pending', 'paid')), 0) as used_egp,
  coalesce(sum(g.value_egp) filter (where g.state = 'pending'), 0)           as pending_egp,
  coalesce(sum(g.value_egp) filter (where g.state = 'paid'), 0)              as paid_egp,
  f.budget_egp - coalesce(sum(g.value_egp) filter (where g.state in ('pending', 'paid')), 0)
                                                                            as left_egp,
  count(g.id) filter (where g.state in ('pending', 'paid'))::integer         as gifts,
  count(g.id) filter (where g.state in ('cancelled', 'returned'))::integer   as gifts_back,
  -- The dearest gift given so far: when less than that is left, the budget
  -- cannot take another.
  coalesce(max(g.value_egp), 0)                                             as top_gift_egp,
  f.kind,
  -- Free shipping: what the courier charged for those parcels, on statements so far.
  coalesce(sum(g.fee_egp), 0)                                               as courier_fees_egp
from public.offers f
left join given g on g.offer_id = f.id
group by f.id;

grant select on public.v_offer_shipping, public.v_offer_budget to authenticated;
