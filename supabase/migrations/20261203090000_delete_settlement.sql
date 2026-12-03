-- A statement can be deleted (the owner, 2026-12-03): one started by
-- mistake, or entered twice.
--
-- Only while it is open. A reviewed statement marked its delivered orders
-- paid; it is reopened first - a deliberate second step - and then deleted.
-- Deleting takes back every payment its lines made, exactly as taking one
-- line off does (unpay_settlement_line): an order this statement marked paid
-- is unpaid again and waits for the statement that really pays it; an order
-- paid any other way is left alone. Its lines go with it.

create or replace function public.delete_settlement(p_settlement_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_settlement public.courier_settlements;
  v_line       public.settlement_lines;
begin
  if not (public.is_admin() or public.has_permission('settlements.manage') or public.is_service_request()) then
    raise exception 'Only an admin or stock manager may delete a settlement'
      using errcode = 'insufficient_privilege';
  end if;

  select * into v_settlement
    from public.courier_settlements where id = p_settlement_id for update;

  if not found then
    raise exception 'Settlement % not found', p_settlement_id using errcode = 'no_data_found';
  end if;

  if v_settlement.status <> 'draft' then
    raise exception 'Settlement % has been reviewed; reopen it before deleting it', v_settlement.reference
      using errcode = 'check_violation', hint = 'settlement_reviewed';
  end if;

  for v_line in
    select * from public.settlement_lines where settlement_id = p_settlement_id and marked_paid
  loop
    perform public.unpay_settlement_line(v_line);
  end loop;

  delete from public.courier_settlements where id = p_settlement_id;
end;
$$;

comment on function public.delete_settlement(uuid) is
  'Deletes an open statement and its lines, unpaying every order its review '
  'had marked paid. A reviewed statement must be reopened first.';

revoke execute on function public.delete_settlement(uuid) from public, anon;
grant execute on function public.delete_settlement(uuid) to authenticated, service_role;
