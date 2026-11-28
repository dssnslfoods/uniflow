-- Tighten the auto-code guard (security review, Low x2): a signed-in user with no shop
-- (self sign-up, removed staff, suspended shop) used to pass the guard, so the trigger
-- locked another shop's counter and an unknown shop id gave a FK error instead of RLS's 42501.
-- Same function otherwise; trigger app.customers.auto_code keeps pointing at it.

create or replace function app.customers_auto_code() returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_no   int;
  v_code text;
begin
  if new.code is not null and btrim(new.code) <> '' then
    return new;
  end if;
  if new.tenant_id is null then
    return new;  -- let the not-null constraint report it
  end if;
  -- Any signed-in user (with or without a shop) aiming at a shop other than their own:
  -- leave the row alone so RLS rejects it without this definer function touching that
  -- shop's counter (no lock on it, no FK error revealing whether the shop exists).
  -- Calls with no JWT (service role, migrations, seeds) are not affected.
  if auth.uid() is not null and new.tenant_id is distinct from app.tenant_id() then
    return new;
  end if;

  -- Upsert takes the row lock, so concurrent inserts for one shop serialise here.
  insert into app.doc_sequences as s (tenant_id, doc_type, period, last_no)
  values (new.tenant_id, 'CUST', '-',
          coalesce((select max(substring(c.code from 2)::int)
                    from app.customers c
                    where c.tenant_id = new.tenant_id
                      and c.code ~ '^C[0-9]{1,9}$'), 0) + 1)
  on conflict (tenant_id, doc_type, period) do update set last_no = s.last_no + 1
  returning last_no into v_no;

  loop
    v_code := 'C' || case when v_no < 10000 then lpad(v_no::text, 4, '0') else v_no::text end;
    exit when not exists (select 1 from app.customers c
                          where c.tenant_id = new.tenant_id and c.code = v_code);
    -- Taken (e.g. a manual code): move the counter past it.
    update app.doc_sequences
       set last_no = last_no + 1
     where tenant_id = new.tenant_id and doc_type = 'CUST' and period = '-'
    returning last_no into v_no;
  end loop;

  new.code := v_code;
  return new;
end
$$;
revoke execute on function app.customers_auto_code() from public;
