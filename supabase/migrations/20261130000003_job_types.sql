-- D-29: a PO line may say what type of work it is; the type names a workflow template, which the
-- planner is offered when creating a job. Only an offer: the planner confirms it, may pick another,
-- and edits the job's steps freely. The template itself never changes.
create table app.job_types (
  id           uuid primary key default gen_random_uuid(),
  tenant_id    uuid not null default app.tenant_id() references app.tenants on delete cascade,
  name         text not null check (length(trim(name)) between 1 and 100),
  template_id  uuid,                              -- null = no template offered
  is_active    boolean not null default true,     -- retired types stay on old POs
  created_at   timestamptz not null default now(),
  created_by   uuid default auth.uid(),
  updated_at   timestamptz not null default now(),
  updated_by   uuid,
  unique (tenant_id, id),
  unique (tenant_id, name),
  foreign key (tenant_id, template_id) references app.workflow_templates (tenant_id, id) on delete set null (template_id)
);
create index on app.job_types (tenant_id, template_id);

-- Same people as templates (D-16) and PO intake (D-17). No delete: types are retired.
select app.apply_tenant_policies('app.job_types', '{admin,manager,supervisor}');
select app.add_standard_triggers('app.job_types');

alter table app.sales_order_items
  add column job_type_id uuid,
  add foreign key (tenant_id, job_type_id) references app.job_types (tenant_id, id);
create index on app.sales_order_items (tenant_id, job_type_id);
-- Reading is granted column by column there (D-25).
grant select (job_type_id) on app.sales_order_items to authenticated;
