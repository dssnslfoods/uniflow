-- Security fix: the line guard read the PO's status without a lock, so an edit still in progress
-- could land on a PO confirmed meanwhile. It now share-locks every PO it checks: confirm, reopen and
-- cancel wait for line writes in progress, and a write that waited for a confirm sees the new status.
-- Share locks do not block each other, so several people can edit a draft at once.
-- Otherwise as 20261130000004: both the old and the new PO must be drafts.
create or replace function app.sales_order_items_guard() returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_ids    uuid[];
  v_drafts int := 0;
  v_status app.sales_order_status;
begin
  if current_setting('app.bypass_order_guard', true) is distinct from 'on' then
    v_ids := case tg_op
               when 'INSERT' then array[new.sales_order_id]
               when 'DELETE' then array[old.sales_order_id]
               else array[old.sales_order_id, new.sales_order_id]
             end;
    -- In id order within a row; one statement moving several lines may still meet a deadlock, which Postgres resolves.
    for v_status in
      select status from app.sales_orders where id = any (v_ids) order by id for share
    loop
      if v_status = 'draft' then
        v_drafts := v_drafts + 1;
      end if;
    end loop;
    if v_drafts <> (select count(distinct coalesce(x, '00000000-0000-0000-0000-000000000000')) from unnest(v_ids) x) then
      perform app.fail('order.not_draft');
    end if;
  end if;
  return coalesce(new, old);
end
$$;
