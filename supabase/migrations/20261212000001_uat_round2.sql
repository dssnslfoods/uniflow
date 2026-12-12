-- UAT round 2 (2026-12-12). Each section names the bug it fixes.

-- 1. Saving a draft PO, a planning job or the shift calendar replaced its rows with a delete and an
--    insert sent as separate requests. When the insert failed (a line with no qty, a cleared step
--    quantity, a machine now in maintenance, a shift ending before it starts) the delete had already
--    gone through and the rows were lost. These run the same writes in one transaction.
--    SECURITY INVOKER on purpose: the caller's RLS policies and table guards apply exactly as they
--    did for the direct table writes, so who may save what does not change.

create function api.replace_order_items(p_order uuid, p_items jsonb) returns void
language plpgsql security invoker
set search_path = ''
as $$
begin
  delete from app.sales_order_items where sales_order_id = p_order;
  insert into app.sales_order_items (sales_order_id, line_no, description, spec, qty, uom, unit_price, due_date, note, job_type_id)
  select p_order, e.ord::smallint, x.description, coalesce(x.spec, '{}'::jsonb), x.qty, coalesce(nullif(x.uom, ''), 'ชิ้น'),
         coalesce(x.unit_price, 0), x.due_date, x.note, x.job_type_id
  from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) with ordinality as e(item, ord),
       jsonb_to_record(e.item)
       as x(description text, spec jsonb, qty numeric, uom text, unit_price numeric, due_date date, note text, job_type_id uuid);
end
$$;

-- Planning save. Steps that already exist are updated in place (same id) instead of being deleted
-- and re-inserted, so step notes keep pointing at the right step and the design chat of a job that
-- was sent back to planning is not cascaded away.
create function api.save_job_plan(p_job uuid, p_title text, p_qty numeric, p_lines jsonb, p_steps jsonb) returns void
language plpgsql security invoker
set search_path = ''
as $$
declare
  v_ids uuid[];
begin
  update app.jobs set title = p_title, qty = p_qty where id = p_job;
  if not found then
    perform app.fail('job.not_found');
  end if;

  delete from app.job_order_items where job_id = p_job;
  insert into app.job_order_items (job_id, sales_order_item_id, qty)
  select p_job, x.sales_order_item_id, x.qty
  from jsonb_to_recordset(coalesce(p_lines, '[]'::jsonb)) as x(sales_order_item_id uuid, qty numeric)
  where x.qty > 0;

  select coalesce(array_agg((x ->> 'id')::uuid), '{}') into v_ids
  from jsonb_array_elements(coalesce(p_steps, '[]'::jsonb)) x where x ->> 'id' is not null;

  delete from app.job_steps where job_id = p_job and not (id = any (v_ids));

  update app.job_steps s set
    seq = x.seq, process_id = x.process_id, step_type = x.step_type, machine_id = x.machine_id,
    planned_qty = x.planned_qty, n_up = coalesce(x.n_up, 1), passes = coalesce(x.passes, 1), note = x.note,
    outsourced = coalesce(x.outsourced, false), vendor_id = x.vendor_id, outsource_note = x.outsource_note
  from jsonb_to_recordset(coalesce(p_steps, '[]'::jsonb))
       as x(id uuid, seq int, process_id uuid, step_type app.step_type, machine_id uuid, planned_qty numeric,
            n_up int, passes int, note text, outsourced boolean, vendor_id uuid, outsource_note text)
  where x.id is not null and s.id = x.id and s.job_id = p_job;

  insert into app.job_steps (job_id, seq, process_id, step_type, machine_id, planned_qty, n_up, passes, note,
                             outsourced, vendor_id, outsource_note)
  select p_job, x.seq, x.process_id, x.step_type, x.machine_id, x.planned_qty, coalesce(x.n_up, 1), coalesce(x.passes, 1),
         x.note, coalesce(x.outsourced, false), x.vendor_id, x.outsource_note
  from jsonb_to_recordset(coalesce(p_steps, '[]'::jsonb))
       as x(id uuid, seq int, process_id uuid, step_type app.step_type, machine_id uuid, planned_qty numeric,
            n_up int, passes int, note text, outsourced boolean, vendor_id uuid, outsource_note text)
  where x.id is null;
end
$$;

create function api.replace_shifts(p_calendar uuid, p_shifts jsonb) returns void
language plpgsql security invoker
set search_path = ''
as $$
begin
  delete from app.calendar_shifts where calendar_id = p_calendar;
  insert into app.calendar_shifts (calendar_id, weekday, start_time, end_time)
  select p_calendar, x.weekday, x.start_time, x.end_time
  from jsonb_to_recordset(coalesce(p_shifts, '[]'::jsonb)) as x(weekday smallint, start_time time, end_time time);
