-- A supervisor may add and delete PO files of drafts only; admin and manager are unchanged;
-- executive and staff never write; other shops are out of reach.
-- Deletes run through plain SQL here: RLS is the same check the Storage API goes through.
begin;
\ir ../helpers/auth.sql
select plan(28);

create temp table t_ctx as
select tests.tenant(tests.user('owner@l.test'), 'L') as tenant_l,
       tests.tenant(tests.user('owner@k.test'), 'K') as tenant_k;
grant select on t_ctx to public;
select tests.member((select tenant_l from t_ctx), tests.user('mgr@l.test'), '{manager}');
select tests.member((select tenant_l from t_ctx), tests.user('sup@l.test'), '{supervisor}');
select tests.member((select tenant_l from t_ctx), tests.user('supmgr@l.test'), '{supervisor,manager}');
select tests.member((select tenant_l from t_ctx), tests.user('exec@l.test'), '{executive}');
select tests.member((select tenant_l from t_ctx), tests.user('staff@l.test'), '{staff}');
select tests.member((select tenant_k from t_ctx), tests.user('sup@k.test'), '{supervisor}');

-- Orders: D draft, C confirmed, X cancelled, M confirmed without a file.
select tests.login(tests.user('owner@l.test'));
insert into app.customers (code, name) values ('C1', 'ลูกค้า');
insert into app.sales_orders (customer_id, customer_po_no, due_date)
select c.id, po, '2026-12-31' from app.customers c, unnest(array['D', 'C', 'X', 'M']) po;
insert into app.sales_order_items (sales_order_id, line_no, description, qty) select id, 1, 'งาน', 10 from app.sales_orders;
reset role;
create temp table t_o as
select o.customer_po_no as po, o.id, o.tenant_id || '/' || o.id || '/' as dir
from app.sales_orders o where o.tenant_id = (select tenant_l from t_ctx);
grant select on t_o to public;
create function tests.path(p_po text, p_file text) returns text language sql stable as
$$ select dir || p_file from t_o where po = p_po $$;
-- Counts rows a caller's delete removes (RLS filters silently).
create function tests.try_delete(p_name text) returns int language plpgsql as $$
declare v int;
begin
  perform set_config('storage.allow_delete_query', 'true', true);   -- hosted Storage blocks direct SQL deletes otherwise
  delete from storage.objects where bucket_id = 'po-files' and name = p_name;
  get diagnostics v = row_count;
  return v;
end
$$;
create function tests.try_move(p_from text, p_to text) returns int language plpgsql as $$
declare v int;
begin
  update storage.objects set name = p_to where bucket_id = 'po-files' and name = p_from;
  get diagnostics v = row_count;
  return v;
end
$$;
grant execute on function tests.path(text, text), tests.try_delete(text), tests.try_move(text, text) to authenticated;

select tests.login(tests.user('sup@l.test'));
select lives_ok($$ insert into storage.objects (bucket_id, name) select 'po-files', tests.path(po, 'po.pdf') from t_o $$, 'a supervisor uploads to drafts');
select lives_ok($$ update app.sales_orders o set po_file_path = tests.path(o.customer_po_no, 'po.pdf') where o.customer_po_no <> 'M' $$, 'and attaches them');
select is(tests.try_delete(tests.path('M', 'po.pdf')), 1, 'a supervisor deletes a draft''s file');
reset role;
select tests.login(tests.user('owner@l.test'));
select api.confirm_sales_order(id) from t_o where po in ('C', 'X', 'M');
select api.cancel_sales_order(id, 'ยกเลิก') from t_o where po = 'X';
reset role;

-- Supervisor ----------------------------------------------------------------
select tests.login(tests.user('sup@l.test'));
select is(tests.try_delete(tests.path('C', 'po.pdf')), 0, 'the file of a confirmed order stays');
select is(tests.try_delete(tests.path('X', 'po.pdf')), 0, 'so does that of a cancelled order');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('po-files', tests.path('M', 'po.pdf')) $$, '42501', null, 'a confirmed order without a file gets none');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('po-files', tests.path('C', 'new.pdf')) $$, '42501', null, 'no new file beside a confirmed order''s');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('po-files', (select tenant_l from t_ctx) || '/' || upper((select id::text from t_o where po = 'C')) || '/new.pdf') $$, '42501', null, 'nor with the order id in upper case');
select is(tests.try_move(tests.path('C', 'po.pdf'), tests.path('D', 'moved.pdf')), 0, 'a confirmed order''s file cannot be moved away');
select is((select count(*)::int from storage.objects where name = tests.path('C', 'po.pdf')), 1, 'the file is still there to read');
select lives_ok($$ insert into storage.objects (bucket_id, name) values ('po-files', tests.path('D', 'v2.pdf')) $$, 'drafts still take a new file');
select is(tests.try_delete(tests.path('D', 'po.pdf')), 1, 'and the old one of a draft can go');
reset role;

