-- UAT round 2 (migration 20261212000001): atomic saves, approval not skipped by finishing a step,
-- PO status after a job is cancelled, reopening a PO whose jobs were cancelled, platform admins.
begin;
\ir ../helpers/auth.sql
select plan(32);

create temp table t_ctx as select tests.tenant(tests.user('owner@u.test'), 'U') as tenant_u;
grant select on t_ctx to public;
select tests.member((select tenant_u from t_ctx), tests.user('sup@u.test'), '{supervisor}');
select tests.member((select tenant_u from t_ctx), tests.user('mgr@u.test'), '{manager}');
select app.seed_demo((select tenant_u from t_ctx), tests.user('owner@u.test'));

create function tests.so_id(p_po text) returns uuid language sql as $$
  select id from app.sales_orders where customer_po_no = p_po and tenant_id = (select tenant_u from t_ctx)
$$;
create function tests.so_status(p_po text) returns text language sql as $$
  select status::text from app.sales_orders where customer_po_no = p_po and tenant_id = (select tenant_u from t_ctx)
$$;
create function tests.job(p_title text) returns app.jobs language sql as $$
  select * from app.jobs where title = p_title and tenant_id = (select tenant_u from t_ctx)
$$;
create function tests.step(p_title text, p_code text) returns app.job_steps language sql as $$
  select s.* from app.job_steps s join app.jobs j on j.id = s.job_id join app.processes p on p.id = s.process_id
  where j.title = p_title and p.code = p_code and not s.is_rework and j.tenant_id = (select tenant_u from t_ctx)
$$;
-- A job's steps as the plan screen sends them, with optional overrides and an extra new step.
create function tests.plan_steps(p_job uuid, p_patch jsonb default '{}') returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('id', s.id, 'seq', s.seq, 'process_id', s.process_id, 'step_type', s.step_type,
                                      'machine_id', s.machine_id, 'planned_qty', s.planned_qty, 'n_up', s.n_up,
                                      'passes', s.passes, 'note', s.note, 'outsourced', s.outsourced,
                                      'vendor_id', s.vendor_id, 'outsource_note', s.outsource_note) || p_patch
                   order by s.seq, s.id)
  from app.job_steps s where s.job_id = p_job
$$;
create function tests.brochure_flow() returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('id', s.id, 'seq', s.seq, 'process_id', s.process_id, 'machine_id', s.machine_id,
                                      'planned_qty', s.planned_qty, 'n_up', s.n_up, 'passes', s.passes,
                                      'outsourced', s.outsourced, 'vendor_id', s.vendor_id) order by s.seq, s.id)
  from app.job_steps s join app.jobs j on j.id = s.job_id
  where j.title = 'โบรชัวร์ Open House' and j.tenant_id = (select tenant_u from t_ctx) and s.status <> 'pending'
$$;
grant execute on function tests.so_id(text), tests.so_status(text), tests.job(text), tests.step(text, text), tests.plan_steps(uuid, jsonb),
  tests.brochure_flow() to authenticated;

-- ---- 1. Draft PO lines are replaced atomically ----
select tests.login(tests.user('owner@u.test'));
select api.reopen_sales_order(tests.so_id('DEMO-GREEN-031'));
create temp table t_lines as select count(*) as n from app.sales_order_items where sales_order_id = tests.so_id('DEMO-GREEN-031');
grant select on t_lines to public;
select is((select n from t_lines), 2::bigint, 'setup: draft PO has 2 lines');
select throws_ok(format($$ select api.replace_order_items(%L, '[{"description": "แคตตาล็อก", "qty": 3000, "unit_price": 18},
                                                                {"description": "บรรทัดยังไม่ใส่จำนวน", "qty": 0}]') $$,
                        tests.so_id('DEMO-GREEN-031')),
                 '23514', null, 'a line without qty is refused');
select is((select count(*) from app.sales_order_items where sales_order_id = tests.so_id('DEMO-GREEN-031')), 2::bigint,
          'the refused save keeps the saved lines');
