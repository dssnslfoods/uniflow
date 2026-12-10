-- Design step chat (docs/design/design-step-chat-design.md, owner decisions 2026-12-10 §12.1).
-- A step with step_type = 'design' carries a message thread so the shop and the designer can go
-- back and forth until the artwork is settled. Every role in the shop reads and posts (admin,
-- executive, manager, supervisor, staff); messages may carry images or PDFs of the artwork.
-- The chat is not a gate: it never blocks starting, finishing or moving the step.
--   * Posting: design steps of released jobs only (approved .. partially_delivered); a job still
--     in planning re-creates its steps on every save, and a completed/cancelled job is read-only.
--   * Delete (soft): the author, or an admin/manager. No edit in v1.
--   * New message -> app.notify to everyone who posted before, the step's assignee and the
--     current operators of the step's machine, minus the sender. If that leaves nobody, the
--     active supervisors of the shop are told instead (Q2), again minus the sender.
-- All access goes through api.*; the tables have no direct grants, so the body and files of a
-- deleted message never leave the database through PostgREST.

create table app.job_step_messages (
  id           uuid primary key default gen_random_uuid(),
  tenant_id    uuid not null default app.tenant_id() references app.tenants on delete cascade,
  job_step_id  uuid not null,
  body         text check (body is null or length(btrim(body)) between 1 and 2000),  -- null = files only
  author_id    uuid default auth.uid() references auth.users on delete set null,     -- null = user deleted
  created_at   timestamptz not null default now(),
  deleted_at   timestamptz,
  deleted_by   uuid,
  unique (tenant_id, id),
  -- A step removed by edit_workflow (or its job deleted) takes its thread with it (Q3).
  foreign key (tenant_id, job_step_id) references app.job_steps (tenant_id, id) on delete cascade
);
create index on app.job_step_messages (tenant_id, job_step_id, created_at);

create table app.job_step_message_files (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null default app.tenant_id() references app.tenants on delete cascade,
  message_id  uuid not null,
  file_path   text not null unique,                -- <tenant>/<job>/<step>/<uuid>.<ext>
  file_name   text not null check (length(file_name) between 1 and 255),
  mime_type   text not null check (mime_type in ('image/jpeg', 'image/png', 'image/webp', 'application/pdf')),
  size_bytes  int  not null check (size_bytes between 1 and 20971520),
  width       int check (width > 0),
  height      int check (height > 0),
  sort_order  smallint not null default 0,
  foreign key (tenant_id, message_id) references app.job_step_messages (tenant_id, id) on delete cascade
);
create index on app.job_step_message_files (tenant_id, message_id);

alter table app.job_step_messages enable row level security;
alter table app.job_step_message_files enable row level security;
-- Defense in depth only: authenticated has no table privileges at all.
create policy tenant_read on app.job_step_messages for select to authenticated using (tenant_id = app.tenant_id());
create policy tenant_read on app.job_step_message_files for select to authenticated using (tenant_id = app.tenant_id());
revoke all on app.job_step_messages, app.job_step_message_files from public, anon, authenticated;

select audit.enable('app.job_step_messages');
select audit.enable('app.job_step_message_files');

-- Storage helpers -------------------------------------------------------------
-- Security definer because authenticated cannot read the chat tables directly.

-- Is the file attached to any message (deleted or not) of the caller's shop? Linked files are
-- never removed by users.
create function app.step_chat_file_linked(p_name text) returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from app.job_step_message_files f
                 where f.file_path = p_name and f.tenant_id = app.tenant_id())
$$;

-- Readable: attached to a live message of the caller's shop, or uploaded by the caller and not
-- attached yet (the composer shows a preview before sending).
create function app.step_chat_file_readable(p_name text, p_owner text) returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
           select 1 from app.job_step_message_files f
           join app.job_step_messages m on m.id = f.message_id
           where f.file_path = p_name and f.tenant_id = app.tenant_id() and m.deleted_at is null)
      or (p_owner is not null and p_owner = auth.uid()::text
          and not exists (select 1 from app.job_step_message_files f where f.file_path = p_name))