end
$$;

revoke execute on function api.replace_order_items(uuid, jsonb), api.save_job_plan(uuid, text, numeric, jsonb, jsonb),
  api.replace_shifts(uuid, jsonb) from public, anon;
grant execute on function api.replace_order_items(uuid, jsonb), api.save_job_plan(uuid, text, numeric, jsonb, jsonb),
  api.replace_shifts(uuid, jsonb) to authenticated;

-- 2. Finishing the last running step moved the job to ready_to_deliver even while it waited for
--    re-approval or was on hold, which skipped the approval. A job is only promoted from production;
--    otherwise approval promotes it once every step is done. Otherwise unchanged from 20261102000001.
create or replace function api.complete_step(p_step uuid, p_good numeric, p_waste numeric default 0, p_reason text default null)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_step      app.job_steps := app.floor_step(p_step);
  v_allow_pct numeric;
  v_waste_pct numeric;
  v_job_done  boolean;
begin
  if v_step.status not in ('in_progress', 'paused') then
    perform app.fail('step.not_running');
  end if;
  if coalesce(p_good, -1) < 0 or coalesce(p_waste, 0) < 0 then
    perform app.fail('step.qty_invalid');
  end if;

  perform set_config('app.in_command', 'on', true);
  update app.job_steps
  set status = 'done', actual_end = now(),
      run_minutes = run_minutes + case when status = 'in_progress'
                                       then extract(epoch from now() - coalesce(resumed_at, now())) / 60 else 0 end,
      resumed_at = null, good_qty = p_good, waste_qty = coalesce(p_waste, 0), version = version + 1
  where id = p_step;
  insert into app.production_logs (tenant_id, job_step_id, action, good_qty, waste_qty, reason, machine_id)
  values (v_step.tenant_id, p_step, 'complete', p_good, coalesce(p_waste, 0), nullif(trim(p_reason), ''), v_step.machine_id);
  perform app.log_job(v_step.job_id, 'step_complete',
    jsonb_build_object('step_id', p_step, 'good', p_good, 'waste', coalesce(p_waste, 0)));

  perform app.refresh_readiness(v_step.job_id);

  v_job_done := false;
  if not exists (select 1 from app.job_steps where job_id = v_step.job_id and status not in ('done', 'skipped')) then
    update app.jobs set status = 'ready_to_deliver', version = version + 1
    where id = v_step.job_id and status = 'in_production';
    v_job_done := found;
    if v_job_done then
      perform app.log_job(v_step.job_id, 'production_finished');
    end if;
  end if;
  perform app.reschedule(v_step.tenant_id);

  select default_running_waste_pct into v_allow_pct from app.processes where id = v_step.process_id;
  v_waste_pct := case when p_good + coalesce(p_waste, 0) > 0
                      then round(coalesce(p_waste, 0) / (p_good + coalesce(p_waste, 0)) * 100, 1) end;
  return jsonb_build_object(
    'job_done', v_job_done,
    'waste_pct', v_waste_pct,
    'waste_over', v_waste_pct is not null and v_waste_pct > coalesce(v_allow_pct, 0) and coalesce(p_waste, 0) > 0,
    'short_by', greatest(v_step.planned_qty - p_good, 0)
  );
end
$$;

-- Approval of a released job whose steps all finished while it waited: straight to ready_to_deliver.
-- Otherwise unchanged from 20261104000001.
create or replace function api.approve_po_plan(p_sales_order uuid, p_jobs uuid[] default null) returns int
language plpgsql security definer
set search_path = ''
as $$
declare
  v_job       record;
  v_submitter uuid;
  v_self_ok   boolean;
  v_count     int := 0;
  v_released  boolean := false;
