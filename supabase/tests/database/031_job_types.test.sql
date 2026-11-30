-- D-29: job types on PO lines, each naming a workflow template.
begin;
\ir ../helpers/auth.sql
select plan(22);

create temp table t_ctx as select tests.tenant(tests.user('owner@s.test'), 'S') as tenant_s,
                                  tests.tenant(tests.user('owner@o.test'), 'O') as tenant_o;
grant select on t_ctx to public;
select tests.member((select tenant_s from t_ctx), tests.user('mgr@s.test'), '{manager}');
select tests.member((select tenant_s from t_ctx), tests.user('sup@s.test'), '{supervisor}');
select tests.member((select tenant_s from t_ctx), tests.user('staff@s.test'), '{staff}');
select tests.member((select tenant_s from t_ctx), tests.user('exec@s.test'), '{executive}');

-- Another shop's template and type
select tests.login(tests.user('owner@o.test'));
insert into app.workflow_templates (name) values ('แม่แบบร้านอื่น');
insert into app.job_types (name) values ('ประเภทร้านอื่น');
reset role;
create temp table t_other as select (select id from app.workflow_templates) as tpl, (select id from app.job_types) as typ;
grant select on t_other to public;

select tests.login(tests.user('owner@s.test'));
insert into app.processes (code, name, step_type) values ('P', 'พิมพ์', 'internal'), ('K', 'แพ็ก', 'internal');
insert into app.workflow_templates (name) values ('แม่แบบโบรชัวร์');
insert into app.workflow_template_steps (template_id, seq, process_id)
select t.id, 1, p.id from app.workflow_templates t, app.processes p where p.code = 'P';
select lives_ok($$ insert into app.job_types (name, template_id) select 'โบรชัวร์', id from app.workflow_templates $$, 'an admin adds a type with its template');
select throws_ok($$ insert into app.job_types (name) values ('โบรชัวร์') $$, '23505', null, 'names are unique in a shop');
select throws_ok($$ insert into app.job_types (name) values ('  ') $$, '23514', null, 'a name is required');
select throws_ok($$ insert into app.job_types (name, template_id) select 'ข้ามร้าน', tpl from t_other $$, '23503', null, 'cannot name another shop''s template');
select is((select count(*)::int from app.job_types), 1, 'another shop''s types are not visible');
update app.job_types set name = 'ยึด' where id = (select typ from t_other);
reset role;
select is((select name from app.job_types where id = (select typ from t_other)), 'ประเภทร้านอื่น', 'nor changeable');
select tests.login(tests.user('owner@s.test'));
select throws_ok($$ delete from app.job_types $$, '42501', null, 'types are retired, not deleted');

reset role;
select tests.login(tests.user('mgr@s.test'));
select lives_ok($$ insert into app.job_types (name) values ('นามบัตร') $$, 'a manager adds one');
reset role;
select tests.login(tests.user('sup@s.test'));
select lives_ok($$ update app.job_types set is_active = false where name = 'นามบัตร' $$, 'a supervisor retires one');
reset role;
select tests.login(tests.user('staff@s.test'));
select throws_ok($$ insert into app.job_types (name) values ('x') $$, '42501', null, 'staff cannot add');
update app.job_types set name = 'x';
select is((select count(*)::int from app.job_types where name = 'x'), 0, 'nor change');
reset role;
select tests.login(tests.user('exec@s.test'));
select throws_ok($$ insert into app.job_types (name) values ('x') $$, '42501', null, 'an executive cannot add');

-- On a PO line
reset role;
select tests.login(tests.user('sup@s.test'));
insert into app.customers (code, name) values ('C1', 'ลูกค้า');
insert into app.sales_orders (customer_id, customer_po_no, po_date, due_date) select id, 'PO-1', '2026-11-01', '2026-12-31' from app.customers;
select lives_ok($$ insert into app.sales_order_items (sales_order_id, line_no, description, qty, job_type_id)
  select o.id, 1, 'โบรชัวร์ A4', 100, j.id from app.sales_orders o, app.job_types j where j.name = 'โบรชัวร์' $$, 'a line takes a type');
select lives_ok($$ insert into app.sales_order_items (sales_order_id, line_no, description, qty) select id, 2, 'อื่น ๆ', 5 from app.sales_orders $$, 'or none');
select throws_ok($$ update app.sales_order_items set job_type_id = (select typ from t_other) $$, '23503', null, 'not another shop''s');
select api.confirm_sales_order((select id from app.sales_orders));
select throws_ok($$ update app.sales_order_items set job_type_id = null $$, 'P0001', 'order.not_draft', 'fixed once the PO is confirmed');

-- The planner's job starts from the template and is then edited freely
create temp table t_job as
select api.create_job((select id from app.sales_orders), 'งาน', (select j.template_id from app.job_types j where j.name = 'โบรชัวร์'),
  jsonb_build_array(jsonb_build_object('sales_order_item_id', (select id from app.sales_order_items where line_no = 1), 'qty', 100))) as id;
select is((select count(*)::int from app.job_steps), 1, 'the job gets the template''s steps');
select lives_ok($$ insert into app.job_steps (job_id, seq, process_id, step_type, planned_qty)
  select (select id from t_job), 2, id, 'internal', 100 from app.processes where code = 'K' $$, 'a step can be added to the job');
select lives_ok($$ delete from app.job_steps where seq = 1 $$, 'or removed');
select is((select count(*)::int from app.workflow_template_steps), 1, 'the template is unchanged');

reset role;
select tests.login(tests.user('staff@s.test'));
select is((select count(job_type_id)::int from app.sales_order_items), 1, 'staff reads the type of a line');
select throws_ok($$ select unit_price from app.sales_order_items $$, '42501', null, 'still not its price');

select * from finish();
rollback;