$$;

-- Upload target: exactly <tenant>/<job>/<step>/<file>, the step is a design step of a job of the
-- caller's shop, and that job takes messages (released, not closed).
create function app.step_chat_upload_ok(p_name text) returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce(array_length(string_to_array(p_name, '/'), 1) = 4, false)
     and split_part(p_name, '/', 1) = app.tenant_id()::text
     and split_part(p_name, '/', 2) ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
     and split_part(p_name, '/', 3) ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
     and split_part(p_name, '/', 4) <> ''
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

revoke execute on function app.step_chat_file_linked(text), app.step_chat_file_readable(text, text),
  app.step_chat_upload_ok(text) from public, anon;
grant execute on function app.step_chat_file_linked(text), app.step_chat_file_readable(text, text),
  app.step_chat_upload_ok(text) to authenticated;

-- File names are shown to others: drop control and format characters (Unicode Cc, Cf: bidi
-- overrides U+202A-202E / U+2066-2069, zero-width characters, tags...) and trim.
create function app.step_chat_clean_name(p_name text) returns text
language sql immutable
set search_path = ''
as $$
  select btrim(regexp_replace(p_name,
    '[\u0001-\u001F\u007F-\u009F\u00AD\u0600-\u0605\u061C\u06DD\u070F\u0890\u0891\u08E2\u180E\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u206F\uFEFF\uFFF9-\uFFFB\U000110BD\U000110CD\U00013430-\U0001343F\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0001\U000E0020-\U000E007F]',
    '', 'g'))
$$;
revoke execute on function app.step_chat_clean_name(text) from public, anon;

-- The uploaded object behind a path, as Storage recorded it: it must exist in step-chat-files and
-- belong to the caller. o_found is null where Storage is absent (plain PostgreSQL tests without
-- the shim). Storage keeps the uploader in owner_id (text); older versions only in owner (uuid).
create function app.step_chat_stored_file(p_path text, out o_found boolean, out o_size jsonb, out o_mime text)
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
     where o.bucket_id = ''step-chat-files'' and o.name = $1 and o.%I::text = $2 limit 1', v_col)
  into v_meta using p_path, auth.uid()::text;
  o_found := v_meta is not null;
  o_size := v_meta -> 'size';
  o_mime := v_meta ->> 'mimetype';
end
$$;
revoke execute on function app.step_chat_stored_file(text) from public, anon;