begin
  perform app.require_role('manager');
  select coalesce((settings ->> 'allow_self_approval')::boolean, false) into v_self_ok
  from app.tenants where id = app.tenant_id();

  perform set_config('app.in_command', 'on', true);
  for v_job in
    select * from app.jobs
    where sales_order_id = p_sales_order and tenant_id = app.tenant_id() and status = 'pending_approval'
      and (p_jobs is null or id = any (p_jobs))
    for update
  loop
    select actor_id into v_submitter from app.approvals
    where entity_id = v_job.id and action = 'submit' order by version desc, created_at desc limit 1;

    if v_submitter = auth.uid() and not v_self_ok then
      perform app.fail('approval.self_approval');
    end if;

    update app.jobs
    set status = case when released_at is not null then 'in_production' else 'approved' end::app.job_status,
        version = version + 1
    where id = v_job.id;
    insert into app.approvals (tenant_id, entity_id, version, action, self_approved)
    values (v_job.tenant_id, v_job.id, v_job.workflow_version, 'approve', v_submitter = auth.uid());
    perform app.log_job(v_job.id, 'approved', jsonb_build_object('self_approved', v_submitter = auth.uid()));

    if v_job.released_at is not null then
      perform app.enqueue_new_steps(v_job.id);
      perform app.refresh_readiness(v_job.id);
      if not exists (select 1 from app.job_steps where job_id = v_job.id and status not in ('done', 'skipped')) then
        update app.jobs set status = 'ready_to_deliver', version = version + 1 where id = v_job.id;
        perform app.log_job(v_job.id, 'production_finished');
      end if;
      v_released := true;
    end if;
    v_count := v_count + 1;
  end loop;

  if v_count = 0 then
    perform app.fail('approval.nothing_pending');
  end if;

  perform set_config('app.bypass_order_guard', 'on', true);
  update app.sales_orders set status = 'in_progress' where id = p_sales_order and status = 'confirmed';
  perform set_config('app.bypass_order_guard', 'off', true);
  if v_released then
    perform app.reschedule(app.tenant_id());
  end if;
  perform set_config('app.in_command', 'off', true);
  return v_count;
end
$$;

-- 3. Cancelling the last live job of an in-progress PO left the PO in progress for good: it could
--    not become delivered, be reopened or be cancelled. The PO now follows the same rule as a
--    delivery (FR-9.3): delivered when its other jobs are complete, back to confirmed when every job
--    is cancelled. Otherwise unchanged from 20261029000001.
create or replace function api.cancel_job(p_job uuid, p_reason text) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_order uuid;
begin
  perform app.require_role('admin', 'manager', 'supervisor');
  if coalesce(length(trim(p_reason)), 0) = 0 then
    perform app.fail('approval.reason_required');
  end if;
  perform set_config('app.in_command', 'on', true);
  update app.jobs set status = 'cancelled', version = version + 1
  where id = p_job and tenant_id = app.tenant_id() and status in ('planning', 'pending_approval', 'approved')
  returning sales_order_id into v_order;
  perform set_config('app.in_command', 'off', true);
  if v_order is null then
    perform app.fail('job.not_cancellable');
  end if;
  perform app.log_job(p_job, 'cancelled', jsonb_build_object('reason', trim(p_reason)));

  if not exists (select 1 from app.jobs where sales_order_id = v_order and status not in ('completed', 'cancelled')) then
    perform set_config('app.bypass_order_guard', 'on', true);
    update app.sales_orders
    set status = case when exists (select 1 from app.jobs where sales_order_id = v_order and status = 'completed')
                      then 'delivered' else 'confirmed' end::app.sales_order_status
    where id = v_order and status = 'in_progress';
    perform set_config('app.bypass_order_guard', 'off', true);
  end if;
end
$$;

-- 4. A PO reopened after its jobs were cancelled could not be saved again: the cancelled jobs still
--    linked its lines (job_order_items, no cascade), so replacing the lines failed with a foreign-key
--    error. Reopening now drops those links; the cancelled jobs themselves stay for history.
--    Otherwise unchanged from 20261130000006.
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
  perform set_config('app.in_command', 'on', true);
  delete from app.job_order_items l
  using app.jobs j
  where j.id = l.job_id and j.sales_order_id = p_order and j.status = 'cancelled';
  perform set_config('app.in_command', 'off', true);
end
$$;

-- 5. Security: a shop admin could set the password or name of any account that belongs to no other
--    shop, including a platform admin, who is normally a member of no shop. Platform admins are now
--    never "only here", so set_member_name and assert_can_set_password refuse them.
create or replace function app.member_only_here(p_user uuid, p_tenant uuid) returns boolean
language sql stable security definer
set search_path = ''
as $$
  select not exists (select 1 from app.memberships where user_id = p_user and tenant_id <> p_tenant)
     and not exists (select 1 from app.platform_admins where user_id = p_user)
     -- Section 10: and the shop made this login itself (invite-member stamps it).
     and exists (select 1 from auth.users u where u.id = p_user and u.raw_app_meta_data ->> 'managed_by_tenant' = p_tenant::text)
$$;
revoke execute on function app.member_only_here(uuid, uuid) from public;