select lives_ok(format($$ select api.replace_order_items(%L, '[{"description": "แคตตาล็อก A5", "qty": 3000, "unit_price": 18, "spec": {"size": "A5"}},
                                                               {"description": "ใบปลิว A5", "qty": 10000, "unit_price": 0.9}]') $$,
                       tests.so_id('DEMO-GREEN-031')),
                'valid lines save');
select is((select string_agg(description || ':' || line_no || ':' || uom, ',' order by line_no) from app.sales_order_items
           where sales_order_id = tests.so_id('DEMO-GREEN-031')),
          'แคตตาล็อก A5:1:ชิ้น,ใบปลิว A5:2:ชิ้น', 'lines numbered in order with the default unit');
select api.confirm_sales_order(tests.so_id('DEMO-GREEN-031'));

-- ---- 2. Planning save is atomic and keeps step ids ----
reset role;
select tests.login(tests.user('sup@u.test'));
create temp table t_job as select api.create_job(
  tests.so_id('DEMO-GREEN-031'), 'แคตตาล็อก',
  (select id from app.workflow_templates where name = 'โบรชัวร์ / ใบปลิว' and tenant_id = (select tenant_u from t_ctx)),
  jsonb_build_array(jsonb_build_object('sales_order_item_id',
    (select id from app.sales_order_items where sales_order_id = tests.so_id('DEMO-GREEN-031') and line_no = 1), 'qty', 3000))) as id;
grant select on t_job to public;
create temp table t_steps as select array_agg(id order by id) as ids, count(*) as n from app.job_steps where job_id = (select id from t_job);
grant select on t_steps to public;
select ok((select n from t_steps) > 0, 'setup: planning job has steps from the template');

select throws_ok(format($$ select api.save_job_plan(%L, 'แคตตาล็อก', 3000, %L, %L) $$, (select id from t_job),
                        jsonb_build_array(jsonb_build_object('sales_order_item_id',
                          (select id from app.sales_order_items where sales_order_id = tests.so_id('DEMO-GREEN-031') and line_no = 1), 'qty', 3000)),
                        tests.plan_steps((select id from t_job), '{"planned_qty": 0}')),
                 '23514', null, 'a cleared step quantity is refused');
select is((select array_agg(id order by id) from app.job_steps where job_id = (select id from t_job)), (select ids from t_steps),
          'the refused save keeps every step');
select is((select count(*) from app.job_order_items where job_id = (select id from t_job)), 1::bigint,
          'the refused save keeps the job lines');

select lives_ok(format($$ select api.save_job_plan(%L, 'แคตตาล็อก 16 หน้า', 3000, %L, %L) $$, (select id from t_job),
                       jsonb_build_array(jsonb_build_object('sales_order_item_id',
                         (select id from app.sales_order_items where sales_order_id = tests.so_id('DEMO-GREEN-031') and line_no = 1), 'qty', 3000)),
                       tests.plan_steps((select id from t_job), '{"note": "ใช้กระดาษล็อตใหม่"}')),
                'valid plan saves');
select is((select array_agg(id order by id) from app.job_steps where job_id = (select id from t_job)), (select ids from t_steps),
          'existing steps keep their ids');
select is((select count(*) from app.job_steps where job_id = (select id from t_job) and note = 'ใช้กระดาษล็อตใหม่'),
          (select n from t_steps), 'step changes are saved');
select is((select title from app.jobs where id = (select id from t_job)), 'แคตตาล็อก 16 หน้า', 'title saved');
select lives_ok(format($$ select api.save_job_plan(%L, 'แคตตาล็อก 16 หน้า', 3000, '[]', %L) $$, (select id from t_job),
                       (select jsonb_agg(x) from jsonb_array_elements(tests.plan_steps((select id from t_job))) x)
                       || jsonb_build_array((tests.plan_steps((select id from t_job)) -> 0) - 'id' || '{"seq": 99}')),
                'a new step can be added');
select is((select count(*) from app.job_steps where job_id = (select id from t_job)), (select n from t_steps) + 1,
          'new step inserted, old ones kept');