-- Aliases: the stored path must be the plain name of an object in the order's own folder.
select tests.login(tests.user('sup@l.test'));
create temp table t_bad (p text);
insert into t_bad values
  (tests.path('C', 'po.pdf')),                  -- another order's folder
  ((select tenant_l from t_ctx) || '/misc/p.pdf'),
  (tests.path('D', 'p%2Epdf')), (tests.path('D', 'p.pdf?x')), (tests.path('D', 'p.pdf#x')),
  (tests.path('D', '../misc/p.pdf')), (tests.path('D', '..')), (tests.path('D', 'p\q.pdf')),
  (tests.path('D', 'p.pdf ')), (tests.path('D', E'p.pdf\n')), (tests.path('D', E'p\t.pdf')), (tests.path('D', '')),
  ('/' || tests.path('D', 'p.pdf')), (upper(tests.path('D', 'p.pdf')));
create function pg_temp.accepted() returns text language plpgsql as $$
declare r record; v text := '';
begin
  for r in select p from t_bad loop
    begin
      update app.sales_orders set po_file_path = r.p where id = (select id from t_o where po = 'D');
      v := v || '[' || r.p || ']';
    exception when check_violation then null;
    end;
  end loop;
  return v;
end
$$;
select is(pg_temp.accepted(), '', 'no alias path can be attached to a draft');
select lives_ok($$ update app.sales_orders set po_file_path = tests.path('D', 'po-1764392829123.pdf') where id = (select id from t_o where po = 'D') $$, 'the app''s own file names can');
select lives_ok($$ update app.sales_orders set po_file_path = tests.path('D', 'po-1764392829123.scan 2 (a)') where id = (select id from t_o where po = 'D') $$, 'also from a file with no extension');
select is(app.po_file_locked((select tenant_l from t_ctx) || '/not-an-id/p.pdf'), false, 'other folder names are no error');
reset role;

-- Reopened to draft: the supervisor may work on it again.
select tests.login(tests.user('mgr@l.test'));
select api.reopen_sales_order((select id from t_o where po = 'C'));
reset role;
select tests.login(tests.user('sup@l.test'));
select lives_ok($$ insert into storage.objects (bucket_id, name) values ('po-files', tests.path('C', 'v2.pdf')) $$, 'reopened: a supervisor uploads again');
select is(tests.try_delete(tests.path('C', 'v2.pdf')), 1, 'and deletes');
reset role;
select tests.login(tests.user('owner@l.test'));
select api.confirm_sales_order((select id from t_o where po = 'C'));
reset role;

-- Executive, staff, another shop -------------------------------------------
select tests.login(tests.user('exec@l.test'));
select is(tests.try_delete(tests.path('C', 'po.pdf')) + tests.try_delete(tests.path('D', 'v2.pdf')), 0, 'an executive deletes nothing');
reset role;
select tests.login(tests.user('staff@l.test'));
select is(tests.try_delete(tests.path('C', 'po.pdf')) + tests.try_delete(tests.path('D', 'v2.pdf')), 0, 'staff deletes nothing');
select ok(not app.po_file_locked(tests.path('C', 'po.pdf')), 'and learns nothing from the lock check');
reset role;
select tests.login(tests.user('sup@k.test'));
select is(tests.try_delete(tests.path('C', 'po.pdf')) + tests.try_delete(tests.path('D', 'v2.pdf')), 0, 'another shop''s supervisor deletes nothing');
select ok(not app.po_file_locked(tests.path('C', 'po.pdf')), 'and learns nothing either');
select throws_ok($$ insert into storage.objects (bucket_id, name) values ('po-files', tests.path('D', 'k.pdf')) $$, '42501', null, 'nor uploads here');
reset role;
select ok(not has_function_privilege('anon', 'app.po_file_locked(text)', 'execute'), 'anon cannot call the lock check');

-- Admin and manager: as before ----------------------------------------------
select tests.login(tests.user('mgr@l.test'));
select is(tests.try_delete(tests.path('C', 'po.pdf')), 1, 'a manager still deletes a confirmed order''s file');
select lives_ok($$ insert into storage.objects (bucket_id, name, owner_id) values ('po-files', tests.path('C', 'po.pdf'), auth.uid()::text) $$, 'and uploads one');
reset role;
select tests.login(tests.user('supmgr@l.test'));
select is(tests.try_delete(tests.path('C', 'po.pdf')), 1, 'a supervisor who is also a manager counts as a manager');
reset role;

select * from finish();
rollback;
