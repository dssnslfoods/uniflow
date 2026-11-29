-- Signed upload URLs are redeemed by Storage as a superuser (service_role here, past RLS) with the
-- requester in owner_id. The trigger must still keep the file of a non-draft PO.
begin;
\ir ../helpers/auth.sql
select plan(26);

create temp table t_ctx as
select tests.tenant(tests.user('owner@g.test'), 'G') as tenant_g, tests.tenant(tests.user('owner@h.test'), 'H') as tenant_h;
select tests.member((select tenant_g from t_ctx), tests.user('mgr@g.test'), '{manager}');
select tests.member((select tenant_g from t_ctx), tests.user('sup@g.test'), '{supervisor}');
select tests.member((select tenant_g from t_ctx), tests.user('exmgr@g.test'), '{manager}');
select tests.member((select tenant_g from t_ctx), tests.user('gone@g.test'), '{manager}');
select tests.login(tests.user('owner@g.test'));
insert into app.customers (code, name) values ('C1', 'ลูกค้า');
insert into app.sales_orders (customer_id, customer_po_no, due_date)
select c.id, po, '2026-12-31' from app.customers c, unnest(array['D', 'C', 'X', 'E']) po;
insert into app.sales_order_items (sales_order_id, line_no, description, qty) select id, 1, 'งาน', 10 from app.sales_orders;
reset role;
create temp table t_o as select customer_po_no as po, id, tenant_id || '/' || id || '/' as dir
from app.sales_orders where tenant_id = (select tenant_g from t_ctx);
create function tests.path(p_po text, p_file text default 'po.pdf') returns text language sql stable as
$$ select dir || p_file from t_o where po = p_po $$;
-- What a redeemed signed upload URL runs: the Storage upsert, owner from the token.
create function tests.redeem(p_path text, p_owner uuid, p_version text) returns void language sql as $$
  insert into storage.objects (bucket_id, name, owner_id, version) values ('po-files', p_path, p_owner::text, p_version)
  on conflict (bucket_id, name) do update set owner_id = excluded.owner_id, version = excluded.version
$$;
grant select on t_ctx, t_o to public;
grant usage on schema tests to service_role;
grant execute on all functions in schema tests to service_role;
create temp table t_u as select tests.user('sup@g.test') as sup, tests.user('mgr@g.test') as mgr, tests.user('exmgr@g.test') as exmgr,
  tests.user('gone@g.test') as gone, tests.user('owner@g.test') as adm, tests.user('owner@h.test') as other;
grant select on t_u to public;

-- Draft: everyone with a token may upload and overwrite.
set local role service_role;
select lives_ok($$ select tests.redeem(tests.path(po), (select sup from t_u), 'v1') from t_o where po <> 'E' $$, 'a draft takes a supervisor''s signed upload');
select lives_ok($$ select tests.redeem(tests.path('D'), (select sup from t_u), 'v2') $$, 'and an overwrite');
reset role;
select tests.login(tests.user('owner@g.test'));
select api.confirm_sales_order(id) from t_o where po <> 'D';
select api.cancel_sales_order(id, 'ยกเลิก') from t_o where po = 'X';
reset role;
update app.memberships set is_active = false where user_id = (select gone from t_u);
select tests.member((select tenant_g from t_ctx), (select exmgr from t_u), '{supervisor}');

set local role service_role;
select throws_ok($$ select tests.redeem(tests.path('C'), (select sup from t_u), 'evil') $$, '42501', 'order.file_locked', 'the attack: a supervisor''s old token cannot replace a confirmed file');
select throws_ok($$ select tests.redeem(tests.path('X'), (select sup from t_u), 'evil') $$, '42501', 'order.file_locked', 'nor a cancelled one');
select throws_ok($$ select tests.redeem(tests.path('E'), (select sup from t_u), 'evil') $$, '42501', 'order.file_locked', 'nor fill an empty place on a confirmed order');
select throws_ok($$ select tests.redeem(tests.path('C'), (select mgr from t_u), 'v9') $$, '42501', 'order.file_locked', 'a manager''s token cannot overwrite either');
select throws_ok($$ select tests.redeem(tests.path('E', 'a.pdf'), null, 'v9') $$, '42501', 'order.file_locked', 'an upload without an owner is refused');
select throws_ok($$ select tests.redeem(tests.path('E', 'a.pdf'), (select other from t_u), 'v9') $$, '42501', 'order.file_locked', 'an admin of another shop does not count');
select throws_ok($$ select tests.redeem(tests.path('E', 'a.pdf'), (select exmgr from t_u), 'v9') $$, '42501', 'order.file_locked', 'a manager demoted since is refused');
select throws_ok($$ select tests.redeem(tests.path('E', 'a.pdf'), (select gone from t_u), 'v9') $$, '42501', 'order.file_locked', 'so is one who left');
select throws_ok($$ select tests.redeem(upper(tests.path('E', 'a.pdf')), (select sup from t_u), 'v9') $$, '42501', 'order.file_locked', 'upper case is the same folder');
select lives_ok($$ select tests.redeem(tests.path('E', 'a.pdf'), (select mgr from t_u), 'v1') $$, 'a manager adds a file to a confirmed order');
select lives_ok($$ select tests.redeem(tests.path('E', 'b.pdf'), (select adm from t_u), 'v1') $$, 'so does an admin');
select throws_ok($$ update storage.objects set name = tests.path('D', 'x.pdf') where name = tests.path('C') $$, '42501', 'order.file_locked', 'a confirmed file is not renamed away');
select throws_ok($$ update storage.objects set name = tests.path('C', 'x.pdf') where name = tests.path('D') $$, '42501', 'order.file_locked', 'nor one moved in');
select throws_ok($$ update storage.objects set bucket_id = 'job-images' where name = tests.path('C') $$, '42501', 'order.file_locked', 'nor moved to another bucket');
select throws_ok($$ update storage.objects set metadata = '{"size": 1}' where name = tests.path('C') $$, '42501', 'order.file_locked', 'its metadata stays');
select lives_ok($$ update storage.objects set created_at = now() where name = tests.path('C') $$, 'bookkeeping updates still work');
select is((select version from storage.objects where name = tests.path('C')), 'v1', 'the confirmed file is the one that was there');
select lives_ok($$ delete from storage.objects where name = tests.path('C') $$, 'deletes are not the trigger''s business');
select throws_ok($$ select tests.redeem(tests.path('C'), (select sup from t_u), 'evil') $$, '42501', 'order.file_locked', 'after a deletion an old token still plants nothing');
select lives_ok($$ insert into storage.objects (bucket_id, name) values ('job-images', tests.path('C')), ('po-files', 'loose.pdf') $$, 'other buckets and odd names are left alone');
reset role;

select tests.login(tests.user('mgr@g.test'));
select api.reopen_sales_order((select id from t_o where po = 'C'));
reset role;
set local role service_role;
select lives_ok($$ select tests.redeem(tests.path('C'), (select sup from t_u), 'v3') $$, 'reopened: a supervisor uploads again');
select lives_ok($$ select tests.redeem(tests.path('D'), (select sup from t_u), 'v4') $$, 'drafts were never affected');
reset role;

-- The normal path: caller probe under RLS, as the manager.
select tests.login(tests.user('mgr@g.test'));
select lives_ok($$ insert into storage.objects (bucket_id, name, owner_id) values ('po-files', tests.path('E', 'c.pdf'), (select mgr::text from t_u)) $$, 'a manager''s own upload passes policy and trigger');
reset role;
select ok(not has_function_privilege('authenticated', 'app.po_file_guard()', 'execute'), 'the guard is not callable');

select * from finish();
rollback;
