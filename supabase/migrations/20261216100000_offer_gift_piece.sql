-- An offer gift's piece can be named by hand, and keeps the name (the owner,
-- 2026-12-16).
--
-- #1706's gift was a discount typed in Shopify under "WINTER OFFER" and
-- spread over the whole order, so nothing said which piece was the gift.
-- set_offer_gift_piece() names it, for any gift on any order, and the name
-- is kept: reading the order from Shopify again used to delete its gift and
-- make it afresh, which would have lost it. Now the gift read from Shopify
-- is updated in place - its value follows Shopify, its piece follows
-- Shopify unless one was named by hand - and is deleted only when Shopify
-- no longer carries the discount.

alter table public.order_offer_gifts
  add column piece_by_hand boolean not null default false;

comment on column public.order_offer_gifts.piece_by_hand is
  'The gift piece was named in the CRM: reading the order from Shopify again '
  'keeps it.';

create or replace function public.sync_offer_gifts_for_shopify_order(p_shopify_order_id bigint)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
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
$$;

-- Naming the piece that was the gift, on any gift.
create or replace function public.set_offer_gift_piece(p_gift_id uuid, p_order_line_item_id uuid)
returns public.order_offer_gifts
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_gift public.order_offer_gifts;
  v_line public.order_line_items;
begin
  if not (public.has_permission('orders.edit') or public.is_service_request()) then
    raise exception 'You may not change offer gifts' using errcode = 'insufficient_privilege';
  end if;

  select * into v_gift from public.order_offer_gifts where id = p_gift_id for update;
  if not found then
    raise exception 'Gift % not found', p_gift_id using errcode = 'no_data_found';
  end if;

  select * into v_line from public.order_line_items where id = p_order_line_item_id;
  if not found or v_line.order_id <> v_gift.order_id then
    raise exception 'That piece is not on this order' using errcode = 'invalid_parameter_value', hint = 'not_on_order';
  end if;

  update public.order_offer_gifts
     set order_line_item_id = v_line.id,
         gift_title         = v_line.title,
         piece_by_hand      = true
   where id = p_gift_id
  returning * into v_gift;

  return v_gift;
end;
$$;

revoke execute on function public.set_offer_gift_piece(uuid, uuid) from public, anon;
grant execute on function public.set_offer_gift_piece(uuid, uuid) to authenticated, service_role;
