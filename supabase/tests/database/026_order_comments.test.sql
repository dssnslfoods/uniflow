-- PO comment thread: admin/executive/manager/supervisor read and post on any order status;
-- the author or an admin/manager soft-deletes; Staff and other shops see nothing.
-- Also sales_orders.po_file_name: set/cleared on drafts, frozen once confirmed.
begin;
\ir ../helpers/auth.sql
select plan(43);

create temp table t_ctx as
select tests.tenant(tests.user('owner@m.test'), 'M') as tenant_m,
       tests.tenant(tests.user('owner@o.test'), 'O') as tenant_o;
grant select on t_ctx to public;
select tests.member((select tenant_m from t_ctx), tests.user('sup@m.test'), '{supervisor}');
select tests.member((select tenant_m from t_ctx), tests.user('sup2@m.test'), '{supervisor}');
select tests.member((select tenant_m from t_ctx), tests.user('mgr@m.test'), '{manager}');
select tests.member((select tenant_m from t_ctx), tests.user('exec@m.test'), '{executive}');
select tests.member((select tenant_m from t_ctx), tests.user('staff@m.test'), '{staff}');
select tests.member((select tenant_m from t_ctx), tests.user('gone@m.test'), '{supervisor}');
update app.profiles set full_name = 'สมชาย ใจดี' where id = tests.user('sup@m.test');
update app.profiles set full_name = '  ' where id = tests.user('exec@m.test');

-- Orders in shop M: D draft, C confirmed, X cancelled, Z draft (deleted later).
select tests.login(tests.user('owner@m.test'));
insert into app.customers (code, name) values ('C1', 'ลูกค้า');
insert into app.sales_orders (customer_id, customer_po_no, po_date, due_date)
select c.id, po, '2026-11-01', '2026-12-01' from app.customers c, unnest(array['PO-D', 'PO-C', 'PO-X', 'PO-Z']) po;
insert into app.sales_order_items (sales_order_id, line_no, description, qty, uom, unit_price)
select id, 1, 'งาน', 100, 'ชิ้น', 1 from app.sales_orders;
select api.confirm_sales_order((select id from app.sales_orders where customer_po_no = 'PO-C'));
select api.cancel_sales_order((select id from app.sales_orders where customer_po_no = 'PO-X'), 'ลูกค้ายกเลิก');
reset role;
create temp table t_o as
select (select id from app.sales_orders where customer_po_no = 'PO-D') as d,
       (select id from app.sales_orders where customer_po_no = 'PO-C') as c,
       (select id from app.sales_orders where customer_po_no = 'PO-X') as x,
       (select id from app.sales_orders where customer_po_no = 'PO-Z') as z;
grant select on t_o to public;

-- Posting -------------------------------------------------------------------
select tests.login(tests.user('sup@m.test'));
create temp table t_c1 as select api.add_order_comment((select d from t_o), '  ลูกค้าขอเลื่อนส่ง  ') as id;
grant select on t_c1 to public;
create temp table t_long as select api.add_order_comment((select d from t_o), repeat('ก', 2000)) as id;
grant select on t_long to public;
select ok((select id from t_c1) is not null, 'a supervisor posts on a draft');
select ok((select id from t_long) is not null, '2000 characters is allowed');
select lives_ok($$ select api.add_order_comment((select c from t_o), 'ยืนยันแล้ว รอเพลท') $$, 'posting on a confirmed order works');
select lives_ok($$ select api.add_order_comment((select x from t_o), 'ยกเลิกเพราะงบไม่ผ่าน') $$, 'posting on a cancelled order works');
select throws_ok($$ select api.add_order_comment((select d from t_o), '   ') $$, 'P0001', 'comment.empty', 'blank body is refused');
select throws_ok($$ select api.add_order_comment((select d from t_o), null) $$, 'P0001', 'comment.empty', 'null body is refused');
select throws_ok($$ select api.add_order_comment((select d from t_o), repeat('ก', 2001)) $$, 'P0001', 'comment.too_long', '2001 characters is refused');
select throws_ok($$ select api.add_order_comment(gen_random_uuid(), 'x') $$, 'P0001', 'order.not_found', 'an unknown order is not found');

