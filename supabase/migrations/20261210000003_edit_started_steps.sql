-- Owner decision 2026-12-10: supervisors and above (admin, manager, supervisor, the roles that can
-- already edit a released flow) may now edit steps that have started (in_progress, paused, done,
-- skipped, failed) as well. The edit still goes back for approval (BR-R04).
--
-- Allowed on a started step: order (seq), machine, quantity, n-up, passes. The step keeps its
-- status, logs, outsource orders and chat.
-- Still refused on a started step:
--   * removing it, because production logs, outsource orders and chat cascade away with it
--     (workflow.locked_step_removed);
--   * changing its process, or its outsource tick or vendor, because the work done or the order
--     sent belongs to the old one (workflow.locked_step_changed).
create or replace function api.edit_workflow(p_job uuid, p_steps jsonb, p_reason text default null) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_job    app.jobs;
  v_item   jsonb;
  v_old    app.job_steps;
  v_ids    uuid[];
  v_locked constant app.step_status[] := '{in_progress,paused,done,skipped,failed}';
begin
  perform app.require_role('admin', 'manager', 'supervisor');
  select * into v_job from app.jobs where id = p_job and tenant_id = app.tenant_id() for update;
  if not found then
    perform app.fail('job.not_found');
  end if;
  if v_job.status not in ('approved', 'in_production', 'on_hold') then
    perform app.fail('workflow.not_editable');
  end if;
  if jsonb_typeof(p_steps) <> 'array' or jsonb_array_length(p_steps) = 0 then
    perform app.fail('plan.job_without_steps');
  end if;

  select array_agg((x ->> 'id')::uuid) into v_ids from jsonb_array_elements(p_steps) x where x ? 'id';
  v_ids := coalesce(v_ids, '{}');

  -- Started steps cannot disappear.
  if exists (select 1 from app.job_steps where job_id = p_job and status = any (v_locked) and not (id = any (v_ids))) then
    perform app.fail('workflow.locked_step_removed');
  end if;

  perform set_config('app.in_command', 'on', true);
  delete from app.job_steps where job_id = p_job and not (id = any (v_ids)) and not (status = any (v_locked));

  for v_item in select * from jsonb_array_elements(p_steps) loop
    if v_item ? 'id' then
      select * into v_old from app.job_steps where id = (v_item ->> 'id')::uuid and job_id = p_job;
      if not found then
        perform app.fail('step.not_found');
      end if;
      if v_old.status = any (v_locked) then
        if v_old.process_id <> (v_item ->> 'process_id')::uuid
           or v_old.outsourced <> coalesce((v_item ->> 'outsourced')::boolean, false)
           or (v_old.outsourced and v_old.vendor_id is distinct from (v_item ->> 'vendor_id')::uuid) then
          perform app.fail('workflow.locked_step_changed');
        end if;
        -- Order only: no derive trigger, so a step finished on a machine since retired can still move.
        if v_old.seq <> (v_item ->> 'seq')::int then
          update app.job_steps set seq = (v_item ->> 'seq')::int, version = version + 1 where id = v_old.id;
        end if;
        -- Machine and quantities: status stays as it is.
        if not v_old.outsourced and (
             v_old.machine_id is distinct from (v_item ->> 'machine_id')::uuid
             or v_old.planned_qty <> (v_item ->> 'planned_qty')::numeric
             or v_old.n_up <> coalesce((v_item ->> 'n_up')::int, 1)
             or v_old.passes <> coalesce((v_item ->> 'passes')::int, 1)) then
          update app.job_steps set
            machine_id = (v_item ->> 'machine_id')::uuid,
            planned_qty = (v_item ->> 'planned_qty')::numeric,
            n_up = coalesce((v_item ->> 'n_up')::int, 1),
            passes = coalesce((v_item ->> 'passes')::int, 1),
            queue_position = case when machine_id is distinct from (v_item ->> 'machine_id')::uuid then null else queue_position end,
            version = version + 1
          where id = v_old.id;
        elsif v_old.outsourced and v_old.planned_qty <> (v_item ->> 'planned_qty')::numeric then
          update app.job_steps set planned_qty = (v_item ->> 'planned_qty')::numeric, version = version + 1 where id = v_old.id;
        end if;
      else
        update app.job_steps set
          seq = (v_item ->> 'seq')::int,
          process_id = (v_item ->> 'process_id')::uuid,
          machine_id = (v_item ->> 'machine_id')::uuid,
          planned_qty = (v_item ->> 'planned_qty')::numeric,
          n_up = coalesce((v_item ->> 'n_up')::int, 1),
          passes = coalesce((v_item ->> 'passes')::int, 1),
          note = v_item ->> 'note',
          outsourced = coalesce((v_item ->> 'outsourced')::boolean, false),
          vendor_id = (v_item ->> 'vendor_id')::uuid,
          outsource_note = v_item ->> 'outsource_note',
          status = 'pending',
          queue_position = case when machine_id is distinct from (v_item ->> 'machine_id')::uuid then null else queue_position end,
          version = version + 1
        where id = v_old.id;
      end if;
    else
      insert into app.job_steps (tenant_id, job_id, seq, process_id, step_type, machine_id, planned_qty, n_up, passes, note,
                                 outsourced, vendor_id, outsource_note)
      select v_job.tenant_id, p_job, (v_item ->> 'seq')::int, p.id, p.step_type, (v_item ->> 'machine_id')::uuid,
             (v_item ->> 'planned_qty')::numeric, coalesce((v_item ->> 'n_up')::int, 1),
             coalesce((v_item ->> 'passes')::int, 1), v_item ->> 'note',
             coalesce((v_item ->> 'outsourced')::boolean, false), (v_item ->> 'vendor_id')::uuid, v_item ->> 'outsource_note'
      from app.processes p where p.id = (v_item ->> 'process_id')::uuid and p.tenant_id = v_job.tenant_id;
      if not found then
        perform app.fail('step.not_found');
      end if;
    end if;
  end loop;

  -- Submit the new version for approval (BR-R04).
  update app.jobs set status = 'pending_approval', workflow_version = workflow_version + 1, version = version + 1
  where id = p_job;
  update app.job_steps set workflow_version = v_job.workflow_version + 1 where job_id = p_job;
  insert into app.approvals (tenant_id, entity_id, version, action, comment, payload)
  select v_job.tenant_id, p_job, v_job.workflow_version + 1, 'submit', nullif(trim(p_reason), ''),
         jsonb_agg(to_jsonb(s) - 'tenant_id' order by s.seq)
  from app.job_steps s where s.job_id = p_job;
  perform app.log_job(p_job, 'workflow_edited', jsonb_build_object('version', v_job.workflow_version + 1, 'reason', p_reason));

  perform app.reschedule(v_job.tenant_id);
end
$$;
