-- Owner decision 2026-12-10: supervisors and above may edit started steps in a released flow
-- (order, machine, quantities) but may not remove them or change their process; re-approval stays.
begin;
\ir ../helpers/auth.sql
select plan(17);

create temp table t_ctx as select tests.tenant(tests.user('owner@e.test'), 'E') as tenant_e;
grant select on t_ctx to public;
select tests.member((select tenant_e from t_ctx), tests.user('sup@e.test'), '{supervisor}');
select tests.member((select tenant_e from t_ctx), tests.user('exec@e.test'), '{executive}');
select tests.member((select tenant_e from t_ctx), tests.user('staff@e.test'), '{staff}');
select app.seed_demo((select tenant_e from t_ctx), tests.user('owner@e.test'));

create function tests.step(p_code text) returns app.job_steps language sql as $$
  select s.* from app.job_steps s join app.jobs j on j.id = s.job_id join app.processes p on p.id = s.process_id
  where j.title = 'โบรชัวร์ Open House' and p.code = p_code and not s.is_rework
$$;
create function tests.job() returns app.jobs language sql as $$ select * from app.jobs where title = 'โบรชัวร์ Open House' $$;
-- The flow as the edit screen sends it, with per-step overrides keyed by process code.
create function tests.flow(p_patch jsonb default '{}', p_drop text default null) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('id', s.id, 'seq', s.seq, 'process_id', s.process_id, 'machine_id', s.machine_id,
                                      'planned_qty', s.planned_qty, 'n_up', s.n_up, 'passes', s.passes,
                                      'outsourced', s.outsourced, 'vendor_id', s.vendor_id)
                   || coalesce(p_patch -> p.code, '{}') order by s.seq, s.id)
  from app.job_steps s join app.jobs j on j.id = s.job_id join app.processes p on p.id = s.process_id
  where j.title = 'โบรชัวร์ Open House' and p.code is distinct from p_drop
$$;
grant execute on function tests.step(text), tests.job(), tests.flow(jsonb, text) to authenticated;

-- Brochure (released): PLATE → OFFSET → CUT → FOLD → PACK. Finish the plate, start the print.
select tests.login(tests.user('sup@e.test'));
select api.start_step((tests.step('PLATE')).id);
select api.complete_step((tests.step('PLATE')).id, 4, 0);
select api.start_step((tests.step('OFFSET')).id);
select is((tests.step('OFFSET')).status::text, 'in_progress', 'setup: print is running');

-- Still refused
select throws_ok(format($$ select api.edit_workflow(%L, %L) $$, (tests.job()).id, tests.flow('{}', 'PLATE')),
                 'P0001', 'workflow.locked_step_removed', 'a finished step cannot be removed');
select throws_ok(format($$ select api.edit_workflow(%L, %L) $$, (tests.job()).id, tests.flow('{}', 'OFFSET')),
                 'P0001', 'workflow.locked_step_removed', 'a running step cannot be removed');
select throws_ok(format($$ select api.edit_workflow(%L, %L) $$, (tests.job()).id,
                        tests.flow(jsonb_build_object('OFFSET', jsonb_build_object('process_id', (tests.step('CUT')).process_id)))),
                 'P0001', 'workflow.locked_step_changed', 'a running step cannot change its process');
select throws_ok(format($$ select api.edit_workflow(%L, %L) $$, (tests.job()).id,
                        tests.flow(jsonb_build_object('OFFSET', jsonb_build_object('outsourced', true,
                          'vendor_id', (select id from app.vendors where tenant_id = (select tenant_e from t_ctx) limit 1))))),
                 'P0001', 'workflow.locked_step_changed', 'a running step cannot be sent outside');

-- Roles below supervisor cannot edit a flow at all
reset role;
select tests.login(tests.user('staff@e.test'));
select throws_ok(format($$ select api.edit_workflow(%L, %L) $$, (tests.job()).id, tests.flow()),
                 'P0001', 'auth.forbidden', 'staff cannot edit a flow');
reset role;
select tests.login(tests.user('exec@e.test'));
select throws_ok(format($$ select api.edit_workflow(%L, %L) $$, (tests.job()).id, tests.flow()),
                 'P0001', 'auth.forbidden', 'executive cannot edit a flow');

-- Supervisor: move the finished plate after the print, raise the running print quantity, swap CUT/FOLD.
reset role;
select tests.login(tests.user('sup@e.test'));
create temp table t_before as select (tests.step('PLATE')).seq as plate, (tests.step('OFFSET')).seq as offset_seq,
  (tests.step('OFFSET')).planned_qty as offset_qty, (tests.step('CUT')).seq as cut, (tests.step('FOLD')).seq as fold,
  (select count(*) from app.production_logs where job_step_id = (tests.step('PLATE')).id) as plate_logs;
grant select on t_before to public;
select lives_ok(format($$ select api.edit_workflow(%L, %L, 'ปรับลำดับหน้างาน') $$, (tests.job()).id,
                        tests.flow(jsonb_build_object(
                          'PLATE',  jsonb_build_object('seq', (select offset_seq from t_before)),
                          'OFFSET', jsonb_build_object('seq', (select plate from t_before), 'planned_qty', (select offset_qty from t_before) + 100),
                          'CUT',    jsonb_build_object('seq', (select fold from t_before)),
                          'FOLD',   jsonb_build_object('seq', (select cut from t_before))))),
                'supervisor edits started steps');

select is((tests.step('PLATE')).seq, (select offset_seq from t_before), 'finished step moved');
select is((tests.step('PLATE')).status::text, 'done', 'finished step stays done');
select is((select count(*) from app.production_logs where job_step_id = (tests.step('PLATE')).id), (select plate_logs from t_before),
          'its production log is kept');
select is((tests.step('OFFSET')).seq, (select plate from t_before), 'running step moved');
select is((tests.step('OFFSET')).planned_qty, (select offset_qty from t_before) + 100, 'running step quantity changed');
select is((tests.step('OFFSET')).status::text, 'in_progress', 'running step keeps running');
select is((tests.step('CUT')).seq, (select fold from t_before), 'pending steps reorder as before');
select is((tests.job()).status::text, 'pending_approval', 'the edit still goes for re-approval (BR-R04)');
select is((select count(*)::int from app.job_steps s where s.job_id = (tests.job()).id), 5, 'no step removed');

select * from finish();
rollback;
