-- A signed upload URL is checked against RLS when it is issued, then redeemed by Storage as a
-- superuser. A supervisor could ask for one while a PO is a draft and swap its file after it was
-- confirmed; the policies of 20261122000001 never see that write. Triggers fire for every role.
--
-- For an order that is no longer a draft:
--   * its file is never overwritten, renamed or moved in or out, by anyone (no update policy
--     allowed it before either; an admin or manager deletes and uploads instead);
--   * a file is added only on behalf of an active admin or manager of that shop. Storage writes the
--     final row of every upload as a superuser, so the session role says nothing; it stores the
--     uploader (for a signed URL: whoever asked for it) in owner_id.
-- Uploads without an owner (service key, dashboard) are refused: reopen the order first.
--
-- To switch this off: drop function app.po_file_guard() cascade (takes both triggers with it).
create function app.po_file_guard() returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_path   text;
  v_tenant uuid;
  v_status app.sales_order_status;
begin
  if tg_op = 'UPDATE'
     and new.bucket_id is not distinct from old.bucket_id and new.name is not distinct from old.name
     and new.version is not distinct from old.version and new.metadata is not distinct from old.metadata then
    return new;   -- access time and the like
  end if;

  foreach v_path in array case when tg_op = 'UPDATE'
      then array[case when old.bucket_id = 'po-files' then old.name end, case when new.bucket_id = 'po-files' then new.name end]
      else array[new.name] end
  loop
    continue when v_path is null
      or split_part(v_path, '/', 2) !~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$';
    -- Share lock, then look at the status: a confirm running at the same moment waits for this write,
    -- or this write waits and sees the order confirmed.
    select o.tenant_id, o.status into v_tenant, v_status from app.sales_orders o
    where o.id = split_part(v_path, '/', 2)::uuid
      and o.tenant_id::text = lower(split_part(v_path, '/', 1))
    for share;
    continue when not found or v_status = 'draft';
    if tg_op = 'INSERT' and exists (
         select 1 from app.memberships m
         where m.tenant_id = v_tenant and m.user_id::text = new.owner_id and m.is_active
           and m.roles && '{admin,manager}'::app.role[]) then
      continue;
    end if;
    raise exception 'order.file_locked' using errcode = '42501';
  end loop;
  return new;
end
$$;
revoke execute on function app.po_file_guard() from public, anon, authenticated;

do $$
begin
  if to_regclass('storage.objects') is null then
    return;
  end if;

  create trigger po_file_guard_insert before insert on storage.objects
    for each row when (new.bucket_id = 'po-files') execute function app.po_file_guard();
  create trigger po_file_guard_update before update on storage.objects
    for each row when (old.bucket_id = 'po-files' or new.bucket_id = 'po-files') execute function app.po_file_guard();
end
$$;
