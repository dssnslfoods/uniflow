-- D-25: the customer's PO file is not for Staff (it shows selling prices). Until now only a UI
-- redirect kept them out: po_files_read checked the shop folder but not the role, and every member
-- could read po_file_path / po_file_name from sales_orders.
-- Release together with the web app that reads sales_order_files_v: older builds select
-- po_file_path from sales_orders, which fails for every role once this migration is in.

-- 1. File name and path: withdrawn column by column, like sales_order_items.unit_price
--    (20261110000001). Staff still reads the rest of the order for job cards. Writes are unchanged.
--    A column added to sales_orders later needs its own `grant select (col) ... to authenticated`.
do $$
declare
  v_cols text;
begin
  select string_agg(quote_ident(column_name), ', ') into v_cols
  from information_schema.columns
  where table_schema = 'app' and table_name = 'sales_orders'
    and column_name not in ('po_file_path', 'po_file_name');
  revoke select on app.sales_orders from authenticated;
  execute format('grant select (%s) on app.sales_orders to authenticated', v_cols);
end
$$;

create view app.sales_order_files_v with (security_barrier = true) as
select o.tenant_id, o.id, o.po_file_path, o.po_file_name
from app.sales_orders o
where o.tenant_id = app.tenant_id() and app.has_role('admin', 'executive', 'manager', 'supervisor');
grant select on app.sales_order_files_v to authenticated;

-- 2. The file itself: createSignedUrl and download both need this select policy.
do $$
begin
  if to_regclass('storage.objects') is null then
    return;
  end if;

  alter policy po_files_read on storage.objects
    using (bucket_id = 'po-files' and (storage.foldername(name))[1] = app.tenant_id()::text
           and app.has_role('admin', 'executive', 'manager', 'supervisor'));
end
$$;
