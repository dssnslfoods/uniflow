-- D-27: correct the details of an issued delivery note, never its quantities. D-28: its date.
begin;
\ir ../helpers/auth.sql
select plan(44);

create temp table t_ctx as select tests.tenant(tests.user('owner@s.test'), 'S') as tenant_s,
                                  tests.tenant(tests.user('owner@o.test'), 'O') as tenant_o;
grant select on t_ctx to public;
select tests.member((select tenant_s from t_ctx), tests.user('mgr@s.test'), '{manager}');
select tests.member((select tenant_s from t_ctx), tests.user('sup@s.test'), '{supervisor}');
select tests.member((select tenant_s from t_ctx), tests.user('staff@s.test'), '{staff}');
select tests.member((select tenant_s from t_ctx), tests.user('exec@s.test'), '{executive}');
update app.tenants set settings = jsonb_set(settings, '{allow_self_approval}', 'true');

select tests.login(tests.user('owner@s.test'));
insert into app.processes (code, name, step_type) values ('PACK', 'แพ็ก', 'internal');
insert into app.machines (code, name, max_cap_per_hour, setup_min, efficiency_pct) values ('M1', 'M1', 6000, 0, 100);
insert into app.machine_processes (machine_id, process_id) select m.id, p.id from app.machines m cross join app.processes p;
insert into app.customers (code, name) values ('C1', 'ลูกค้า');
insert into app.sales_orders (customer_id, customer_po_no, po_date, due_date, delivery_info)
select id, 'PO-1', '2026-11-01', '2026-12-01', '{"address": "ที่อยู่เดิม"}' from app.customers;
insert into app.sales_order_items (sales_order_id, line_no, description, qty, uom, unit_price)
select id, 1, 'งาน', 100, 'ชิ้น', 7.5 from app.sales_orders;
select api.confirm_sales_order((select id from app.sales_orders));
create temp table t_job as
select api.create_job((select id from app.sales_orders), 'งาน', null,
  jsonb_build_array(jsonb_build_object('sales_order_item_id', (select id from app.sales_order_items), 'qty', 100))) as id;
grant select on t_job to public;
insert into app.job_steps (job_id, seq, process_id, step_type, machine_id, planned_qty)
select (select id from t_job), 1, (select id from app.processes), 'internal', (select id from app.machines), 100;
select api.submit_po_plan((select id from app.sales_orders));
select api.approve_po_plan((select id from app.sales_orders), null);
select api.release_jobs(array[(select id from t_job)]);
select api.start_step((select id from app.job_steps));
select api.complete_step((select id from app.job_steps), 100, 0, null);
-- Issuing a note checks its date (D-28), and a refusal leaves nothing behind
reset role;
-- Midnight that starts today in the shop's time zone, plus some days.
create function tests.day(p_days int) returns timestamptz language sql stable as $$
  select ((now() at time zone 'Asia/Bangkok')::date + p_days)::timestamp at time zone 'Asia/Bangkok'
$$;
create function tests.ship_at(p_at timestamptz) returns uuid language sql as $$
  select api.create_delivery((select id from app.sales_orders),
    jsonb_build_array(jsonb_build_object('job_id', (select id from t_job), 'qty', 1)), null, null, p_at)
$$;
-- Issues the note, then undoes it: 'accepted' means the date passed.
create function tests.try_ship_at(p_at timestamptz) returns void language plpgsql as $$
begin
  perform tests.ship_at(p_at);
  raise exception 'accepted';
