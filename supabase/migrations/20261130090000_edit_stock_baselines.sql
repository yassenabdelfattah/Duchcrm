-- A starting balance can be corrected or taken away (the owner, 2026-11-30).
--
-- The first balances typed in were the black puffer jacket's 53, saved as
-- of the moment they were typed - when every one had long been sold - so
-- the tab said all 53 were missing. The count was right; the date was not,
-- and nothing on screen could change either.
--
-- edit_stock_baselines() takes the sizes of one edit at once:
--   a number  the size's balance becomes it (its newest balance is changed
--             in place, and any older ones it had replaced are dropped, so
--             a date moved back cannot bring an old one to the top; a size
--             with none gets one);
--   null      the size's balances are removed - it no longer has one.
-- A date moves every size given to the start of that day in Cairo; left out,
-- each keeps its own. Like the balances themselves it moves no stock.

create or replace function public.edit_stock_baselines(
  p_counts jsonb,
  p_as_of  timestamptz default null,
  p_note   text default null
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_item     jsonb;
  v_variant  uuid;
  v_quantity integer;
  v_newest   uuid;
  v_changed  integer := 0;
begin
  if not (public.has_permission('stock.adjust') or public.is_service_request()) then
    raise exception 'You may not change starting balances' using errcode = 'insufficient_privilege';
  end if;

  if jsonb_typeof(p_counts) <> 'array' or jsonb_array_length(p_counts) = 0 then
    raise exception 'Choose at least one size' using errcode = 'invalid_parameter_value';
  end if;

  if p_as_of is not null and p_as_of > now() then
    raise exception 'A starting balance cannot be in the future' using errcode = 'invalid_parameter_value';
  end if;

  for v_item in select * from jsonb_array_elements(p_counts) loop
    v_variant := (v_item ->> 'variant_id')::uuid;

    if v_item -> 'quantity' is null or jsonb_typeof(v_item -> 'quantity') = 'null' then
      delete from public.stock_baselines where variant_id = v_variant;
      v_changed := v_changed + 1;
      continue;
    end if;

    v_quantity := (v_item ->> 'quantity')::integer;
    if v_quantity < 0 then
      raise exception 'A starting balance is a whole number, zero or more' using errcode = 'invalid_parameter_value';
    end if;

    select id into v_newest
      from public.stock_baselines
     where variant_id = v_variant
     order by as_of desc, created_at desc
     limit 1;

    if v_newest is null then
      insert into public.stock_baselines (variant_id, quantity, as_of, note)
      values (v_variant, v_quantity, coalesce(p_as_of, now()), nullif(trim(p_note), ''));
    else
      update public.stock_baselines
         set quantity = v_quantity,
             as_of    = coalesce(p_as_of, as_of),
             -- Left out keeps the note; sent empty clears it.
             note     = case when p_note is null then note else nullif(trim(p_note), '') end
       where id = v_newest;
      delete from public.stock_baselines where variant_id = v_variant and id <> v_newest;
    end if;
    v_changed := v_changed + 1;
  end loop;

  return v_changed;
end;
$$;

comment on function public.edit_stock_baselines(jsonb, timestamptz, text) is
  'Corrects starting balances: [{variant_id, quantity}] sets a size''s newest '
  'balance, quantity null removes its balances. p_as_of moves them all to that '
  'moment; left out, each keeps its date. Moves no stock.';

revoke execute on function public.edit_stock_baselines(jsonb, timestamptz, text) from public, anon;
grant execute on function public.edit_stock_baselines(jsonb, timestamptz, text) to authenticated, service_role;