-- A whole JSON number in 1..p_max; with p_optional a missing key or JSON null also passes.
create function app.step_chat_int_ok(p_value jsonb, p_max int, p_optional boolean) returns boolean
language plpgsql immutable
set search_path = ''
as $$
begin
  if p_value is null or jsonb_typeof(p_value) = 'null' then
    return p_optional;
  end if;
  if jsonb_typeof(p_value) <> 'number' then
    return false;
  end if;
  return (p_value #>> '{}')::numeric between 1 and p_max
     and (p_value #>> '{}')::numeric = trunc((p_value #>> '{}')::numeric);
end
$$;
revoke execute on function app.step_chat_int_ok(jsonb, int, boolean) from public, anon;

-- Commands -------------------------------------------------------------------

-- Oldest first. Deleted messages keep their row but return no body and no attachments.
-- author_name is read past profiles_read so people who left the shop keep their name.
-- Readable in every job status and even if the step is no longer a design step.
create function api.list_step_messages(p_step uuid)
returns table (
  id uuid, body text, author_id uuid, author_name text,
  created_at timestamptz, deleted_at timestamptz, can_delete boolean,
  attachments jsonb
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_mod boolean;
begin
  perform app.require_role('admin', 'executive', 'manager', 'supervisor', 'staff');
  if not exists (select 1 from app.job_steps s where s.id = p_step and s.tenant_id = v_tenant) then
    perform app.fail('step.not_found');
  end if;
  v_mod := app.has_role('admin', 'manager');

  return query
  select m.id,
         case when m.deleted_at is null then m.body end,
         m.author_id,
         coalesce(nullif(btrim(p.full_name), ''), nullif(split_part(u.email::text, '@', 1), '')),
         m.created_at,
         m.deleted_at,
         m.deleted_at is null and (m.author_id = auth.uid() or v_mod),
         case when m.deleted_at is null then
           (select coalesce(jsonb_agg(jsonb_build_object(
                     'id', f.id, 'file_path', f.file_path, 'file_name', f.file_name,
                     'mime_type', f.mime_type, 'size_bytes', f.size_bytes,
                     'width', f.width, 'height', f.height)
                   order by f.sort_order, f.id), '[]'::jsonb)
            from app.job_step_message_files f
            where f.message_id = m.id and f.tenant_id = v_tenant)
         end
  from app.job_step_messages m
  left join auth.users u on u.id = m.author_id
  left join app.profiles p on p.id = m.author_id
  where m.tenant_id = v_tenant and m.job_step_id = p_step
  order by m.created_at, m.id;
end
$$;

-- p_files: [{file_path, file_name, mime_type, size_bytes, width?, height?}], at most 5. The files
-- are uploaded first to step-chat-files at <tenant>/<job>/<step>/<name>.
create function api.add_step_message(p_step uuid, p_body text default null, p_files jsonb default '[]')
returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
  v_step   app.job_steps;
  v_job    app.jobs;
  v_body   text := nullif(btrim(p_body), '');
  v_files  jsonb := coalesce(p_files, '[]'::jsonb);
  v_prefix text;
  v_f      jsonb;
  v_path   text;
  v_name   text;
  v_mime   text;
  v_size   jsonb;
  v_obj    record;
  v_clean  jsonb := '[]';
  v_seen   text[] := '{}';
  v_id     uuid;
  v_users  uuid[];
  v_author text;
begin
  perform app.require_role('admin', 'executive', 'manager', 'supervisor', 'staff');
  select * into v_step from app.job_steps where id = p_step and tenant_id = v_tenant for share;
  if not found then
    perform app.fail('step.not_found');
  end if;
  if v_step.step_type <> 'design' then
    perform app.fail('chat.not_design_step');
  end if;
  select * into v_job from app.jobs where id = v_step.job_id;
  if v_job.status in ('planning', 'pending_approval') then
    perform app.fail('chat.job_not_released');
  end if;
  if v_job.status in ('completed', 'cancelled') then
    perform app.fail('chat.job_closed');   -- Q1: read-only once the job is closed
  end if;
  -- Flood guard: at most 30 messages per person per step per minute.
  if (select count(*) from app.job_step_messages m
      where m.job_step_id = p_step and m.tenant_id = v_tenant and m.author_id = auth.uid()
        and m.created_at > now() - interval '1 minute') >= 30 then
    perform app.fail('chat.rate_limited');
  end if;

  if jsonb_typeof(v_files) <> 'array' then
    perform app.fail('chat.bad_file');
  end if;
  if v_body is null and jsonb_array_length(v_files) = 0 then
    perform app.fail('chat.empty');
  end if;
  if length(v_body) > 2000 then
    perform app.fail('chat.too_long');
  end if;
  if jsonb_array_length(v_files) > 5 then
    perform app.fail('chat.too_many_files');
  end if;

  -- Every file must sit directly in this step's folder of this shop, once.
  v_prefix := v_tenant::text || '/' || v_job.id::text || '/' || p_step::text || '/';
  for v_f in select value from jsonb_array_elements(v_files) loop
    if jsonb_typeof(v_f) <> 'object' then
      perform app.fail('chat.bad_file');
    end if;
    v_path := v_f ->> 'file_path';
    v_name := v_f ->> 'file_name';
    -- One check at a time: a cast is only tried once the value is known to be a JSON number.
    if v_path is null
       or left(v_path, length(v_prefix)) <> v_prefix
       or substr(v_path, length(v_prefix) + 1) !~ '^[^/]+$'
       or v_path = any (v_seen)
       or exists (select 1 from app.job_step_message_files where file_path = v_path) then
      perform app.fail('chat.bad_file');
    end if;
    v_name := app.step_chat_clean_name(v_name);
    if v_name is null or v_name = '' or length(v_name) > 255 then
      perform app.fail('chat.bad_file');
    end if;
    -- Type and size come from what Storage recorded for the caller's upload, not from the client.
    v_mime := v_f ->> 'mime_type';
    v_size := v_f -> 'size_bytes';
    select * into v_obj from app.step_chat_stored_file(v_path);
    if v_obj.o_found is not null then
      if not v_obj.o_found then
        perform app.fail('chat.bad_file');
      end if;
      v_mime := coalesce(v_obj.o_mime, v_mime);
      v_size := coalesce(v_obj.o_size, v_size);
    end if;
    if coalesce(v_mime, '') not in ('image/jpeg', 'image/png', 'image/webp', 'application/pdf') then
      perform app.fail('chat.bad_file');
    end if;
    if not app.step_chat_int_ok(v_size, 20971520, false)
       or not app.step_chat_int_ok(v_f -> 'width', 2147483647, true)
       or not app.step_chat_int_ok(v_f -> 'height', 2147483647, true) then
      perform app.fail('chat.bad_file');
    end if;
    v_seen := v_seen || v_path;
    v_clean := v_clean || jsonb_build_array(jsonb_build_object(
      'file_path', v_path, 'file_name', v_name, 'mime_type', v_mime, 'size_bytes', v_size,
      'width', v_f -> 'width', 'height', v_f -> 'height'));
  end loop;

  insert into app.job_step_messages (tenant_id, job_step_id, body, author_id)
  values (v_tenant, p_step, v_body, auth.uid())
  returning id into v_id;

  insert into app.job_step_message_files (tenant_id, message_id, file_path, file_name, mime_type, size_bytes, width, height, sort_order)
  select v_tenant, v_id, f.value ->> 'file_path', f.value ->> 'file_name', f.value ->> 'mime_type',
         (f.value ->> 'size_bytes')::numeric::int, (f.value ->> 'width')::numeric::int, (f.value ->> 'height')::numeric::int,
         (f.ordinality - 1)::smallint
  from jsonb_array_elements(v_clean) with ordinality f;

  -- Recipients: earlier posters (deleted messages count) + assignee + current machine operators,
  -- active non-support members only, minus the sender.
  v_users := array(
    select distinct x.u
    from (
      select m.author_id as u from app.job_step_messages m where m.job_step_id = p_step and m.tenant_id = v_tenant
      union select v_step.assignee_id
      union select ms.user_id from app.machine_operators o
              join app.memberships ms on ms.id = o.membership_id
             where o.machine_id = v_step.machine_id and o.tenant_id = v_tenant
    ) x
    join app.memberships mm on mm.user_id = x.u and mm.tenant_id = v_tenant
                           and mm.is_active and not mm.is_support
    where x.u is distinct from auth.uid());
  -- Q2 fallback: nobody else is involved yet -> the shop's active supervisors.
  if cardinality(v_users) = 0 then
    v_users := array(
      select u from unnest(app.members_with(v_tenant, '{supervisor}')) u
      where u is distinct from auth.uid());
  end if;

  if cardinality(v_users) > 0 then
    select coalesce(nullif(btrim(p.full_name), ''), nullif(split_part(u.email::text, '@', 1), ''))
    into v_author
    from auth.users u left join app.profiles p on p.id = u.id
    where u.id = auth.uid();

    -- No message text in the params: a notification is not removed when the message is deleted.
    perform app.notify(v_tenant, v_users, 'step_message',
      jsonb_build_object('job_no', v_job.job_no, 'title', v_job.title, 'author', v_author),
      '/jobs/' || v_job.id || '/steps/' || p_step);
  end if;
  return v_id;
end
$$;

-- Soft delete: the row, body and files stay for the record; the API and Storage stop serving
-- them. Allowed in every job status (moderation). Idempotent.
create function api.delete_step_message(p_message uuid) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_m app.job_step_messages;
begin
  perform app.require_role('admin', 'executive', 'manager', 'supervisor', 'staff');
  select * into v_m from app.job_step_messages
  where id = p_message and tenant_id = app.tenant_id()
  for update;
  if not found then
    perform app.fail('chat.not_found');
  end if;
  if v_m.author_id is distinct from auth.uid() and not app.has_role('admin', 'manager') then
    perform app.fail('auth.forbidden');
  end if;
  if v_m.deleted_at is not null then
    return;
  end if;
  update app.job_step_messages
  set deleted_at = now(), deleted_by = auth.uid()
  where id = p_message;
end
$$;

-- Live (not deleted) messages per step of a job, for the badge on the step list. Steps without
-- live messages are not returned (count 0).
create function api.step_message_counts(p_job uuid)
returns table (job_step_id uuid, message_count int, last_at timestamptz)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_tenant uuid := app.tenant_id();
begin
  perform app.require_role('admin', 'executive', 'manager', 'supervisor', 'staff');
  if not exists (select 1 from app.jobs j where j.id = p_job and j.tenant_id = v_tenant) then
    perform app.fail('job.not_found');
  end if;

  return query
  select m.job_step_id, count(*)::int, max(m.created_at)
  from app.job_step_messages m
  join app.job_steps s on s.id = m.job_step_id and s.tenant_id = v_tenant
  where m.tenant_id = v_tenant and s.job_id = p_job and m.deleted_at is null
  group by m.job_step_id;
end
$$;

revoke execute on function api.list_step_messages(uuid), api.add_step_message(uuid, text, jsonb),
  api.delete_step_message(uuid), api.step_message_counts(uuid) from public, anon;
grant execute on function api.list_step_messages(uuid), api.add_step_message(uuid, text, jsonb),
  api.delete_step_message(uuid), api.step_message_counts(uuid) to authenticated;

-- Files (Storage). Path: <tenant_id>/<job_id>/<step_id>/<uuid>.<ext>. Originals, not shrunk
-- (artwork detail matters): 20 MB, jpeg/png/webp/pdf. Skipped where Storage is absent.
do $$
begin
  if to_regclass('storage.objects') is null then
    return;
  end if;

  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('step-chat-files', 'step-chat-files', false, 20971520,
          array['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
  on conflict (id) do nothing;

  -- Read: own shop's files attached to a live message, or the caller's own upload not yet attached.
  create policy step_chat_files_read on storage.objects for select to authenticated
    using (bucket_id = 'step-chat-files' and (storage.foldername(name))[1] = app.tenant_id()::text
           and app.has_role('admin', 'executive', 'manager', 'supervisor', 'staff')
           and app.step_chat_file_readable(name, owner_id));
  -- Upload: only into <tenant>/<job>/<step>/<file> of a design step that currently takes messages.
  create policy step_chat_files_insert on storage.objects for insert to authenticated
    with check (bucket_id = 'step-chat-files' and (storage.foldername(name))[1] = app.tenant_id()::text
                and app.has_role('admin', 'executive', 'manager', 'supervisor', 'staff')
                and app.step_chat_upload_ok(name));
  -- Delete: only the caller's own upload that never got attached (clean-up after a failed send).
  create policy step_chat_files_delete on storage.objects for delete to authenticated
    using (bucket_id = 'step-chat-files' and (storage.foldername(name))[1] = app.tenant_id()::text
           and owner_id = auth.uid()::text and not app.step_chat_file_linked(name));
end
$$;

-- Realtime: a bare "changed" ping on the tenant board topic (no message text); clients refetch
-- the thread. Installed only where Supabase Realtime exists.
do $$
begin
  if to_regproc('realtime.send') is null then
    return;
  end if;
  create trigger broadcast after insert or update on app.job_step_messages
    for each statement execute function app.broadcast_board();
end
$$;
