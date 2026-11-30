-- Low findings of the security reviews.

-- 1. Free text on a delivery note has a limit, so one note cannot slow down the list and the audit log.
create function app.check_delivery_text(p_receiver text, p_address text, p_note text) returns void
language plpgsql immutable
set search_path = ''
as $$
begin
  if length(p_receiver) > 200 or length(p_address) > 1000 or length(p_note) > 1000 then
    perform app.fail('delivery.text_too_long');
  end if;
end
$$;
revoke execute on function app.check_delivery_text(text, text, text) from public, anon, authenticated;

-- Otherwise unchanged from 20261130000002.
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
  perform app.check_delivery_text(p_receiver, null, p_note);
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

-- 2. Changing the shop's time zone back and forth no longer walks an old date backwards.
create or replace function api.update_delivery(
  p_delivery uuid, p_delivered_at timestamptz, p_receiver text, p_address text, p_note text
) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_old app.deliveries;
begin
  perform app.require_role('admin', 'manager', 'supervisor');
  perform app.require_module('delivery');
  if p_delivered_at is null then
    perform app.fail('delivery.date_required');
  end if;
  select * into v_old from app.deliveries
  where id = p_delivery and tenant_id = app.tenant_id() for update;
  if not found then
    perform app.fail('delivery.not_found');
  end if;
  -- Keeping the date it already has is fine, however old: only the other details change. The exact
  -- moment, not the day: what day it falls on depends on the shop's time zone, which an admin can change.
  if p_delivered_at <> v_old.delivered_at then
    perform app.check_delivery_date(p_delivered_at);
  end if;
  -- Text that is already there may stay, such as a long address copied from the PO.
  perform app.check_delivery_text(
    case when p_receiver is distinct from v_old.receiver_name then p_receiver end,
    case when p_address is distinct from v_old.address then p_address end,
    case when p_note is distinct from v_old.note then p_note end);
  update app.deliveries
  set delivered_at = p_delivered_at, receiver_name = nullif(trim(p_receiver), ''),
      address = nullif(trim(p_address), ''), note = nullif(trim(p_note), '')
  where id = p_delivery;
end
$$;

-- 3. A draft PO is deleted together with its lines (its policy always allowed it, but the guard of the
-- lines saw no PO any more and refused). Otherwise unchanged from 20261130000005.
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
    -- Lines going with their PO: deleting a PO is checked on the PO itself.
    if tg_op = 'DELETE' and not found then
      return old;
    end if;
    if v_drafts <> (select count(distinct coalesce(x, '00000000-0000-0000-0000-000000000000')) from unnest(v_ids) x) then
      perform app.fail('order.not_draft');
    end if;
  end if;
  return coalesce(new, old);
end
$$;
