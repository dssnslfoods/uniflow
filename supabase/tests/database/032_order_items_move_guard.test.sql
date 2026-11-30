-- A line may be moved between POs only while both POs are drafts; moving one out of a confirmed PO
-- must not sidestep the admin/manager-only reopen.
begin;
\ir ../helpers/auth.sql
select plan(28);

create temp table t_ctx as
select tests.tenant(tests.user('owner@mv.test'), 'MV') as tenant_m;
grant select on t_ctx to public;
select tests.member((select tenant_m from t_ctx), tests.user('sup@mv.test'), '{supervisor}');

-- C confirmed, C2 confirmed, D1/D2 drafts; E draft without lines. Every line's number is unique across
-- POs so a move never trips (sales_order_id, line_no).
select tests.login(tests.user('sup@mv.test'));
insert into app.customers (code, name) values ('MV1', 'ลูกค้า');
insert into app.sales_orders (customer_id, customer_po_no, due_date)
select c.id, po, current_date + 14 from app.customers c, unnest(array['MV-C', 'MV-C2', 'MV-D1', 'MV-D2', 'MV-E']) po
where c.code = 'MV1';
reset role;
create temp table t_o as
select (select id from app.sales_orders where customer_po_no = 'MV-C')  as c,
       (select id from app.sales_orders where customer_po_no = 'MV-C2') as c2,
       (select id from app.sales_orders where customer_po_no = 'MV-D1') as d1,
       (select id from app.sales_orders where customer_po_no = 'MV-D2') as d2,
       (select id from app.sales_orders where customer_po_no = 'MV-E')  as e;
grant select on t_o to public;
select tests.login(tests.user('sup@mv.test'));
insert into app.sales_order_items (sales_order_id, line_no, description, qty, unit_price)
select c, 1, 'ยืนยันแล้ว', 100, 10 from t_o
union all select c2, 2, 'ยืนยันแล้ว 2', 100, 10 from t_o
union all select d1, 3, 'ร่าง 1', 100, 10 from t_o
union all select d2, 4, 'ร่าง 2', 100, 10 from t_o;
select api.confirm_sales_order((select c from t_o));
select api.confirm_sales_order((select c2 from t_o));
reset role;
create temp table t_i as
select (select id from app.sales_order_items where sales_order_id = c)  as ci,
       (select id from app.sales_order_items where sales_order_id = d1) as d1i,
       (select id from app.sales_order_items where sales_order_id = d2) as d2i
from t_o;
grant select on t_i to public;

-- A supervisor cannot take a line out of, or put one into, a confirmed PO -----------
select tests.login(tests.user('sup@mv.test'));
select throws_ok($$ update app.sales_order_items set sales_order_id = (select d1 from t_o) where id = (select ci from t_i) $$,
                 'P0001', 'order.not_draft', 'confirmed -> draft move is refused');
select throws_ok($$ update app.sales_order_items set sales_order_id = (select d1 from t_o), qty = 1, unit_price = 1
                    where id = (select ci from t_i) $$,
                 'P0001', 'order.not_draft', 'confirmed -> draft move with a price/qty change is refused');
select throws_ok($$ update app.sales_order_items set sales_order_id = (select c from t_o) where id = (select d1i from t_i) $$,
                 'P0001', 'order.not_draft', 'draft -> confirmed move is refused');
select throws_ok($$ update app.sales_order_items set sales_order_id = (select c2 from t_o) where id = (select ci from t_i) $$,
                 'P0001', 'order.not_draft', 'confirmed -> confirmed move is refused');
select throws_ok($$ update app.sales_order_items set sales_order_id = null where id = (select ci from t_i) $$,
                 'P0001', 'order.not_draft', 'detaching a line from a confirmed PO is refused');
select throws_ok($$ update app.sales_order_items set sales_order_id = gen_random_uuid() where id = (select d1i from t_i) $$,
                 'P0001', 'order.not_draft', 'moving a line to an unknown PO is refused');

reset role;
select is((select sales_order_id from app.sales_order_items where id = (select ci from t_i)), (select c from t_o),
          'the confirmed line stayed on its PO');
select is((select unit_price from app.sales_order_items where id = (select ci from t_i)), 10::numeric,
          'the confirmed price is unchanged');
select is((select qty from app.sales_order_items where id = (select ci from t_i)), 100::numeric,
          'the confirmed quantity is unchanged');
