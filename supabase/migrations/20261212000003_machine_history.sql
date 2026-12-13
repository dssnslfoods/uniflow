-- Machines can be added, edited and deleted, and finished work keeps the machine as it was
-- when the step finished (owner request, 12 Dec 2026).
--
-- 1. Every finished step carries a snapshot of its machine (code, name, specs). Editing or
--    deleting the machine later no longer changes what past jobs show.
-- 2. Deleting a machine stays a soft delete (deleted_at), so history and links stay intact.
--    It is still refused while the machine has unfinished released work (app.guard_machine_archive).
-- 3. A deleted machine's code can be used again for a new machine.

-- 1. Snapshot ------------------------------------------------------------------------------------

alter table app.job_steps add column machine_snapshot jsonb;

comment on column app.job_steps.machine_snapshot is
  'The machine as it was when this step finished (status done). Set by trigger only; null otherwise. '
  'Cost is left out on purpose: job_steps is visible to roles that must not see machine cost.';

create function app.machine_snapshot(p_machine uuid) returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', m.id,
    'code', m.code,
    'name', m.name,
    'machine_type', m.machine_type,
    'capacity_unit', m.capacity_unit,
    'max_cap_per_hour', m.max_cap_per_hour,
    'setup_min', m.setup_min,
    'efficiency_pct', m.efficiency_pct,
    'makeready_waste_units', m.makeready_waste_units,
    'crew_size', m.crew_size,
    'taken_at', now())
  from app.machines m
  where m.id = p_machine
$$;

revoke execute on function app.machine_snapshot(uuid) from public, anon, authenticated;

-- Backfill before the trigger exists. Existing finished steps get the machine as it is today:
-- the best record available, since nothing kept the older details.
do $$
begin
  perform set_config('app.in_command', 'on', true);
  update app.job_steps s
     set machine_snapshot = app.machine_snapshot(s.machine_id)
   where s.status = 'done' and s.machine_id is not null and s.machine_snapshot is null;
  perform set_config('app.in_command', 'off', true);
end
$$;

-- The snapshot is written here and nowhere else, so a client cannot rewrite history:
--   * a step that becomes done (or is inserted done) takes the machine as it is now;
--   * a done step keeps its snapshot, and its machine cannot be changed;
--   * a step that is not done has none (a reopened step takes a fresh one when it finishes again).
create function app.job_steps_stamp_machine() returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and old.status = 'done' and new.status = 'done'
     and old.machine_id is distinct from new.machine_id then
    perform app.fail('workflow.done_step_machine');
  end if;
  if new.status <> 'done' or new.machine_id is null then
    new.machine_snapshot := null;
  elsif tg_op = 'INSERT' or old.status <> 'done' or old.machine_snapshot is null then
    new.machine_snapshot := app.machine_snapshot(new.machine_id);
  else
    new.machine_snapshot := old.machine_snapshot;
  end if;
  return new;
end
$$;

-- "zz_" so it fires after the other BEFORE triggers on job_steps (they fire in name order).
create trigger zz_stamp_machine before insert or update on app.job_steps
  for each row execute function app.job_steps_stamp_machine();

-- 2 & 3. Deleted machines free their code -------------------------------------------------------

do $$
declare
  v_name text;
begin
  select c.conname into v_name
  from pg_constraint c
  where c.conrelid = 'app.machines'::regclass and c.contype = 'u'
    and c.conkey = array[
      (select attnum from pg_attribute where attrelid = 'app.machines'::regclass and attname = 'tenant_id'),
      (select attnum from pg_attribute where attrelid = 'app.machines'::regclass and attname = 'code')
    ]::smallint[];
  if v_name is not null then
    execute format('alter table app.machines drop constraint %I', v_name);
  end if;
end
$$;

-- Live machines only. Restoring a deleted machine whose code was taken again fails with 23505.
create unique index machines_live_code on app.machines (tenant_id, code) where deleted_at is null;