end
$$;
grant execute on function tests.day(int), tests.ship_at(timestamptz), tests.try_ship_at(timestamptz) to authenticated;
select tests.login(tests.user('owner@s.test'));
select throws_ok($$ select tests.ship_at('infinity') $$, 'P0001', 'delivery.date_invalid', 'issuing: an infinite date is refused');
select throws_ok($$ select tests.ship_at('-infinity') $$, 'P0001', 'delivery.date_invalid', 'issuing: in either direction');
select throws_ok($$ select tests.ship_at('20261-11-30') $$, 'P0001', 'delivery.date_invalid', 'issuing: a mistyped year is refused');
select throws_ok($$ select tests.ship_at(tests.day(0) - interval '1 second') $$, 'P0001', 'delivery.date_past', 'issuing: yesterday is refused');
select throws_ok($$ select tests.ship_at('2100-01-01 00:00+07') $$, 'P0001', 'delivery.date_invalid', 'issuing: 2100 is refused on the shop''s calendar');
select throws_ok($$ select tests.try_ship_at('2099-12-31 23:59:59+07') $$, 'P0001', 'accepted', 'issuing: the last moment of 2099 is fine');
select throws_ok($$ select api.create_delivery((select id from app.sales_orders), jsonb_build_array(jsonb_build_object('job_id', (select id from t_job), 'qty', 1)), repeat('ก', 201)) $$, 'P0001', 'delivery.text_too_long', 'issuing: the receiver has a limit');
select throws_ok($$ select api.create_delivery((select id from app.sales_orders), jsonb_build_array(jsonb_build_object('job_id', (select id from t_job), 'qty', 1)), null, repeat('ก', 1001)) $$, 'P0001', 'delivery.text_too_long', 'issuing: so has the note');
select is((select count(*)::int from app.deliveries), 0, 'issuing: no note is left behind');
select throws_ok($$ select tests.try_ship_at(tests.day(0)) $$, 'P0001', 'accepted', 'issuing: any time today is fine');
select throws_ok($$ select tests.try_ship_at(tests.day(5)) $$, 'P0001', 'accepted', 'issuing: so is a later day');
create temp table t_dlv as
select api.create_delivery((select id from app.sales_orders),
  jsonb_build_array(jsonb_build_object('job_id', (select id from t_job), 'qty', 100))) as id;
grant select on t_dlv to public;

select lives_ok($$ select api.update_delivery((select id from t_dlv), '2099-06-01 09:00+07', ' สมชาย ', ' คลัง 2 ', ' โทรก่อนส่ง ') $$, 'an admin edits the details');
select is((select delivered_at from app.deliveries), '2099-06-01 09:00+07'::timestamptz, 'the date changes');
select is((select receiver_name from app.deliveries), 'สมชาย', 'the receiver changes, trimmed');
select is((select address from app.deliveries), 'คลัง 2', 'the address changes');
select is((select note from app.deliveries), 'โทรก่อนส่ง', 'the note changes');
select is((select delivery_info ->> 'address' from app.sales_orders), 'ที่อยู่เดิม', 'the PO keeps its own address');
select is((select qty from app.delivery_items), 100.000, 'the quantity is untouched');
select is((select status::text from app.jobs), 'completed', 'the job keeps its status');
select is((select status::text from app.sales_orders), 'delivered', 'and so does the PO');

