-- Design step chat, security review M1 (docs/design/design-step-chat-design.md §13).
-- A Storage signed URL is a token for bucket + path and is served without RLS, so a URL minted
-- while a message was live kept working after the message was soft-deleted. The fix moves the
-- files of a deleted message to quarantine/<original path> through the Storage API (Edge Function
-- delete-step-message, service role) and records the new path here. The original path then
-- returns 404; quarantine/ is outside every tenant folder, so no policy lets a user read, upload
-- or delete there. Quarantined files are kept for the record (owner decision 2026-12-10: no purge).
--
-- The hourly sweep (Edge Function step-chat-sweep, called by pg_cron through pg_net) finishes
-- moves that did not complete and removes orphaned objects:
--   * uploads never attached to a message, after a 24 h grace (the composer previews them);
--   * files whose step (or job, or shop) is gone: the cascade removed their rows.
-- Nothing under quarantine/ is ever removed (owner decision D2: kept forever).
-- Direct SQL on storage.objects is never used to change objects: the Storage API owns them.

-- Files still to move: attached to a deleted message and not yet under quarantine/. o_source /
-- o_target say whether the object exists at the original / quarantine path (null where Storage
-- is absent), so a move that went through but was not recorded can just be recorded.
create function api.step_chat_files_to_quarantine(p_message uuid default null, p_limit int default 200)
returns table (file_id uuid, file_path text, target_path text, o_source boolean, o_target boolean)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_storage boolean := to_regclass('storage.objects') is not null;
begin
  return query
  select f.id, f.file_path, 'quarantine/' || f.file_path,
         case when v_storage then exists (select 1 from storage.objects o
                                          where o.bucket_id = 'step-chat-files' and o.name = f.file_path) end,
         case when v_storage then exists (select 1 from storage.objects o
                                          where o.bucket_id = 'step-chat-files' and o.name = 'quarantine/' || f.file_path) end
  from app.job_step_message_files f
  join app.job_step_messages m on m.id = f.message_id and m.tenant_id = f.tenant_id
  where m.deleted_at is not null
    and left(f.file_path, 11) <> 'quarantine/'
    and (p_message is null or m.id = p_message)
  order by m.deleted_at, f.id
  limit greatest(least(coalesce(p_limit, 200), 1000), 1);
end
$$;

-- Record a finished move. Only to quarantine/<current path>, only for a deleted message.
-- Idempotent: a file already recorded at that path is left as it is.
create function api.step_chat_mark_quarantined(p_file uuid, p_new_path text) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_path    text;
  v_deleted timestamptz;
begin
  select f.file_path, m.deleted_at into v_path, v_deleted
  from app.job_step_message_files f
  join app.job_step_messages m on m.id = f.message_id and m.tenant_id = f.tenant_id
  where f.id = p_file
  for update of f;
  if not found then
    perform app.fail('chat.not_found');
  end if;
  if v_path = p_new_path and left(v_path, 11) = 'quarantine/' then
    return;
  end if;
  if v_deleted is null or left(v_path, 11) = 'quarantine/' or p_new_path is distinct from 'quarantine/' || v_path then
    perform app.fail('chat.bad_file');
  end if;
  update app.job_step_message_files set file_path = p_new_path where id = p_file;
end
$$;

-- Objects in step-chat-files that no file row references and that can go. Never anything under
-- quarantine/: those are kept for the record (owner decision D2), even once their row is gone.
-- Outside quarantine/: its step no longer exists, or it was uploaded more than p_grace ago
-- (api.add_step_message no longer accepts uploads that old, see app.step_chat_stored_file).
create function api.step_chat_orphans(p_limit int default 500, p_grace interval default interval '24 hours')
returns table (name text)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_uuid constant text := '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$';
begin
  if to_regclass('storage.objects') is null then
    return;
  end if;
  return query
  select o.name
  from storage.objects o
  where o.bucket_id = 'step-chat-files'
    and o.name is not null
    and left(o.name, 11) <> 'quarantine/'
    and not exists (select 1 from app.job_step_message_files f
                    where f.file_path in (o.name, 'quarantine/' || o.name))
    and (o.created_at < now() - coalesce(p_grace, interval '24 hours')
         or split_part(o.name, '/', 3) !~* v_uuid
         or not exists (select 1 from app.job_steps s
                        where s.id = case when split_part(o.name, '/', 3) ~* v_uuid
                                          then split_part(o.name, '/', 3)::uuid end))
  order by o.created_at, o.name
  limit greatest(least(coalesce(p_limit, 500), 1000), 1);
