-- Machine history (migration 20261212000003): finished steps keep the machine as it was,
-- machines can be edited and deleted, and a deleted machine's code can be used again.
begin;
\ir ../helpers/auth.sql
select plan(17);

create temp table t_ctx as
select tests.tenant(tests.user('owner@h.test'), 'H') as tenant_h, tests.user('mgr@h.test') as mgr, tests.user('sup@h.test') as sup;
grant select on t_ctx to public;
select tests.member((select tenant_h from t_ctx), tests.user('sup@h.test'), '{supervisor}');
select tests.member((select tenant_h from t_ctx), tests.user('mgr@h.test'), '{manager}');
select app.seed_demo((select tenant_h from t_ctx), tests.user('owner@h.test'));

create function tests.step(p_title text, p_code text) returns app.job_steps language sql as $$
  select s.* from app.job_steps s join app.jobs j on j.id = s.job_id join app.processes p on p.id = s.process_id
  where j.title = p_title and p.code = p_code and not s.is_rework and j.tenant_id = (select tenant_h from t_ctx)
$$;
create function tests.flow_with_machine(p_job uuid, p_step uuid, p_machine uuid) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('id', s.id, 'seq', s.seq, 'process_id', s.process_id,
                                      'machine_id', case when s.id = p_step then p_machine else s.machine_id end,
                                      'planned_qty', s.planned_qty, 'n_up', s.n_up, 'passes', s.passes,
                                      'outsourced', s.outsourced, 'vendor_id', s.vendor_id) order by s.seq, s.id)
  from app.job_steps s where s.job_id = p_job
$$;
grant execute on function tests.flow_with_machine(uuid, uuid, uuid) to authenticated;

-- ---- 1. Existing finished steps were given a snapshot ----
select is((select count(*)::int from app.job_steps s join app.jobs j on j.id = s.job_id
           where j.tenant_id = (select tenant_h from t_ctx) and s.status = 'done' and s.machine_id is not null
             and s.machine_snapshot is null),
          0, 'every finished step on a machine has a snapshot');

-- ---- 2. A new machine is added, a step is moved to it, run and finished ----
reset role;
select tests.login((select mgr from t_ctx));
insert into app.machines (code, name, machine_type, capacity_unit, max_cap_per_hour, setup_min, efficiency_pct, calendar_id)
select 'DIGI-H', 'ดิจิทัล รุ่นเดิม', m.machine_type, m.capacity_unit, 2500, m.setup_min, m.efficiency_pct, m.calendar_id
from app.machines m where m.id = (tests.step('ฉลากขวดครีม', 'DIGITAL')).machine_id;
insert into app.machine_processes (machine_id, process_id)
select m.id, (tests.step('ฉลากขวดครีม', 'DIGITAL')).process_id
from app.machines m where m.code = 'DIGI-H' and m.deleted_at is null;
reset role;
create temp table t_m as
select s.id as step_id, s.job_id, s.planned_qty, s.machine_id as orig_machine, m.id as machine_id
from app.job_steps s, app.machines m
where s.id = (tests.step('ฉลากขวดครีม', 'DIGITAL')).id and m.code = 'DIGI-H' and m.tenant_id = (select tenant_h from t_ctx);
grant select on t_m to public;

select tests.login((select sup from t_ctx));
select api.edit_workflow((select job_id from t_m),
                         tests.flow_with_machine((select job_id from t_m), (select step_id from t_m), (select machine_id from t_m)),
                         'ย้ายเครื่อง');
select tests.login((select mgr from t_ctx));
select api.approve_po_plan((select sales_order_id from app.jobs where id = (select job_id from t_m)));
select tests.login((select sup from t_ctx));
select api.start_step((select step_id from t_m));
select is((select machine_snapshot from app.job_steps where id = (select step_id from t_m)), null,
          'a running step has no snapshot yet');
select api.complete_step((select step_id from t_m), (select planned_qty from t_m), 0);
select is((select machine_snapshot->>'name' from app.job_steps where id = (select step_id from t_m)), 'ดิจิทัล รุ่นเดิม',
          'the finished step keeps the machine name');
select is((select machine_snapshot->>'code' from app.job_steps where id = (select step_id from t_m)), 'DIGI-H',
          '…and its code');
select is((select (machine_snapshot->>'max_cap_per_hour')::numeric from app.job_steps where id = (select step_id from t_m)),
          2500::numeric, '…and its specs');

-- ---- 3. Editing the machine leaves the finished step as it was ----
select tests.login((select mgr from t_ctx));
update app.machines set name = 'ดิจิทัล รุ่นใหม่', max_cap_per_hour = 4000 where id = (select machine_id from t_m);
select is((select name from app.machines where id = (select machine_id from t_m)), 'ดิจิทัล รุ่นใหม่', 'the machine is edited');
select is((select machine_snapshot->>'name' from app.job_steps where id = (select step_id from t_m)), 'ดิจิทัล รุ่นเดิม',
          'the finished step still shows the old name');
select is((select (machine_snapshot->>'max_cap_per_hour')::numeric from app.job_steps where id = (select step_id from t_m)),
          2500::numeric, '…and the old specs');

-- ---- 4. Nobody can rewrite the snapshot ----
reset role;
select set_config('app.in_command', 'on', true);
update app.job_steps set machine_snapshot = '{"name": "ปลอม"}' where id = (select step_id from t_m);
select is((select machine_snapshot->>'name' from app.job_steps where id = (select step_id from t_m)), 'ดิจิทัล รุ่นเดิม',
          'a direct write to the snapshot is ignored');

-- A finished step keeps its machine.
select throws_ok(format($$ update app.job_steps set machine_id = %L where id = %L $$,
                        (select orig_machine from t_m), (select step_id from t_m)),
                 'P0001', 'workflow.done_step_machine', 'a finished step cannot move to another machine');
select set_config('app.in_command', 'off', true);

-- ---- 5. Deleting ----
select tests.login((select mgr from t_ctx));
-- A machine with queued released work cannot be deleted.
select throws_ok(format($$ update app.machines set deleted_at = now(), status = 'inactive' where id = %L $$,
                        (tests.step('โบรชัวร์ Open House', 'OFFSET')).machine_id),
                 'P0001', 'machine.has_queue', 'a machine with queued work cannot be deleted');
-- The new machine has nothing left in its queue, so it can go.
select lives_ok(format($$ update app.machines set deleted_at = now(), status = 'inactive' where id = %L $$,
                       (select machine_id from t_m)),
                'a machine with no queued work is deleted');
select is((select machine_snapshot->>'name' from app.job_steps where id = (select step_id from t_m)), 'ดิจิทัล รุ่นเดิม',
          'the finished step still shows the deleted machine');
select is((select machine_id from app.job_steps where id = (select step_id from t_m)), (select machine_id from t_m),
          '…and still points at it');

-- ---- 6. The code of a deleted machine can be used again ----
select lives_ok($$ insert into app.machines (code, name, capacity_unit, max_cap_per_hour) values ('DIGI-H', 'ดิจิทัล ตัวใหม่', 'sheet', 3000) $$,
                'a new machine can take the deleted machine''s code');
select throws_ok($$ insert into app.machines (code, name, capacity_unit, max_cap_per_hour) values ('DIGI-H', 'ซ้ำ', 'sheet', 3000) $$,
                 '23505', null, 'two live machines still cannot share a code');
select throws_ok(format($$ update app.machines set deleted_at = null, status = 'active' where id = %L $$, (select machine_id from t_m)),
                 '23505', null, 'restoring the old machine is refused while its code is in use');

select * from finish();
rollback;