select is((select sales_order_id from app.sales_order_items where id = (select d1i from t_i)), (select d1 from t_o),
          'the draft line stayed on its PO');

-- The reopen itself stays admin/manager only, and the guard binds an admin too
select tests.login(tests.user('sup@mv.test'));
select throws_ok($$ select api.reopen_sales_order((select c from t_o)) $$, 'P0001', 'auth.forbidden',
                 'a supervisor still cannot reopen');
reset role;
select tests.login(tests.user('owner@mv.test'));
select throws_ok($$ update app.sales_order_items set sales_order_id = (select d1 from t_o) where id = (select ci from t_i) $$,
                 'P0001', 'order.not_draft', 'an admin must reopen first as well');

-- Normal work on drafts ------------------------------------------------------------
reset role;
select tests.login(tests.user('sup@mv.test'));
select lives_ok($$ update app.sales_order_items set qty = 250, unit_price = 12 where id = (select d1i from t_i) $$,
                'a draft line can be edited');
select lives_ok($$ insert into app.sales_order_items (sales_order_id, line_no, description, qty)
                   select d1, 9, 'เพิ่ม', 1 from t_o $$, 'a line can be added to a draft');
select lives_ok($$ delete from app.sales_order_items where sales_order_id = (select d1 from t_o) and line_no = 9 $$,
                'a draft line can be deleted');
select lives_ok($$ update app.sales_order_items set sales_order_id = (select d2 from t_o) where id = (select d1i from t_i) $$,
                'draft -> draft move is allowed');
reset role;
select is((select sales_order_id from app.sales_order_items where id = (select d1i from t_i)), (select d2 from t_o),
          'the line is on the other draft');
select is((select count(*)::int from app.sales_order_items where line_no = 9 and sales_order_id = (select d1 from t_o)), 0,
          'the deleted draft line is gone');

-- Confirmed PO: insert and delete stay refused
select tests.login(tests.user('sup@mv.test'));
select throws_ok($$ insert into app.sales_order_items (sales_order_id, line_no, description, qty)
                    select c, 9, 'เพิ่ม', 1 from t_o $$, 'P0001', 'order.not_draft', 'no insert into a confirmed PO');
select throws_ok($$ delete from app.sales_order_items where id = (select ci from t_i) $$,
                 'P0001', 'order.not_draft', 'no delete from a confirmed PO');

-- Deleting a PO: a draft goes with its lines, a confirmed one stays
select lives_ok($$ delete from app.sales_orders where id = (select e from t_o) $$, 'an empty draft PO can be deleted');
delete from app.sales_orders where id = (select c2 from t_o);
reset role;
select is((select count(*)::int from app.sales_order_items where sales_order_id = (select c2 from t_o)), 1, 'a confirmed PO cannot be deleted and keeps its line');
-- A throwaway draft with lines
select tests.login(tests.user('sup@mv.test'));
insert into app.sales_orders (customer_id, customer_po_no, due_date) select id, 'MV-Z', current_date + 14 from app.customers;
insert into app.sales_order_items (sales_order_id, line_no, description, qty) select id, 1, 'z', 1 from app.sales_orders where customer_po_no = 'MV-Z';
select lives_ok($$ delete from app.sales_orders where customer_po_no = 'MV-Z' $$, 'a draft PO goes together with its lines');
select is((select count(*)::int from app.sales_order_items where description = 'z'), 0, 'and none is left behind');

-- The bypass used by api.* still opens the guard
reset role;
select set_config('app.bypass_order_guard', 'on', true);
select lives_ok($$ update app.sales_order_items set sales_order_id = (select d1 from t_o) where id = (select ci from t_i) $$,
                'app.bypass_order_guard still allows the move');
select set_config('app.bypass_order_guard', 'off', true);
select is((select sales_order_id from app.sales_order_items where id = (select ci from t_i)), (select d1 from t_o),
          'the bypassed move happened');

select set_config('app.bypass_order_guard', 'on', true);
select lives_ok($$ delete from app.sales_orders where id = (select d2 from t_o) $$, 'the cascade runs under the bypass');
select set_config('app.bypass_order_guard', 'off', true);
select is((select count(*)::int from app.sales_order_items where id in (select d1i from t_i union select d2i from t_i)), 0,
          'the cascade removed the lines');

select * from finish();
rollback;
