-- Security fix: the line guard looked only at the destination PO on UPDATE, so a supervisor could move a
-- line out of a confirmed PO into a draft (direct REST update of sales_order_id) and then change its price
-- or quantity without the admin/manager-only reopen. Both the old and the new PO must now be drafts.
-- INSERT and DELETE are unchanged; api.* still opens the guard with app.bypass_order_guard.
create or replace function app.sales_order_items_guard() returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_status app.sales_order_status;
begin
  if current_setting('app.bypass_order_guard', true) is distinct from 'on' then
    if tg_op <> 'INSERT' then
      select status into v_status from app.sales_orders where id = old.sales_order_id;
      if v_status is distinct from 'draft' then
        perform app.fail('order.not_draft');
      end if;
    end if;
    if tg_op <> 'DELETE' and (tg_op = 'INSERT' or new.sales_order_id is distinct from old.sales_order_id) then
      select status into v_status from app.sales_orders where id = new.sales_order_id;
      if v_status is distinct from 'draft' then
        perform app.fail('order.not_draft');
      end if;
    end if;
  end if;
  return coalesce(new, old);
end
$$;
