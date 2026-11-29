-- PO comment thread (docs/design/po-comments-design.md, owner decisions 2026-11-29).
-- Several people discuss a sales order; each comment shows its author and time. Comments do not
-- change the order, so they are allowed in every status. Read and post: admin, executive, manager,
-- supervisor (Staff never sees POs, D-25). Delete (soft): the author, or an admin/manager.
-- No edit in v1. All access goes through api.*; the table has no direct grants, so the body of a
-- deleted comment never leaves the database through PostgREST.
-- Also: sales_orders.po_file_name keeps the original name of the attached PO file.

-- Original file name of the attached PO (decision #9). Old rows stay null; the UI then shows the
-- name from po_file_path. Like every other header field it is editable only on drafts: the
-- existing app.sales_orders_guard trigger blocks any update of a non-draft order outside api.*,
-- and the draft RLS (tenant_update, admin/manager/supervisor) already covers new columns. A draft
-- may also drop its saved file by setting po_file_path/po_file_name to null (decision #8).
alter table app.sales_orders add column po_file_name text
  check (po_file_name is null or length(po_file_name) <= 255);

create table app.sales_order_comments (
  id              uuid primary key default gen_random_uuid(),
  tenant_id       uuid not null default app.tenant_id() references app.tenants on delete cascade,
  sales_order_id  uuid not null,
  body            text not null check (length(btrim(body)) between 1 and 2000),
  author_id       uuid default auth.uid() references auth.users on delete set null,  -- null = user deleted
  created_at      timestamptz not null default now(),
  deleted_at      timestamptz,
  deleted_by      uuid,
  unique (tenant_id, id),
  -- Deleting a draft order removes its thread too (decision #6).
  foreign key (tenant_id, sales_order_id) references app.sales_orders (tenant_id, id) on delete cascade
);
create index on app.sales_order_comments (tenant_id, sales_order_id, created_at);

alter table app.sales_order_comments enable row level security;
-- Defense in depth only: authenticated has no table privileges at all (reads go through
-- api.list_order_comments, which masks deleted bodies).
create policy tenant_read on app.sales_order_comments for select to authenticated
  using (tenant_id = app.tenant_id() and app.has_role('admin', 'executive', 'manager', 'supervisor'));
revoke all on app.sales_order_comments from public, anon, authenticated;

select audit.enable('app.sales_order_comments');

-- Commands -------------------------------------------------------------------

-- Oldest first. author_name is read past profiles_read so people who left the shop keep their
-- name on the thread.
create function api.list_order_comments(p_order uuid)
returns table (
  id uuid, body text, author_id uuid, author_name text,
  created_at timestamptz, deleted_at timestamptz, can_delete boolean
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_mod boolean;
begin
  perform app.require_role('admin', 'executive', 'manager', 'supervisor');
  if not exists (select 1 from app.sales_orders o where o.id = p_order and o.tenant_id = app.tenant_id()) then
    perform app.fail('order.not_found');
  end if;
  v_mod := app.has_role('admin', 'manager');

  return query
  select c.id,
         case when c.deleted_at is null then c.body end,
         c.author_id,
         coalesce(nullif(btrim(p.full_name), ''), nullif(split_part(u.email::text, '@', 1), '')),
         c.created_at,
         c.deleted_at,
         c.deleted_at is null and (c.author_id = auth.uid() or v_mod)
  from app.sales_order_comments c
  left join auth.users u on u.id = c.author_id
  left join app.profiles p on p.id = c.author_id
  where c.tenant_id = app.tenant_id() and c.sales_order_id = p_order
  order by c.created_at, c.id;
end
$$;

create function api.add_order_comment(p_order uuid, p_body text) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_body text := btrim(coalesce(p_body, ''));
  v_id uuid;
begin
  perform app.require_role('admin', 'executive', 'manager', 'supervisor');
  if not exists (select 1 from app.sales_orders where id = p_order and tenant_id = v_tenant) then
    perform app.fail('order.not_found');
  end if;
  -- Every status takes comments (decision #2).
  if v_body = '' then
    perform app.fail('comment.empty');
  end if;
  if length(v_body) > 2000 then
    perform app.fail('comment.too_long');
  end if;

  insert into app.sales_order_comments (tenant_id, sales_order_id, body, author_id)
  values (v_tenant, p_order, v_body, auth.uid())
  returning id into v_id;
  return v_id;
end
$$;

-- Soft delete: the row and its body stay for the record; the app shows "deleted". Idempotent.
create function api.delete_order_comment(p_comment uuid) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_c app.sales_order_comments;
begin
  perform app.require_role('admin', 'executive', 'manager', 'supervisor');
  select * into v_c from app.sales_order_comments
  where id = p_comment and tenant_id = app.tenant_id()
  for update;
  if not found then
    perform app.fail('comment.not_found');
  end if;
  if v_c.author_id is distinct from auth.uid() and not app.has_role('admin', 'manager') then
    perform app.fail('auth.forbidden');
  end if;
  if v_c.deleted_at is not null then
    return;
  end if;
  update app.sales_order_comments
  set deleted_at = now(), deleted_by = auth.uid()
  where id = p_comment;
end
$$;

revoke execute on function api.list_order_comments(uuid), api.add_order_comment(uuid, text),
  api.delete_order_comment(uuid) from public, anon;
grant execute on function api.list_order_comments(uuid), api.add_order_comment(uuid, text),
  api.delete_order_comment(uuid) to authenticated;
