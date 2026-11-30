-- Security fix: reopening or cancelling a PO looked for jobs without a lock, and creating a job read
-- the PO's status without one, so both could succeed at once and leave a draft (editable) or cancelled
-- PO with a live job. They now wait for each other. Otherwise unchanged from 20261029000001.
create or replace function app.jobs_guard() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if app.in_command() then
    return coalesce(new, old);
  end if;
  if tg_op = 'INSERT' then
    perform 1 from app.sales_orders
    where id = new.sales_order_id and tenant_id = new.tenant_id and status in ('confirmed', 'in_progress')
    for share;
    if not found then
      perform app.fail('job.order_not_confirmed');
    end if;
    return new;
  end if;
  if old.status <> 'planning' then
    perform app.fail('job.not_planning');
  end if;
  if tg_op = 'UPDATE' and (new.status is distinct from old.status or new.job_no is distinct from old.job_no
                           or new.sales_order_id is distinct from old.sales_order_id) then
    perform app.fail('job.status_via_api');
  end if;
  if tg_op = 'UPDATE' then
    new.version := old.version + 1;
  end if;
  return coalesce(new, old);
end
$$;

create or replace function api.reopen_sales_order(p_order uuid) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_rows int;
begin
  perform app.require_role('admin', 'manager');
  -- A job being created holds a share lock on the PO: wait for it, then look.
  perform 1 from app.sales_orders where id = p_order and tenant_id = app.tenant_id() for update;
  if not found then
    perform app.fail('order.not_reopenable');
  end if;
  if exists (select 1 from app.jobs where sales_order_id = p_order and status <> 'cancelled') then
    perform app.fail('order.has_jobs');
  end if;
  perform set_config('app.bypass_order_guard', 'on', true);
  update app.sales_orders
  set status = 'draft', confirmed_at = null, confirmed_by = null
  where id = p_order and tenant_id = app.tenant_id() and status = 'confirmed';
  get diagnostics v_rows = row_count;
  perform set_config('app.bypass_order_guard', 'off', true);
  if v_rows = 0 then
    perform app.fail('order.not_reopenable');
  end if;
end
$$;

create or replace function api.cancel_sales_order(p_order uuid, p_reason text) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_rows int;
begin
  perform app.require_role('admin', 'manager');
  if coalesce(length(trim(p_reason)), 0) = 0 then
    perform app.fail('order.reason_required');
  end if;
  -- A job being created holds a share lock on the PO: wait for it, then look.
  perform 1 from app.sales_orders where id = p_order and tenant_id = app.tenant_id() for update;
  if not found then
    perform app.fail('order.not_cancellable');
  end if;
  if exists (select 1 from app.jobs where sales_order_id = p_order and status <> 'cancelled') then
    perform app.fail('order.has_jobs');
  end if;
  perform set_config('app.bypass_order_guard', 'on', true);
  update app.sales_orders
  set status = 'cancelled', note = concat_ws(E'\n', note, 'ยกเลิก: ' || trim(p_reason))
  where id = p_order and tenant_id = app.tenant_id() and status in ('draft', 'confirmed');
  get diagnostics v_rows = row_count;
  perform set_config('app.bypass_order_guard', 'off', true);
  if v_rows = 0 then
    perform app.fail('order.not_cancellable');
  end if;
end
$$;