reset role;
select is((select author_id from app.sales_order_comments where id = (select id from t_c1)), tests.user('sup@m.test'), 'the author is the poster');
select is((select body from app.sales_order_comments where id = (select id from t_c1)), 'ลูกค้าขอเลื่อนส่ง', 'the body is trimmed');

-- Staff and executive -------------------------------------------------------
select tests.login(tests.user('staff@m.test'));
select throws_ok($$ select api.add_order_comment((select d from t_o), 'x') $$, 'P0001', 'auth.forbidden', 'staff cannot post');
select throws_ok($$ select * from api.list_order_comments((select d from t_o)) $$, 'P0001', 'auth.forbidden', 'staff cannot read the thread');

reset role;
select tests.login(tests.user('exec@m.test'));
select is((select count(*)::int from api.list_order_comments((select d from t_o))), 2, 'an executive reads the thread');
create temp table t_ce as select api.add_order_comment((select d from t_o), 'ขอดูต้นทุนก่อน') as id;
grant select on t_ce to public;
select ok((select id from t_ce) is not null, 'an executive posts');

-- Other shop ----------------------------------------------------------------
reset role;
select tests.login(tests.user('owner@o.test'));
select throws_ok($$ select * from api.list_order_comments((select d from t_o)) $$, 'P0001', 'order.not_found', 'another shop cannot read the thread');
select throws_ok($$ select api.add_order_comment((select d from t_o), 'x') $$, 'P0001', 'order.not_found', 'another shop cannot post');
select throws_ok($$ select api.delete_order_comment((select id from t_c1)) $$, 'P0001', 'comment.not_found', 'another shop cannot delete');

-- Listing -------------------------------------------------------------------
reset role;
update app.sales_order_comments set created_at = '2026-11-01 08:00+07' where id = (select id from t_long);
update app.sales_order_comments set created_at = '2026-11-01 09:00+07' where id = (select id from t_ce);
update app.sales_order_comments set created_at = '2026-11-01 10:00+07' where id = (select id from t_c1);

select tests.login(tests.user('sup2@m.test'));
select is((select array_agg(id) from api.list_order_comments((select d from t_o))),
          array[(select id from t_long), (select id from t_ce), (select id from t_c1)], 'oldest first');
select is((select author_name from api.list_order_comments((select d from t_o)) where id = (select id from t_c1)), 'สมชาย ใจดี', 'author name is the full name');
select is((select author_name from api.list_order_comments((select d from t_o)) where id = (select id from t_ce)), 'exec', 'blank full name falls back to the email name');
select is((select count(*)::int from api.list_order_comments((select d from t_o)) where can_delete), 0, 'another supervisor may delete none of them');
select throws_ok($$ select api.delete_order_comment((select id from t_c1)) $$, 'P0001', 'auth.forbidden', 'another supervisor cannot delete');

reset role;
select tests.login(tests.user('sup@m.test'));
select is((select array_agg(id order by id) from api.list_order_comments((select d from t_o)) where can_delete),
          (select array_agg(id order by id) from (select id from t_c1 union all select id from t_long) s), 'the author may delete their own');

-- Deleting ------------------------------------------------------------------
select lives_ok($$ select api.delete_order_comment((select id from t_c1)) $$, 'the author deletes their comment');

reset role;
select tests.login(tests.user('mgr@m.test'));
select is((select count(*)::int from api.list_order_comments((select d from t_o)) where can_delete), 2, 'a manager may delete every live comment');
select lives_ok($$ select api.delete_order_comment((select id from t_ce)) $$, 'a manager deletes someone else''s comment');
select lives_ok($$ select api.delete_order_comment((select id from t_c1)) $$, 'deleting again is a no-op');
select is((select array_agg(coalesce(body, '<deleted>') order by created_at) from api.list_order_comments((select d from t_o))),
          array[repeat('ก', 2000), '<deleted>', '<deleted>'], 'deleted bodies are not returned; the thread keeps its places');