-- ---- 3. Reopening a PO whose jobs were cancelled, then saving it ----
select api.cancel_job((select id from t_job), 'ลูกค้าเลื่อนงาน');
reset role;
select tests.login(tests.user('owner@u.test'));
select lives_ok(format($$ select api.reopen_sales_order(%L) $$, tests.so_id('DEMO-GREEN-031')), 'PO with only cancelled jobs reopens');
select lives_ok(format($$ select api.replace_order_items(%L, '[{"description": "แคตตาล็อก A5 20 หน้า", "qty": 2500, "unit_price": 20}]') $$,
                       tests.so_id('DEMO-GREEN-031')),
                'its lines can be replaced again');
select is((select status::text from app.jobs where id = (select id from t_job)), 'cancelled', 'the cancelled job stays for history');

-- ---- 4. Cancelling the last live job settles the PO ----
reset role;
select tests.login(tests.user('mgr@u.test'));
select api.approve_po_plan(tests.so_id('DEMO-TFOOD-PO889'), array[(tests.job('กล่องขนมเปี๊ยะ 6 ชิ้น')).id]);
select api.cancel_job((tests.job('กล่องขนมเปี๊ยะ 12 ชิ้น')).id, 'ลูกค้ายกเลิกรายการ');
select is(tests.so_status('DEMO-TFOOD-PO889'), 'in_progress', 'PO stays in progress while a job is live');
select api.cancel_job((tests.job('กล่องขนมเปี๊ยะ 6 ชิ้น')).id, 'ลูกค้ายกเลิกทั้ง PO');
select is(tests.so_status('DEMO-TFOOD-PO889'), 'confirmed', 'every job cancelled: PO back to confirmed, so it can be cancelled');

-- ---- 5. Finishing a step does not skip re-approval ----
reset role;
select tests.login(tests.user('sup@u.test'));
select api.start_step((tests.step('โบรชัวร์ Open House', 'PLATE')).id);
select api.complete_step((tests.step('โบรชัวร์ Open House', 'PLATE')).id, 4, 0);
select api.start_step((tests.step('โบรชัวร์ Open House', 'OFFSET')).id);
-- Remove the steps not started yet: the edit waits for approval with only running work left.
select api.edit_workflow((tests.job('โบรชัวร์ Open House')).id, tests.brochure_flow(), 'ตัดงานหลังพิมพ์ไปทำที่อื่น');
select is((select (api.complete_step((tests.step('โบรชัวร์ Open House', 'OFFSET')).id, 15000, 0)) ->> 'job_done'), 'false',
          'finishing the last step during re-approval does not finish the job');
select is((tests.job('โบรชัวร์ Open House')).status::text, 'pending_approval', 'the job still waits for approval');
reset role;
select tests.login(tests.user('mgr@u.test'));
select api.approve_po_plan((tests.job('โบรชัวร์ Open House')).sales_order_id);
select is((tests.job('โบรชัวร์ Open House')).status::text, 'ready_to_deliver', 'approval of a finished flow makes it ready to deliver');

-- ---- 6. A shop admin cannot change a platform admin's account ----
reset role;
insert into app.platform_admins (user_id) values (tests.user('ops@uniflow.test'));
create temp table t_pa as select tests.member((select tenant_u from t_ctx), tests.user('ops@uniflow.test'), '{staff}') as m;
grant select on t_pa to public;
select tests.login(tests.user('owner@u.test'));
select throws_ok($$ select api.assert_can_set_password((select m from t_pa)) $$, 'P0001', 'member.shared_account',
                 'cannot set a platform admin''s password');

