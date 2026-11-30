-- D-27: the details of an issued delivery note can be corrected. Quantities cannot, so jobs
-- and the PO keep their status. deliveries is audited: every change keeps old and new values.
create function api.update_delivery(
  p_delivery uuid, p_delivered_at timestamptz, p_receiver text, p_address text, p_note text
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform app.require_role('admin', 'manager', 'supervisor');
  perform app.require_module('delivery');
  if p_delivered_at is null then
    perform app.fail('delivery.date_required');
  end if;
  -- Browsers cannot format an infinite or far-off date, which would break the whole list.
  if p_delivered_at not between '2000-01-01' and '2100-01-01' then
    perform app.fail('delivery.date_invalid');
  end if;
  update app.deliveries
  set delivered_at = p_delivered_at, receiver_name = nullif(trim(p_receiver), ''),
      address = nullif(trim(p_address), ''), note = nullif(trim(p_note), '')
  where id = p_delivery and tenant_id = app.tenant_id();
  if not found then
    perform app.fail('delivery.not_found');
  end if;
end
$$;

revoke execute on function api.update_delivery(uuid, timestamptz, text, text, text) from public, anon;
grant execute on function api.update_delivery(uuid, timestamptz, text, text, text) to authenticated;
