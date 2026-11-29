-- D-25: Staff cannot read the PO file or its path/name; admin, executive, manager and supervisor
-- can, in their own shop only. Signing or downloading a file needs select on storage.objects.
begin;
\ir ../helpers/auth.sql
select plan(43);

create temp table t_ctx as
select tests.tenant(tests.user('owner@p.test'), 'P') as tenant_p,
       tests.tenant(tests.user('owner@q.test'), 'Q') as tenant_q;
grant select on t_ctx to public;
select tests.member((select tenant_p from t_ctx), tests.user('exec@p.test'), '{executive}');
select tests.member((select tenant_p from t_ctx), tests.user('mgr@p.test'), '{manager}');
select tests.member((select tenant_p from t_ctx), tests.user('sup@p.test'), '{supervisor}');
select tests.member((select tenant_p from t_ctx), tests.user('staff@p.test'), '{staff}');
select tests.member((select tenant_p from t_ctx), tests.user('both@p.test'), '{staff,supervisor}');

-- One order with a PO file per shop, uploaded by the shop's own admin.
select tests.login(tests.user('owner@p.test'));
insert into app.customers (code, name) values ('C1', 'ลูกค้า P');
insert into app.sales_orders (customer_id, customer_po_no, due_date) select id, 'PO-P', '2026-12-31' from app.customers;
insert into storage.objects (bucket_id, name)
select 'po-files', tenant_id || '/' || id || '/po-1.pdf' from app.sales_orders;
select lives_ok($$ update app.sales_orders set po_file_path = tenant_id || '/' || id || '/po-1.pdf', po_file_name = 'ใบสั่งซื้อ.pdf' where customer_po_no = 'PO-P' $$,
  'an admin attaches the file to a draft');
reset role;
select tests.login(tests.user('owner@q.test'));
insert into app.customers (code, name) values ('C1', 'ลูกค้า Q');
insert into app.sales_orders (customer_id, customer_po_no, due_date) select id, 'PO-Q', '2026-12-31' from app.customers;
insert into storage.objects (bucket_id, name)
select 'po-files', tenant_id || '/' || id || '/po-1.pdf' from app.sales_orders;
update app.sales_orders set po_file_path = tenant_id || '/' || id || '/po-1.pdf', po_file_name = 'Q.pdf';
reset role;
create temp table t_f as
select o.customer_po_no as po, o.id, o.po_file_path as path from app.sales_orders o where o.customer_po_no in ('PO-P', 'PO-Q');
grant select on t_f to public;

-- Staff ---------------------------------------------------------------------
select tests.login(tests.user('staff@p.test'));
select throws_ok($$ select po_file_path from app.sales_orders $$, '42501', 'permission denied for table sales_orders', 'staff cannot read the path');
select throws_ok($$ select po_file_name from app.sales_orders $$, '42501', 'permission denied for table sales_orders', 'nor the file name');
select throws_ok($$ select * from app.sales_orders $$, '42501', 'permission denied for table sales_orders', 'nor every column at once');
select throws_ok($$ select id from app.sales_orders where po_file_path like '%' $$, '42501', 'permission denied for table sales_orders', 'nor filter on the path');
select throws_ok($$ update app.sales_orders set note = 'x' returning po_file_path $$, '42501', 'permission denied for table sales_orders', 'nor get it back from an update');
select is((select count(*)::int from app.sales_order_files_v), 0, 'the file view is empty for staff');
select is((select count(*)::int from storage.objects where bucket_id = 'po-files'), 0, 'staff lists no PO files');
select is((select count(*)::int from storage.objects where name = (select path from t_f where po = 'PO-P')), 0, 'and cannot sign one even with the exact path');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('po-files', (select tenant_p from t_ctx) || '/x/staff.pdf') $$, '42501', null, 'staff cannot upload a PO file');
-- What staff screens read (shop floor, jobs, board, delivery) still works.
select is((select count(*)::int from (
    select id, doc_no, customer_po_no, po_date, due_date, status, customer_id, delivery_info, note, confirmed_at, created_at
    from app.sales_orders) o), 1, 'staff still reads the rest of the order');