end
$$;

revoke execute on function api.step_chat_files_to_quarantine(uuid, int), api.step_chat_mark_quarantined(uuid, text),
  api.step_chat_orphans(int, interval) from public, anon, authenticated;
grant execute on function api.step_chat_files_to_quarantine(uuid, int), api.step_chat_mark_quarantined(uuid, text),
  api.step_chat_orphans(int, interval) to service_role;

-- Upload target: as before, and never a path a file row points at, nor the original path of a
-- quarantined file (an old signed URL for that path must not start serving something again; this
-- also covers the moment between the move and recording it).
create or replace function app.step_chat_upload_ok(p_name text) returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce(array_length(string_to_array(p_name, '/'), 1) = 4, false)
     and split_part(p_name, '/', 1) = app.tenant_id()::text
     and split_part(p_name, '/', 2) ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
     and split_part(p_name, '/', 3) ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
     and split_part(p_name, '/', 4) <> ''
     and not exists (select 1 from app.job_step_message_files f where f.file_path in (p_name, 'quarantine/' || p_name))
     and exists (
       select 1 from app.job_steps s
       join app.jobs j on j.id = s.job_id and j.tenant_id = s.tenant_id
       join app.processes p on p.id = s.process_id and p.tenant_id = s.tenant_id
       where s.id = case when split_part(p_name, '/', 3) ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
                         then split_part(p_name, '/', 3)::uuid end
         and j.id = case when split_part(p_name, '/', 2) ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
                         then split_part(p_name, '/', 2)::uuid end
         and s.tenant_id = app.tenant_id()
         and s.step_type = 'design' and p.step_type = 'design'
         and j.status in ('approved', 'in_production', 'on_hold', 'ready_to_deliver', 'partially_delivered'))
$$;

-- The uploaded object behind a path (as in 20261210000001), but only an upload from the last 23 h:
-- the sweep removes unattached uploads after 24 h, so an older one must not be attached now
-- (it could be removed right after). The client uploads at send time, so users never hit this.
create or replace function app.step_chat_stored_file(p_path text, out o_found boolean, out o_size jsonb, out o_mime text)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_meta jsonb;
  v_col  text;
begin
  if to_regclass('storage.objects') is null then
    return;
  end if;
  select case
           when exists (select 1 from pg_catalog.pg_attribute
                        where attrelid = 'storage.objects'::regclass and attname = 'owner_id' and not attisdropped)
             then 'owner_id'
           when exists (select 1 from pg_catalog.pg_attribute
                        where attrelid = 'storage.objects'::regclass and attname = 'owner' and not attisdropped)
             then 'owner'
         end into v_col;
  if v_col is null or auth.uid() is null then
    o_found := false;
    return;
  end if;
  execute format(
    'select coalesce(o.metadata, ''{}''::jsonb) from storage.objects o
     where o.bucket_id = ''step-chat-files'' and o.name = $1 and o.%I::text = $2
       and o.created_at > now() - interval ''23 hours'' limit 1', v_col)
  into v_meta using p_path, auth.uid()::text;
  o_found := v_meta is not null;
  o_size := v_meta -> 'size';
  o_mime := v_meta ->> 'mimetype';
end
$$;

-- Hourly sweep: POST to the step-chat-sweep Edge Function with the shared secret. Needs pg_net
-- and two Vault secrets set once by the owner on hosted: project_url and step_chat_sweep_secret.
-- Until then it does nothing. Dynamic SQL so it compiles where pg_net / Vault are absent.
create function app.step_chat_sweep_kick() returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_url    text;
  v_secret text;
begin
  if to_regproc('net.http_post') is null or to_regclass('vault.decrypted_secrets') is null then
    return;
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1' into v_url using 'project_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1' into v_secret using 'step_chat_sweep_secret';
  if coalesce(v_url, '') = '' or coalesce(v_secret, '') = '' then
    return;
  end if;
  execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 60000)'
    using rtrim(v_url, '/') || '/functions/v1/step-chat-sweep', '{}'::jsonb,
          jsonb_build_object('Content-Type', 'application/json', 'x-sweep-secret', v_secret);
end
$$;
revoke execute on function app.step_chat_sweep_kick() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('uniflow-step-chat-sweep', '7 * * * *', 'select app.step_chat_sweep_kick()');
  end if;
end
$$;