select lives_ok($$ select api.update_delivery((select id from t_dlv), '2099-06-01 09:00+07', '', null, ' ') $$, 'details can be cleared');
select ok((select receiver_name is null and address is null and note is null from app.deliveries), 'blank is stored as empty');
select throws_ok($$ select api.update_delivery((select id from t_dlv), tests.day(-1), null, null, null) $$, 'P0001', 'delivery.date_past', 'cannot move to a past day');
select lives_ok($$ select api.update_delivery((select id from t_dlv), tests.day(0), null, null, null) $$, 'can move to today');
reset role;
update app.deliveries set delivered_at = tests.day(-10) + interval '9 hours';
select tests.login(tests.user('owner@s.test'));
select lives_ok($$ select api.update_delivery((select id from t_dlv), (select delivered_at from app.deliveries), null, null, 'แก้หมายเหตุ') $$, 'an old note keeps its day while other details change');
select is((select note from app.deliveries), 'แก้หมายเหตุ', 'and the details are saved');
select throws_ok($$ select api.update_delivery((select id from t_dlv), (select delivered_at - interval '1 hour' from app.deliveries), null, null, null) $$, 'P0001', 'delivery.date_past', 'not even to another time of that day');
select throws_ok($$ select api.update_delivery((select id from t_dlv), (select delivered_at from app.deliveries), repeat('ก', 201), null, null) $$, 'P0001', 'delivery.text_too_long', 'the receiver has a limit');
select throws_ok($$ select api.update_delivery((select id from t_dlv), (select delivered_at from app.deliveries), null, repeat('ก', 1001), null) $$, 'P0001', 'delivery.text_too_long', 'so has the address');
select throws_ok($$ select api.update_delivery((select id from t_dlv), (select delivered_at from app.deliveries), null, null, repeat('ก', 1001)) $$, 'P0001', 'delivery.text_too_long', 'and the note');
select lives_ok($$ select api.update_delivery((select id from t_dlv), (select delivered_at from app.deliveries), repeat('ก', 200), repeat('ก', 1000), repeat('ก', 1000)) $$, 'up to the limit is fine');
reset role;
update app.deliveries set address = repeat('ย', 1500);
select tests.login(tests.user('owner@s.test'));
select lives_ok($$ select api.update_delivery((select id from t_dlv), (select delivered_at from app.deliveries), null, repeat('ย', 1500), 'ใหม่') $$, 'a long address from the PO may stay');
select throws_ok($$ select api.update_delivery((select id from t_dlv), tests.day(-9), null, null, null) $$, 'P0001', 'delivery.date_past', 'but cannot move to another past day');
select throws_ok($$ select api.update_delivery((select id from t_dlv), null, null, null, null) $$, 'P0001', 'delivery.date_required', 'a date is required');
select throws_ok($$ select api.update_delivery((select id from t_dlv), 'infinity', null, null, null) $$, 'P0001', 'delivery.date_invalid', 'an infinite date is refused');
select throws_ok($$ select api.update_delivery((select id from t_dlv), '-infinity', null, null, null) $$, 'P0001', 'delivery.date_invalid', 'in either direction');
select throws_ok($$ select api.update_delivery((select id from t_dlv), '20261-11-30', null, null, null) $$, 'P0001', 'delivery.date_invalid', 'a mistyped year is refused');

reset role;
select ok(exists (select 1 from audit.logs where table_name = 'deliveries' and operation = 'UPDATE'
                  and diff -> 'address' ->> 'old' = 'ที่อยู่เดิม' and diff -> 'address' ->> 'new' = 'คลัง 2'
                  and actor_id = tests.user('owner@s.test')), 'the change is on record with who made it');
select tests.login(tests.user('mgr@s.test'));
select lives_ok($$ select api.update_delivery((select id from t_dlv), now(), null, null, null) $$, 'a manager can edit');
reset role;
select tests.login(tests.user('sup@s.test'));
select lives_ok($$ select api.update_delivery((select id from t_dlv), now(), 'ก', null, null) $$, 'a supervisor can edit');
reset role;
select tests.login(tests.user('staff@s.test'));
select throws_ok($$ select api.update_delivery((select id from t_dlv), now(), null, null, null) $$, 'P0001', 'auth.forbidden', 'staff cannot');
reset role;
select tests.login(tests.user('exec@s.test'));
select throws_ok($$ select api.update_delivery((select id from t_dlv), now(), null, null, null) $$, 'P0001', 'auth.forbidden', 'an executive cannot');
reset role;
select tests.login(tests.user('owner@o.test'));
select throws_ok($$ select api.update_delivery((select id from t_dlv), now(), null, null, null) $$, 'P0001', 'delivery.not_found', 'another shop cannot');

reset role;
update app.tenants set modules = '{}' where id = (select tenant_s from t_ctx);
select tests.login(tests.user('owner@s.test'));
select throws_ok($$ select api.update_delivery((select id from t_dlv), now(), null, null, null) $$, 'P0001', 'Module not enabled: delivery', 'nor a shop without the module');

select * from finish();
rollback;