-- ---- 7. A running step keeps its machine until paused (owner, 2026-12-12) ----
reset role;
-- A second digital press, so the label job's ready DIGITAL step has somewhere else to go.
insert into app.machines (tenant_id, code, name, machine_type, capacity_unit, max_cap_per_hour, setup_min, efficiency_pct, calendar_id)
select m.tenant_id, 'DIGI-UAT', 'ดิจิทัลเครื่องสำรอง', m.machine_type, m.capacity_unit, m.max_cap_per_hour, m.setup_min, m.efficiency_pct, m.calendar_id
from app.machines m where m.id = (tests.step('ฉลากขวดครีม', 'DIGITAL')).machine_id;
insert into app.machine_processes (tenant_id, machine_id, process_id)
select m.tenant_id, m.id, (tests.step('ฉลากขวดครีม', 'DIGITAL')).process_id
from app.machines m where m.code = 'DIGI-UAT' and m.tenant_id = (select tenant_u from t_ctx);
create temp table t_mv as
select s.id as step_id, s.job_id, m.id as alt_machine
from app.job_steps s, app.machines m
where s.id = (tests.step('ฉลากขวดครีม', 'DIGITAL')).id and m.code = 'DIGI-UAT' and m.tenant_id = (select tenant_u from t_ctx);
grant select on t_mv to public;
create function tests.flow_with_machine(p_job uuid, p_step uuid, p_machine uuid) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('id', s.id, 'seq', s.seq, 'process_id', s.process_id,
                                      'machine_id', case when s.id = p_step then p_machine else s.machine_id end,
                                      'planned_qty', s.planned_qty, 'n_up', s.n_up, 'passes', s.passes,
                                      'outsourced', s.outsourced, 'vendor_id', s.vendor_id) order by s.seq, s.id)
  from app.job_steps s where s.job_id = p_job
$$;
grant execute on function tests.flow_with_machine(uuid, uuid, uuid) to authenticated;
select tests.login(tests.user('sup@u.test'));
select api.start_step((select step_id from t_mv));
select throws_ok($$ select api.edit_workflow((select job_id from t_mv), tests.flow_with_machine((select job_id from t_mv),
                    (select step_id from t_mv), (select alt_machine from t_mv)), 'ย้ายเครื่อง') $$,
                 'P0001', 'workflow.running_step_machine', 'a running step cannot move to another machine');
select api.pause_step((select step_id from t_mv), 'ย้ายเครื่อง');
select lives_ok($$ select api.edit_workflow((select job_id from t_mv), tests.flow_with_machine((select job_id from t_mv),
                   (select step_id from t_mv), (select alt_machine from t_mv)), 'ย้ายเครื่อง') $$,
                'a paused step can move to another machine');
select is((select machine_id from app.job_steps where id = (select step_id from t_mv)), (select alt_machine from t_mv),
          'the paused step is on the new machine');

-- ---- 8. No account takeover through the member screens (owner, 2026-12-12) ----
reset role;
-- outside@: signed up on their own. made@: a login shop U created (stamped by invite-member).
-- pre@: someone registered this address but never confirmed it.
select tests.user('outside@u.test'), tests.user('made@u.test');
update auth.users set raw_app_meta_data = jsonb_build_object('managed_by_tenant', (select tenant_u from t_ctx))
where id = tests.user('made@u.test');
insert into auth.users (email) values ('pre@u.test');
create temp table t_made as select tests.user('made@u.test') as id;
grant select on t_made to public;
select tests.login(tests.user('owner@u.test'));
select api.add_member('outside@u.test', '{staff}');
select api.add_member('made@u.test', '{staff}');
select is((select only_here from api.list_members() where email = 'outside@u.test'), false,
          'a login the shop did not create is not the shop''s to edit');
select throws_ok($$ select api.assert_can_set_password((select membership_id from api.list_members() where email = 'outside@u.test')) $$,
                 'P0001', 'member.shared_account', 'cannot set the password of a login the shop did not create');
select throws_ok($$ select api.set_member_name((select membership_id from api.list_members() where email = 'outside@u.test'), 'x') $$,
                 'P0001', 'member.shared_account', 'cannot rename a login the shop did not create');
select is(api.assert_can_set_password((select membership_id from api.list_members() where email = 'made@u.test')),
          (select id from t_made), 'can set the password of a login the shop created');
select throws_ok($$ select api.add_member('pre@u.test', '{staff}') $$, 'P0001', 'member.unconfirmed_account',
                 'an unconfirmed account cannot join the shop');

select * from finish();
rollback;
