-- Owner decision 2026-12-12 (later the same day): a shop can add a person with any email address,
-- and nobody has to confirm their email. This takes back part b of section 10 in
-- 20261212000001_uat_round2.sql (the block on unconfirmed accounts); part a stays: a shop can rename
-- or set the password only of logins it created itself.
--
-- Known risk the owner accepted: with email confirmation off, someone can register a colleague's
-- address before the colleague is invited, and is then let into the shop when the colleague is added.

create or replace function api.add_member(p_email text, p_roles app.role[]) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_user   uuid;
  v_id     uuid;
begin
  perform app.require_role('admin');
  if coalesce(cardinality(p_roles), 0) = 0 then
    perform app.fail('member.roles_required');
  end if;

  select id into v_user from auth.users where lower(email) = lower(trim(p_email));
  if v_user is null then
    perform app.fail('member.user_not_found');
  end if;

  select id into v_id from app.memberships where tenant_id = v_tenant and user_id = v_user;
  if v_id is null or not (select is_active from app.memberships where id = v_id) then
    perform app.assert_plan_limit(v_tenant, 'users');
  end if;

  insert into app.memberships (tenant_id, user_id, roles, created_by)
  values (v_tenant, v_user, p_roles, auth.uid())
  on conflict (tenant_id, user_id) do update set roles = excluded.roles, is_active = true
  returning id into v_id;
  return v_id;
end
$$;

create or replace function api.admin_add_member(p_tenant uuid, p_email text, p_roles app.role[]) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_id   uuid;
begin
  perform app.require_platform_admin();
  if not exists (select 1 from app.tenants where id = p_tenant) then
    perform app.fail('tenant.not_found');
  end if;
  if coalesce(cardinality(p_roles), 0) = 0 then
    perform app.fail('member.roles_required');
  end if;
  select id into v_user from auth.users where lower(email) = lower(trim(p_email));
  if v_user is null then
    perform app.fail('member.user_not_found');
  end if;

  select id into v_id from app.memberships where tenant_id = p_tenant and user_id = v_user;
  if v_id is null or not (select is_active from app.memberships where id = v_id) then
    perform app.assert_plan_limit(p_tenant, 'users');
  end if;

  insert into app.memberships (tenant_id, user_id, roles, created_by)
  values (p_tenant, v_user, p_roles, auth.uid())
  on conflict (tenant_id, user_id) do update set roles = excluded.roles, is_active = true, is_support = false
  returning id into v_id;
  return v_id;
end
$$;

drop function if exists app.assert_email_confirmed(uuid);
