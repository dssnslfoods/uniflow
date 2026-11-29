-- A confirmed PO keeps its file (owner decision 2026-11-29). sales_orders_guard already freezes
-- po_file_path / po_file_name once an order leaves draft, but a supervisor could still delete the
-- object in Storage, or delete it and upload another under the same path. Supervisors may now only
-- touch files of drafts; admin and manager keep the access they had (a manager can also reopen the
-- order to draft). There is no update policy on po-files, so move and overwrite are already refused.

-- An order's file is always in that order's own folder, under a plain name. Without this a
-- supervisor could attach an alias while in draft ("p%2Epdf", "?x", another folder): the app would
-- open the real object, but the folder check below would not see that the order uses it.
alter table app.sales_orders add constraint sales_orders_po_file_path_check check (
  po_file_path is null
  or po_file_path ~ ('^' || tenant_id::text || '/' || id::text || '/[A-Za-z0-9_-]([A-Za-z0-9 _.()-]*[A-Za-z0-9_()-])?$')
);

-- True when the object sits in the folder of an order that is no longer a draft.
-- The case keeps the uuid cast (which can use the primary key) away from other folder names.
create function app.po_file_locked(p_name text) returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from app.sales_orders o
    where o.tenant_id = app.tenant_id()
      and app.has_role('admin', 'manager', 'supervisor')
      and o.status <> 'draft'
      and o.id = case when split_part(p_name, '/', 2) ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
                      then split_part(p_name, '/', 2)::uuid end
  )
$$;
revoke execute on function app.po_file_locked(text) from public, anon;
grant execute on function app.po_file_locked(text) to authenticated;

do $$
begin
  if to_regclass('storage.objects') is null then
    return;
  end if;

  alter policy po_files_insert on storage.objects
    with check (bucket_id = 'po-files' and (storage.foldername(name))[1] = app.tenant_id()::text
                and (app.has_role('admin', 'manager')
                     or (app.has_role('supervisor') and not app.po_file_locked(name))));
  alter policy po_files_delete on storage.objects
    using (bucket_id = 'po-files' and (storage.foldername(name))[1] = app.tenant_id()::text
           and (app.has_role('admin', 'manager')
                or (app.has_role('supervisor') and not app.po_file_locked(name))));
end
$$;
