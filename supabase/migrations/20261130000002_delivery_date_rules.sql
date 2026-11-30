-- D-28: the date on a delivery note cannot be before today (the shop's own calendar day), when it
-- is issued or when it is changed. A far-off or infinite date is refused too: browsers cannot
-- format it, which would break the whole list.
create function app.check_delivery_date(p_at timestamptz) returns void
language plpgsql stable
set search_path = ''
as $$
declare
  v_tz text := app.tenant_tz(app.tenant_id());
begin
  if not isfinite(p_at) or (p_at at time zone v_tz)::date > date '2099-12-31' then
    perform app.fail('delivery.date_invalid');
  end if;
  if (p_at at time zone v_tz)::date < (now() at time zone v_tz)::date then
    perform app.fail('delivery.date_past');
  end if;
end
$$;
revoke execute on function app.check_delivery_date(timestamptz) from public, anon, authenticated;

-- Unchanged from 20261110000001 but for the date check.
create or replace function api.create_delivery(
  p_sales_order uuid, p_items jsonb, p_receiver text default null, p_note text default null,
  p_delivered_at timestamptz default null
) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_so    app.sales_orders;
  v_id    uuid;
  v_item  jsonb;
  v_job   app.jobs;
  v_total numeric;
begin
  perform app.require_role('admin', 'manager', 'supervisor');
  perform app.require_module('delivery');
  -- No date means now.
  if p_delivered_at is not null then
    perform app.check_delivery_date(p_delivered_at);
  end if;
  select * into v_so from app.sales_orders where id = p_sales_order and tenant_id = app.tenant_id() for update;
  if not found then
    perform app.fail('order.not_found');
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    perform app.fail('delivery.no_items');
  end if;

  insert into app.deliveries (doc_no, sales_order_id, delivered_at, receiver_name, address, note)
  values (app.next_doc_no('DO'), p_sales_order, coalesce(p_delivered_at, now()), nullif(trim(p_receiver), ''),
          v_so.delivery_info ->> 'address', nullif(trim(p_note), ''))
  returning id into v_id;

  perform set_config('app.in_command', 'on', true);
  for v_item in select * from jsonb_array_elements(p_items) loop
    continue when coalesce((v_item ->> 'qty')::numeric, 0) <= 0;
    select * into v_job from app.jobs where id = (v_item ->> 'job_id')::uuid and sales_order_id = p_sales_order for update;
    if not found then
      perform app.fail('delivery.job_not_in_order');
    end if;
    if v_job.status not in ('ready_to_deliver', 'partially_delivered') then
      perform app.fail('delivery.job_not_ready');
    end if;
    insert into app.delivery_items (tenant_id, delivery_id, job_id, qty)
    values (v_so.tenant_id, v_id, v_job.id, (v_item ->> 'qty')::numeric);

    select coalesce(sum(qty), 0) into v_total from app.delivery_items where job_id = v_job.id;
    if v_total > v_job.qty then
      perform app.fail('delivery.over_qty');
    end if;
    if v_total > app.job_good_qty(v_job.id) then
      perform app.fail('delivery.over_good');
    end if;
    update app.jobs
    set status = case when v_total >= qty then 'completed' else 'partially_delivered' end::app.job_status,
        version = version + 1
    where id = v_job.id;
    perform app.log_job(v_job.id, 'delivered', jsonb_build_object('delivery_id', v_id, 'qty', (v_item ->> 'qty')::numeric));
  end loop;

  if not exists (select 1 from app.delivery_items where delivery_id = v_id) then
    perform app.fail('delivery.no_items');
  end if;

  -- The PO is delivered when every live job is complete (FR-9.3).
  if not exists (select 1 from app.jobs where sales_order_id = p_sales_order and status not in ('completed', 'cancelled')) then
    perform set_config('app.bypass_order_guard', 'on', true);
    update app.sales_orders set status = 'delivered' where id = p_sales_order;
    perform set_config('app.bypass_order_guard', 'off', true);
  end if;
  perform set_config('app.in_command', 'off', true);
  return v_id;
end
$$;

create or replace function api.update_delivery(
  p_delivery uuid, p_delivered_at timestamptz, p_receiver text, p_address text, p_note text
) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_tz  text := app.tenant_tz(app.tenant_id());
  v_old timestamptz;
begin
  perform app.require_role('admin', 'manager', 'supervisor');
  perform app.require_module('delivery');
  if p_delivered_at is null then
    perform app.fail('delivery.date_required');
  end if;
  select delivered_at into v_old from app.deliveries
  where id = p_delivery and tenant_id = app.tenant_id() for update;
  if not found then
    perform app.fail('delivery.not_found');
  end if;
  -- Keeping the day it already has is fine, however old: only the other details change.
  if not isfinite(p_delivered_at) or (p_delivered_at at time zone v_tz)::date <> (v_old at time zone v_tz)::date then
    perform app.check_delivery_date(p_delivered_at);
  end if;
  update app.deliveries
  set delivered_at = p_delivered_at, receiver_name = nullif(trim(p_receiver), ''),
      address = nullif(trim(p_address), ''), note = nullif(trim(p_note), '')
  where id = p_delivery;
end
$$;
