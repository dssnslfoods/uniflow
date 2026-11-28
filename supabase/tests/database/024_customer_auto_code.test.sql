-- New customers get a running code C0001, C0002 ... per shop when none is given.
begin;
\ir ../helpers/auth.sql
select plan(16);

create temp table t_ctx as
select tests.tenant(tests.user('owner@a.test'), 'A') as tenant_a,
       tests.tenant(tests.user('owner@b.test'), 'B') as tenant_b,
       tests.tenant(tests.user('owner@c.test'), 'C') as tenant_c;
grant select on t_ctx to public;

-- Empty shop: blank and NULL both get codes, starting at C0001.
insert into app.customers (tenant_id, code, name) select tenant_a, null, 'First' from t_ctx;
select is((select code from app.customers where name = 'First'), 'C0001', 'NULL code on an empty shop gives C0001');
insert into app.customers (tenant_id, code, name) select tenant_a, '   ', 'Second' from t_ctx;
select is((select code from app.customers where name = 'Second'), 'C0002', 'blank code gives the next one');

-- Explicit code kept as-is.
insert into app.customers (tenant_id, code, name) select tenant_a, 'C-SIAM', 'Siam' from t_ctx;
select is((select code from app.customers where name = 'Siam'), 'C-SIAM', 'an explicit code is kept');

-- A manual code in the way is skipped.
insert into app.customers (tenant_id, code, name) select tenant_a, 'C0003', 'Manual' from t_ctx;
insert into app.customers (tenant_id, code, name) select tenant_a, null, 'Third' from t_ctx;
select is((select code from app.customers where name = 'Third'), 'C0004', 'a taken code is skipped');
insert into app.customers (tenant_id, code, name) select tenant_a, null, 'Fourth' from t_ctx;
select is((select code from app.customers where name = 'Fourth'), 'C0005', 'and the counter carries on after it');

-- Shop B already has codes (one soft-deleted, one non-numeric) before its first auto code.
insert into app.customers (tenant_id, code, name, deleted_at) select tenant_b, c.code, c.name, c.deleted_at
from t_ctx, (values ('C0005', 'B5', null::timestamptz), ('C0007', 'B7 gone', now()),
                    ('C-ZZZ', 'B words', null), ('C99999X', 'B junk', null), ('X0900', 'B other', null)) c(code, name, deleted_at);
insert into app.customers (tenant_id, code, name) select tenant_b, '', 'B next' from t_ctx;
select is((select code from app.customers where name = 'B next'), 'C0008',
          'first auto code follows the highest existing one, soft-deleted included, non-numeric ignored');

-- Shops count separately.
insert into app.customers (tenant_id, code, name) select tenant_a, null, 'Fifth' from t_ctx;
select is((select code from app.customers where name = 'Fifth'), 'C0006', 'shop A is not affected by shop B');
select is((select last_no from app.doc_sequences where tenant_id = (select tenant_b from t_ctx) and doc_type = 'CUST'), 8,
          'shop B has its own counter');

-- Past four digits: C9999 -> C10000 (not truncated).
insert into app.customers (tenant_id, code, name) select tenant_c, 'C9998', 'C old' from t_ctx;
insert into app.customers (tenant_id, code, name) select tenant_c, null, 'C 9999' from t_ctx;
insert into app.customers (tenant_id, code, name) select tenant_c, null, 'C 10000' from t_ctx;
select is((select code from app.customers where name = 'C 9999'), 'C9999', 'C9998 is followed by C9999');
select is((select code from app.customers where name = 'C 10000'), 'C10000', 'C9999 is followed by C10000');

-- Through the API path: a signed-in admin inserting without a code.
select tests.login(tests.user('owner@a.test'));
select lives_ok($$ insert into app.customers (name) values ('Via app') $$, 'an admin can add a customer without a code');
select is((select code from app.customers where name = 'Via app'), 'C0007', 'and gets the next code for their shop');
-- Aiming at another shop: RLS rejects it and that shop's counter is untouched.
select throws_ok(format($$ insert into app.customers (tenant_id, name) values (%L, 'Sneaky') $$, (select tenant_b from t_ctx)),
                 '42501', null, 'a user cannot add a customer to another shop');
select throws_ok($$ insert into app.customers (tenant_id, name) values ('00000000-0000-0000-0000-000000000001', 'Ghost') $$,
                 '42501', null, 'an unknown shop id gives the same RLS error (no existence oracle)');
reset role;
select is((select last_no from app.doc_sequences where tenant_id = (select tenant_b from t_ctx) and doc_type = 'CUST'), 8,
          'the other shop''s counter did not move');

select ok(not has_function_privilege('authenticated', 'app.customers_auto_code()', 'execute'),
          'signed-in users cannot call the trigger function directly');

select * from finish();
rollback;