select is((select count(*)::int from api.list_order_comments((select d from t_o)) where deleted_at is not null and not can_delete), 2, 'deleted comments cannot be deleted again');

reset role;
select is((select deleted_by from app.sales_order_comments where id = (select id from t_c1)), tests.user('sup@m.test'), 'the row stays, marked with who deleted it');
select is((select count(*)::int from audit.logs where table_name = 'sales_order_comments' and record_id = (select id from t_ce)
                                 and (operation = 'INSERT' or diff ? 'deleted_at')), 2, 'post and delete are audited');

-- No direct table access ----------------------------------------------------
select tests.login(tests.user('mgr@m.test'));
select throws_ok($$ select count(*) from app.sales_order_comments $$, '42501', null, 'no direct select');
select throws_ok($$ insert into app.sales_order_comments (sales_order_id, body) values ((select d from t_o), 'x') $$, '42501', null, 'no direct insert');
select throws_ok($$ update app.sales_order_comments set deleted_at = null $$, '42501', null, 'no direct update');
select throws_ok($$ delete from app.sales_order_comments $$, '42501', null, 'no direct delete');

-- Authors who left ----------------------------------------------------------
reset role;
select tests.login(tests.user('gone@m.test'));
create temp table t_cg as select api.add_order_comment((select c from t_o), 'ฝากด้วยนะ') as id;
grant select on t_cg to public;
reset role;
delete from app.memberships where user_id = tests.user('sup@m.test');
select tests.login(tests.user('mgr@m.test'));
select is((select author_name from api.list_order_comments((select d from t_o)) where id = (select id from t_long)), 'สมชาย ใจดี', 'the name stays after the author leaves the shop');
reset role;
delete from auth.users where id = tests.user('gone@m.test');
select tests.login(tests.user('mgr@m.test'));
select is((select coalesce(author_id::text, '-') || '/' || coalesce(author_name, '-') || '/' || body
           from api.list_order_comments((select c from t_o)) where id = (select id from t_cg)), '-/-/ฝากด้วยนะ',
          'a deleted user''s comment stays without an author');

-- Deleting a draft drops its thread -----------------------------------------
reset role;
select tests.login(tests.user('sup2@m.test'));
select api.add_order_comment((select z from t_o), 'ร่างนี้ซ้ำ');
reset role;
select is((select count(*)::int from app.sales_order_comments where sales_order_id = (select z from t_o)), 1, 'the draft has a comment');
select tests.login(tests.user('sup2@m.test'));
-- Lines first: the existing line guard cannot see the parent status during an order cascade.
delete from app.sales_order_items where sales_order_id = (select z from t_o);
delete from app.sales_orders where id = (select z from t_o);
reset role;
select is((select count(*)::int from app.sales_order_comments where sales_order_id = (select z from t_o)), 0, 'deleting a draft removes its comments');

-- po_file_name --------------------------------------------------------------
select tests.login(tests.user('sup2@m.test'));
update app.sales_orders set po_file_path = (select tenant_m from t_ctx) || '/' || id || '/a1b2.pdf', po_file_name = 'ใบสั่งซื้อ ลูกค้า.pdf'
where id = (select d from t_o);
select is((select po_file_name from app.sales_order_files_v where id = (select d from t_o)), 'ใบสั่งซื้อ ลูกค้า.pdf', 'a draft stores the original file name');
update app.sales_orders set po_file_path = null, po_file_name = null where id = (select d from t_o);
select is((select coalesce(po_file_path, '') || coalesce(po_file_name, '') from app.sales_order_files_v where id = (select d from t_o)), '', 'a draft drops its saved file');
select throws_ok($$ update app.sales_orders set po_file_name = 'x.pdf' where id = (select c from t_o) $$, 'P0001', 'order.not_draft', 'a confirmed order keeps its file name');
select throws_ok($$ update app.sales_orders set po_file_path = null, po_file_name = null where id = (select c from t_o) $$, 'P0001', 'order.not_draft', 'a confirmed order keeps its file');

select * from finish();
rollback;
