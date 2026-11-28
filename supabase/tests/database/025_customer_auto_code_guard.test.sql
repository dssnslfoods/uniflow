-- A signed-in user with no shop cannot use the auto-code trigger to touch another shop's
-- counter or to learn whether a shop id exists.
begin;
\ir ../helpers/auth.sql
select plan(8);

create temp table t_ctx as
select tests.tenant(tests.user('owner@a.test'), 'A') as tenant_a,
       tests.tenant(tests.user('owner@b.test'), 'B') as tenant_b,
       tests.user('nobody@x.test') as nobody;
grant select on t_ctx to public;

-- Shop B already has a counter.
insert into app.customers (tenant_id, code, name) select tenant_b, null, 'B first' from t_ctx;
select is((select last_no from app.doc_sequences where tenant_id = (select tenant_b from t_ctx) and doc_type = 'CUST'), 1,
          'shop B starts with counter 1');

-- A user with no shop.
select tests.login((select nobody from t_ctx));
select ok(app.tenant_id() is null, 'the no-shop user has no tenant claim');
select throws_ok(format($$ insert into app.customers (tenant_id, name) values (%L, 'Sneaky') $$, (select tenant_b from t_ctx)),
                 '42501', null, 'a no-shop user cannot add a customer to a real shop');
select throws_ok($$ insert into app.customers (tenant_id, name) values ('00000000-0000-0000-0000-000000000001', 'Ghost') $$,
                 '42501', null, 'an unknown shop id gives the same RLS error (no existence oracle)');
reset role;
select is((select last_no from app.doc_sequences where tenant_id = (select tenant_b from t_ctx) and doc_type = 'CUST'), 1,
          'shop B''s counter did not move');
select is((select count(*)::int from app.doc_sequences
           where tenant_id = '00000000-0000-0000-0000-000000000001'), 0, 'no counter row for the unknown shop');

-- Unchanged behaviour: a shop member still gets codes, and so do calls without a JWT.
select tests.login(tests.user('owner@a.test'));
insert into app.customers (name) values ('A via app');
reset role;
select is((select code from app.customers where name = 'A via app'), 'C0001', 'a shop member still gets the next code');
select tests.logout();
insert into app.customers (tenant_id, code, name) select tenant_b, '', 'B seed' from t_ctx;
select is((select code from app.customers where name = 'B seed'), 'C0002', 'an insert without a JWT still gets a code');

select * from finish();
rollback;