reset role;

-- The four roles that work with POs ----------------------------------------
create function tests.sees_po(p_email text, p_label text) returns setof text language plpgsql as $$
begin
  perform tests.login(tests.user(p_email));
  return next is((select po_file_path from app.sales_order_files_v), (select path from t_f where po = 'PO-P'), p_label || ' reads the path');
  return next is((select po_file_name from app.sales_order_files_v), 'ใบสั่งซื้อ.pdf', p_label || ' reads the file name');
  return next is((select string_agg(name, ',') from storage.objects where bucket_id = 'po-files'), (select path from t_f where po = 'PO-P'), p_label || ' can sign the file, and only the own shop''s');
  return next throws_ok('select po_file_path from app.sales_orders', '42501', 'permission denied for table sales_orders', p_label || ' reads it through the view only');
  perform set_config('role', 'none', true);
end
$$;
grant execute on function tests.sees_po(text, text) to public;
select tests.sees_po('owner@p.test', 'admin');
select tests.sees_po('exec@p.test', 'executive');
select tests.sees_po('mgr@p.test', 'manager');
select tests.sees_po('sup@p.test', 'supervisor');
select tests.sees_po('both@p.test', 'staff who is also a supervisor');

-- Writing is unchanged: a supervisor saves a draft and replaces its file.
select tests.login(tests.user('sup@p.test'));
select lives_ok($$ update app.sales_orders set po_file_path = null, po_file_name = null where id = (select id from t_f where po = 'PO-P') $$, 'a supervisor clears the file of a draft');
select lives_ok($$ update app.sales_orders set po_file_path = (select path from t_f where po = 'PO-P'), po_file_name = 'ใหม่.pdf' where id = (select id from t_f where po = 'PO-P') $$, 'and sets it again');
select is((select po_file_name from app.sales_order_files_v), 'ใหม่.pdf', 'the view shows the new name');
select lives_ok($$ insert into app.sales_orders (customer_id, customer_po_no, due_date) select id, 'PO-P2', '2026-12-31' from app.customers returning id $$, 'and creates a new order');
reset role;

-- Other shops ---------------------------------------------------------------
select tests.login(tests.user('owner@q.test'));
select is((select string_agg(po_file_name, ',') from app.sales_order_files_v), 'Q.pdf', 'the admin of another shop sees only that shop''s file row');
select is((select count(*)::int from storage.objects where name = (select path from t_f where po = 'PO-P')), 0, 'and cannot sign this shop''s file');
reset role;
select tests.login(tests.user('stranger@p.test'));
select is((select count(*)::int from app.sales_order_files_v), 0, 'a user with no shop sees no file rows');
select is((select count(*)::int from storage.objects where bucket_id = 'po-files'), 0, 'and no files');
reset role;

-- A member whose roles drop to staff loses access at the next token.
select tests.member((select tenant_p from t_ctx), tests.user('both@p.test'), '{staff}');
select tests.login(tests.user('both@p.test'));
select is((select count(*)::int from app.sales_order_files_v) + (select count(*)::int from storage.objects where bucket_id = 'po-files'), 0, 'demoted to staff: no rows, no files');
reset role;

-- Not signed in.
select ok(not has_table_privilege('anon', 'app.sales_order_files_v', 'select')
          and not has_any_column_privilege('anon', 'app.sales_orders', 'select'), 'anon has no grant on the view or the table');
select ok(not has_table_privilege('authenticated', 'app.sales_order_files_v', 'insert, update, delete'), 'the view is read-only');
-- Guards the column list: everything else stays readable.
select is((select string_agg(column_name::text, ',' order by column_name) from information_schema.columns
           where table_schema = 'app' and table_name = 'sales_orders'
             and not has_column_privilege('authenticated', 'app.sales_orders', column_name, 'select')),
          'po_file_name,po_file_path', 'only the two file columns are withdrawn');

select * from finish();
rollback;