-- 9. Owner decision 2026-12-12: a running step keeps its machine. Production logs stamp the step's
--    machine at each action, so moving a step mid-run splits one run across two machines (start on
--    A, pause/complete on B) and leaves machine A's queue without the job its operator is running.
--    Pause first; paused, done, skipped and failed steps can still move (decision of 2026-12-10).
--    A trigger covers every path (edit_workflow today, anything later) without copying the RPC.
create or replace function app.job_steps_running_keeps_machine() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.status = 'in_progress' and new.machine_id is distinct from old.machine_id then
    perform app.fail('workflow.running_step_machine');
  end if;
  return new;
end
$$;

drop trigger if exists job_steps_running_keeps_machine on app.job_steps;
create trigger job_steps_running_keeps_machine
  before update of machine_id on app.job_steps
  for each row execute function app.job_steps_running_keeps_machine();

-- 10. Security (owner, 2026-12-12): no account takeover through the member screens.
--
--    a) A shop admin could add any existing login by email (someone who signed up but has no shop
--       yet) and then set its password, taking over that person's login. Name and password may now
--       be changed only for logins the shop created itself: invite-member stamps
--       app_metadata.managed_by_tenant when it creates the account (by password or by invitation),
--       and member_only_here (above) checks the stamp. Anyone else can still be sent a reset email,
--       which reaches the real owner of the address.
--    b) An account whose email address was never confirmed cannot be added to a shop. Together with
--       "Confirm email" turned on in Supabase Auth, someone who registers a colleague's address first
--       can no longer be let into the shop when the colleague is invited.
--
--    Backfill: logins made by a shop before the stamp existed. An account created at most 10 minutes
--    before its only membership, which someone else added, was made through invite-member.
update auth.users u
set raw_app_meta_data = coalesce(u.raw_app_meta_data, '{}'::jsonb) || jsonb_build_object('managed_by_tenant', m.tenant_id::text)
from app.memberships m
where m.user_id = u.id
  and not (coalesce(u.raw_app_meta_data, '{}'::jsonb) ? 'managed_by_tenant')
  and m.created_by is not null and m.created_by <> u.id
  and m.created_at >= u.created_at and m.created_at <= u.created_at + interval '10 minutes'
  and not exists (select 1 from app.memberships o where o.user_id = u.id and o.id <> m.id);

create or replace function app.assert_email_confirmed(p_user uuid) returns void
language plpgsql stable security definer
set search_path = ''
as $$
begin
  if exists (select 1 from auth.users where id = p_user and email_confirmed_at is null) then
    perform app.fail('member.unconfirmed_account');
  end if;
end
$$;
revoke execute on function app.assert_email_confirmed(uuid) from public;

create or replace function api.add_member(p_email text, p_roles app.role[]) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_user   uuid;
  v_id     uuid;
begin
  perform app.require_role('admin');
  if coalesce(cardinality(p_roles), 0) = 0 then
    perform app.fail('member.roles_required');
  end if;

  select id into v_user from auth.users where lower(email) = lower(trim(p_email));
  if v_user is null then
    perform app.fail('member.user_not_found');
  end if;
  perform app.assert_email_confirmed(v_user);

  select id into v_id from app.memberships where tenant_id = v_tenant and user_id = v_user;
  if v_id is null or not (select is_active from app.memberships where id = v_id) then
    perform app.assert_plan_limit(v_tenant, 'users');
  end if;

  insert into app.memberships (tenant_id, user_id, roles, created_by)
  values (v_tenant, v_user, p_roles, auth.uid())
  on conflict (tenant_id, user_id) do update set roles = excluded.roles, is_active = true
  returning id into v_id;
  return v_id;
end
$$;

create or replace function api.admin_add_member(p_tenant uuid, p_email text, p_roles app.role[]) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_id   uuid;
begin
  perform app.require_platform_admin();
  if not exists (select 1 from app.tenants where id = p_tenant) then
    perform app.fail('tenant.not_found');
  end if;
  if coalesce(cardinality(p_roles), 0) = 0 then
    perform app.fail('member.roles_required');
  end if;
  select id into v_user from auth.users where lower(email) = lower(trim(p_email));
  if v_user is null then
    perform app.fail('member.user_not_found');
  end if;
  perform app.assert_email_confirmed(v_user);

  select id into v_id from app.memberships where tenant_id = p_tenant and user_id = v_user;
  if v_id is null or not (select is_active from app.memberships where id = v_id) then
    perform app.assert_plan_limit(p_tenant, 'users');
  end if;

  insert into app.memberships (tenant_id, user_id, roles, created_by)
  values (p_tenant, v_user, p_roles, auth.uid())
  on conflict (tenant_id, user_id) do update set roles = excluded.roles, is_active = true, is_support = false
  returning id into v_id;
  return v_id;
end
$$;
