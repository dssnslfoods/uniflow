-- Design step chat: every role posts on design steps of released jobs, files in step-chat-files,
-- soft delete by the author or an admin/manager, notifications (+ supervisor fallback, Q2),
-- read-only once the job is closed, tenant isolation for the API and Storage.
begin;
\ir ../helpers/auth.sql
select plan(160);

create temp table t_ctx as
select tests.tenant(tests.user('owner@i.test'), 'I') as tenant_i,
       tests.tenant(tests.user('owner@j.test'), 'J') as tenant_j;
grant select on t_ctx to public;
select tests.member((select tenant_i from t_ctx), tests.user('mgr@i.test'), '{manager}');
select tests.member((select tenant_i from t_ctx), tests.user('admin@i.test'), '{admin}');
select tests.member((select tenant_i from t_ctx), tests.user('sup@i.test'), '{supervisor}');
select tests.member((select tenant_i from t_ctx), tests.user('sup2@i.test'), '{supervisor}');
select tests.member((select tenant_i from t_ctx), tests.user('exec@i.test'), '{executive}');
select tests.member((select tenant_i from t_ctx), tests.user('staff@i.test'), '{staff}');
select tests.member((select tenant_i from t_ctx), tests.user('gone@i.test'), '{staff}');
create temp table t_b as
select tests.member((select tenant_i from t_ctx), tests.user('staff2@i.test'), '{staff}') as membership;
grant select on t_b to public;
select tests.user('outsider@x.test');
update app.tenants set settings = jsonb_set(settings, '{allow_self_approval}', 'true');
update app.profiles set full_name = 'สมศรี ออกแบบ' where id = tests.user('staff@i.test');
update app.profiles set full_name = '  ' where id = tests.user('exec@i.test');

-- Job in shop I: d1 design on machine D1, d2 design without machine, p internal.
select tests.login(tests.user('owner@i.test'));
insert into app.processes (code, name, step_type) values ('DESIGN', 'ออกแบบ', 'design'), ('PRINT', 'พิมพ์', 'internal');
insert into app.machines (code, name, max_cap_per_hour) values ('D1', 'เครื่องออกแบบ', 10);
insert into app.machine_processes (machine_id, process_id)
select m.id, p.id from app.machines m, app.processes p where p.code = 'DESIGN';
insert into app.customers (code, name) values ('C1', 'ลูกค้า');
insert into app.sales_orders (customer_id, customer_po_no, po_date, due_date)
select id, 'PO-1', '2026-11-01', '2026-12-01' from app.customers;
insert into app.sales_order_items (sales_order_id, line_no, description, qty, uom, unit_price)
select id, 1, 'งาน', 100, 'ชิ้น', 1 from app.sales_orders;
select api.confirm_sales_order((select id from app.sales_orders));
create temp table t_job as
select api.create_job((select id from app.sales_orders), 'โบรชัวร์', null,
  jsonb_build_array(jsonb_build_object('sales_order_item_id', (select id from app.sales_order_items), 'qty', 100))) as id;
grant select on t_job to public;
insert into app.job_steps (job_id, seq, process_id, step_type, machine_id, planned_qty)
select (select id from t_job), 1, p.id, 'design', (select id from app.machines), 100 from app.processes p where p.code = 'DESIGN';
insert into app.job_steps (job_id, seq, process_id, step_type, planned_qty)
select (select id from t_job), 2, p.id, 'design', 100 from app.processes p where p.code = 'DESIGN';
insert into app.job_steps (job_id, seq, process_id, step_type, planned_qty)
select (select id from t_job), 3, p.id, 'internal', 100 from app.processes p where p.code = 'PRINT';
reset role;
create temp table t_s as
select (select id from app.job_steps where seq = 1) as d1,
       (select id from app.job_steps where seq = 2) as d2,
       (select id from app.job_steps where seq = 3) as p,
       (select id from app.machines where code = 'D1') as machine;
grant select on t_s to public;

create function tests.chat_path(p_step uuid, p_name text) returns text language sql as $$
  select (select tenant_i from t_ctx)::text || '/' || (select id from t_job)::text || '/' || p_step::text || '/' || p_name
$$;
create function tests.chat_file(p_path text, p_mime text default 'image/jpeg', p_size jsonb default '1000') returns jsonb language sql as $$
  select jsonb_build_object('file_path', p_path, 'file_name', 'artwork', 'mime_type', p_mime, 'size_bytes', p_size)
$$;
create function tests.unread(p_email text) returns int language sql as $$
  select count(*)::int from app.notifications
  where user_id = tests.user(p_email) and kind = 'step_message' and read_at is null
$$;
-- Upload as the logged-in user, as Storage does (owner_id = uploader, metadata = size/mimetype).
create function tests.upload(p_path text, p_meta jsonb default null) returns void language sql as $$
  insert into storage.objects (bucket_id, name, owner_id, metadata) values ('step-chat-files', p_path, auth.uid()::text, p_meta)
$$;
grant execute on function tests.chat_path(uuid, text), tests.chat_file(text, text, jsonb), tests.upload(text, jsonb) to authenticated;

-- 1. Released jobs only --------------------------------------------------------------------
select tests.login(tests.user('staff@i.test'));
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x') $$, 'P0001', 'chat.job_not_released', 'planning: no chat yet');
select throws_ok($$ select tests.upload(tests.chat_path((select d1 from t_s), 'early.jpg')) $$, '42501', null, 'planning: no uploads either');
reset role;
select tests.login(tests.user('owner@i.test'));
select api.submit_po_plan((select id from app.sales_orders));
reset role;
select tests.login(tests.user('staff@i.test'));
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x') $$, 'P0001', 'chat.job_not_released', 'pending approval: no chat yet');
select is((select count(*)::int from api.step_message_counts((select id from t_job))), 0, 'counts work before release (none)');
reset role;
select tests.login(tests.user('owner@i.test'));
select api.approve_po_plan((select id from app.sales_orders));
reset role;
select is((select status::text from app.jobs), 'approved', 'the plan is approved');

-- 10a. First post, nobody involved yet -> active supervisors (Q2 fallback) ----------------
select tests.login(tests.user('staff@i.test'));
create temp table t_m1 as select api.add_step_message((select d1 from t_s), '  ส่งแบบร่างแรก  ') as id;
grant select on t_m1 to public;
select ok((select id from t_m1) is not null, 'staff posts on the approved job');
reset role;
select is((select body from app.job_step_messages where id = (select id from t_m1)), 'ส่งแบบร่างแรก', 'the body is trimmed');
select is((select author_id from app.job_step_messages where id = (select id from t_m1)), tests.user('staff@i.test'), 'the author is the poster');
select is(tests.unread('sup@i.test') + tests.unread('sup2@i.test'), 2, 'fallback: both supervisors are told');
select is((select count(*)::int from app.notifications where kind = 'step_message'), 2, 'nobody else is told (not the sender, not managers)');
select is((select link from app.notifications where user_id = tests.user('sup@i.test') and kind = 'step_message'),
          '/jobs/' || (select id from t_job) || '/steps/' || (select d1 from t_s), 'the link opens the step');
select is((select params from app.notifications where user_id = tests.user('sup@i.test') and kind = 'step_message'),
          jsonb_build_object('job_no', (select job_no from app.jobs), 'title', 'โบรชัวร์', 'author', 'สมศรี ออกแบบ'),
          'params: job no, title and author, no message text');
update app.notifications set read_at = now();

-- 10b. Machine operator B is told; the fallback is not used once someone is involved -------
insert into app.machine_operators (tenant_id, machine_id, membership_id)
select (select tenant_i from t_ctx), (select machine from t_s), (select membership from t_b);
select tests.login(tests.user('staff@i.test'));
select lives_ok($$ select api.add_step_message((select d1 from t_s), 'รอบสอง') $$, 'A posts again');
reset role;
select is(tests.unread('staff2@i.test'), 1, 'the machine operator B is told');
select is(tests.unread('sup@i.test') + tests.unread('sup2@i.test'), 0, 'no fallback when someone is involved');
select is(tests.unread('staff@i.test'), 0, 'the sender is not told');

select tests.login(tests.user('staff2@i.test'));
select lives_ok($$ select api.add_step_message((select d1 from t_s), 'รับทราบ') $$, 'B replies');
reset role;
select is(tests.unread('staff@i.test'), 1, 'A (an earlier poster) is told');
select is(tests.unread('staff2@i.test'), 1, 'B gets nothing for the own reply');

select tests.login(tests.user('staff@i.test'));
select api.add_step_message((select d1 from t_s), 'แก้สี');
select api.add_step_message((select d1 from t_s), 'แก้ฟอนต์');
reset role;
select is(tests.unread('staff2@i.test'), 1, 'bursts within 10 minutes stay one unread notification');

-- 10c. A deactivated earlier poster is not told
select tests.login(tests.user('gone@i.test'));
select api.add_step_message((select d1 from t_s), 'ฝากด้วย');
reset role;
update app.memberships set is_active = false where user_id = tests.user('gone@i.test');
update app.notifications set read_at = now();
select tests.login(tests.user('staff@i.test'));
select api.add_step_message((select d1 from t_s), 'ล่าสุด');
reset role;
select is(tests.unread('gone@i.test'), 0, 'an inactive member is not told');
select is(tests.unread('staff2@i.test'), 1, 'active ones still are');

-- 10d. Fallback leaves out the sender (a supervisor posting first on d2)
update app.notifications set read_at = now();
select tests.login(tests.user('sup@i.test'));
select lives_ok($$ select api.add_step_message((select d2 from t_s), 'เริ่มคุยแบบที่สอง') $$, 'a supervisor posts');
reset role;
select is(tests.unread('sup2@i.test'), 1, 'fallback: the other supervisor is told');
select is(tests.unread('sup@i.test'), 0, 'fallback: not the supervisor who posted');
select is((select count(*)::int from app.notifications where kind = 'step_message' and read_at is null), 1, 'and nobody else');

-- 2. Roles -------------------------------------------------------------------------------
select tests.login(tests.user('exec@i.test'));
create temp table t_mx as select api.add_step_message((select d2 from t_s), 'ผู้บริหารเห็นด้วย') as id;
grant select on t_mx to public;
select ok((select id from t_mx) is not null, 'an executive posts');
reset role;
select tests.login(tests.user('mgr@i.test'));
select lives_ok($$ select api.add_step_message((select d2 from t_s), 'ผู้จัดการ') $$, 'a manager posts');
reset role;
select tests.login(tests.user('admin@i.test'));
select lives_ok($$ select api.add_step_message((select d2 from t_s), 'แอดมิน') $$, 'an admin posts');
reset role;
select tests.login(tests.user('outsider@x.test'));
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x') $$, 'P0001', 'auth.forbidden', 'a user without a role in the shop cannot post');
select throws_ok($$ select * from api.list_step_messages((select d1 from t_s)) $$, 'P0001', 'auth.forbidden', 'nor read');
reset role;
select tests.login(tests.user('gone@i.test'));
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x') $$, 'P0001', 'auth.forbidden', 'a deactivated member cannot post');
reset role;

-- 3-5. Validation ------------------------------------------------------------------------
select tests.login(tests.user('staff@i.test'));
select throws_ok($$ select api.add_step_message((select p from t_s), 'x') $$, 'P0001', 'chat.not_design_step', 'no chat on an internal step');
select throws_ok($$ select api.add_step_message(gen_random_uuid(), 'x') $$, 'P0001', 'step.not_found', 'an unknown step is not found');
select throws_ok($$ select api.add_step_message((select d1 from t_s), '   ') $$, 'P0001', 'chat.empty', 'blank body, no files');
select throws_ok($$ select api.add_step_message((select d1 from t_s), null, null) $$, 'P0001', 'chat.empty', 'null body, null files');
select throws_ok($$ select api.add_step_message((select d1 from t_s)) $$, 'P0001', 'chat.empty', 'nothing at all');
select lives_ok($$ select api.add_step_message((select d1 from t_s), repeat('ก', 2000)) $$, '2000 characters is allowed');
select throws_ok($$ select api.add_step_message((select d1 from t_s), repeat('ก', 2001)) $$, 'P0001', 'chat.too_long', '2001 characters is refused');
select throws_ok($$ select api.add_step_message((select d1 from t_s), null,
    (select jsonb_agg(tests.chat_file(tests.chat_path((select d1 from t_s), 'm' || i || '.jpg'))) from generate_series(1, 6) i)) $$,
  'P0001', 'chat.too_many_files', 'six files are refused');
select tests.upload(tests.chat_path((select d1 from t_s), 'm' || i || '.jpg')) from generate_series(1, 5) i;
select tests.upload(tests.chat_path((select d1 from t_s), 'a.jpg'));
select lives_ok($$ select api.add_step_message((select d1 from t_s), null,
    (select jsonb_agg(tests.chat_file(tests.chat_path((select d1 from t_s), 'm' || i || '.jpg'))) from generate_series(1, 5) i)) $$,
  'five files are allowed');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d2 from t_s), 'a.jpg')))) $$,
  'P0001', 'chat.bad_file', 'a file in another step''s folder');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(
    (select tenant_i from t_ctx) || '/' || gen_random_uuid() || '/' || (select d1 from t_s) || '/a.jpg'))) $$,
  'P0001', 'chat.bad_file', 'a file in another job''s folder');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(
    (select tenant_j from t_ctx) || '/' || (select id from t_job) || '/' || (select d1 from t_s) || '/a.jpg'))) $$,
  'P0001', 'chat.bad_file', 'a file in another shop''s folder');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'sub/a.jpg')))) $$,
  'P0001', 'chat.bad_file', 'a file in a sub-folder');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'a.jpg'), 'text/plain'))) $$,
  'P0001', 'chat.bad_file', 'text/plain is refused');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'a.jpg'), 'image/jpeg', '0'))) $$,
  'P0001', 'chat.bad_file', 'size 0 is refused');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'a.jpg'), 'image/jpeg', '20971521'))) $$,
  'P0001', 'chat.bad_file', 'over 20 MB is refused');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'a.jpg'), 'image/jpeg', '"big"'))) $$,
  'P0001', 'chat.bad_file', 'a non-numeric size is refused');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(
    tests.chat_file(tests.chat_path((select d1 from t_s), 'a.jpg')) || '{"width": "wide"}')) $$,
  'P0001', 'chat.bad_file', 'a non-numeric width is refused');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(
    tests.chat_file(tests.chat_path((select d1 from t_s), 'a.jpg')) || '{"file_name": ""}')) $$,
  'P0001', 'chat.bad_file', 'an empty file name is refused');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(
    tests.chat_file(tests.chat_path((select d1 from t_s), 'a.jpg')), tests.chat_file(tests.chat_path((select d1 from t_s), 'a.jpg')))) $$,
  'P0001', 'chat.bad_file', 'the same path twice in one message');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'm1.jpg')))) $$,
  'P0001', 'chat.bad_file', 'a path already attached to a message');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', '{"file_path": "x"}') $$,
  'P0001', 'chat.bad_file', 'p_files must be an array');
-- The upload must exist and be the caller's; Storage's size/type win over the client's.
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'none.jpg')))) $$,
  'P0001', 'chat.bad_file', 'a file that was never uploaded');
select tests.upload(tests.chat_path((select d1 from t_s), 'meta.jpg'), '{"size": 777, "mimetype": "image/png"}');
select tests.upload(tests.chat_path((select d1 from t_s), 'txt.jpg'), '{"size": 10, "mimetype": "text/plain"}');
select tests.upload(tests.chat_path((select d1 from t_s), 'huge.jpg'), '{"size": 30000000, "mimetype": "image/jpeg"}');
select tests.upload(tests.chat_path((select d1 from t_s), 'bidi.pdf'));
select tests.upload(tests.chat_path((select d1 from t_s), 'zw.pdf'));
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'txt.jpg')))) $$,
  'P0001', 'chat.bad_file', 'Storage says text/plain: refused whatever the client claims');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'huge.jpg')))) $$,
  'P0001', 'chat.bad_file', 'Storage says over 20 MB: refused whatever the client claims');
create temp table t_meta as select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(
  tests.chat_file(tests.chat_path((select d1 from t_s), 'meta.jpg'), 'image/jpeg', '1000'),
  tests.chat_file(tests.chat_path((select d1 from t_s), 'bidi.pdf'), 'application/pdf') || jsonb_build_object('file_name', E'  evil\u202Efdp.exe\u200B  '))) as id;
grant select on t_meta to public;
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(
    tests.chat_file(tests.chat_path((select d1 from t_s), 'zw.pdf'), 'application/pdf') || jsonb_build_object('file_name', E'\u202E\u2066\u200B\u0007'))) $$,
  'P0001', 'chat.bad_file', 'a name of only control/format characters is refused');
reset role;
select is((select mime_type || ':' || size_bytes from app.job_step_message_files where file_path like '%/meta.jpg'), 'image/png:777',
          'type and size are taken from Storage, not the client');
select is((select file_name from app.job_step_message_files where file_path like '%/bidi.pdf'), 'evilfdp.exe',
          'bidi overrides and zero-width characters are stripped from the name');
select tests.login(tests.user('staff2@i.test'));
select tests.upload(tests.chat_path((select d1 from t_s), 'b.jpg'));
reset role;
select tests.login(tests.user('staff@i.test'));
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x', jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 'b.jpg')))) $$,
  'P0001', 'chat.bad_file', 'someone else''s upload cannot be attached');

-- 6. List --------------------------------------------------------------------------------
select tests.upload(tests.chat_path((select d1 from t_s), 'z.pdf'), '{"size": 20971520, "mimetype": "application/pdf"}');
select tests.upload(tests.chat_path((select d1 from t_s), 'a.png'));
create temp table t_mf as select api.add_step_message((select d1 from t_s), null, jsonb_build_array(
  tests.chat_file(tests.chat_path((select d1 from t_s), 'z.pdf'), 'application/pdf', '20971520'),
  tests.chat_file(tests.chat_path((select d1 from t_s), 'a.png'), 'image/png', '500') || '{"width": 1600, "height": 1200.0}')) as id;
grant select on t_mf to public;
reset role;
-- Everything above ran in one transaction (same now()); spread the times to check the order.
update app.job_step_messages set created_at = created_at - interval '1 hour' where id = (select id from t_m1);
update app.job_step_messages set created_at = created_at + interval '1 hour' where id = (select id from t_mf);
select tests.login(tests.user('staff2@i.test'));
select is((select id from api.list_step_messages((select d1 from t_s)) order by created_at, id limit 1), (select id from t_m1), 'oldest first: the first message');
select is((select array_agg(id) from api.list_step_messages((select d1 from t_s))) [1], (select id from t_m1), 'the function itself returns oldest first');
select is((select (array_agg(id))[array_length(array_agg(id), 1)] from api.list_step_messages((select d1 from t_s))), (select id from t_mf), 'and newest last');
select is((select author_name from api.list_step_messages((select d1 from t_s)) where id = (select id from t_m1)), 'สมศรี ออกแบบ', 'author_name from the profile');
select is((select body from api.list_step_messages((select d1 from t_s)) where id = (select id from t_mf)), null, 'a files-only message has no body');
select is((select jsonb_agg(a ->> 'file_name' || ':' || (a ->> 'mime_type')) from api.list_step_messages((select d1 from t_s)) l, jsonb_array_elements(l.attachments) a
           where l.id = (select id from t_mf)),
          '["artwork:application/pdf", "artwork:image/png"]'::jsonb, 'attachments keep the order they were sent in');
select is((select (l.attachments -> 1) - 'id' from api.list_step_messages((select d1 from t_s)) l where l.id = (select id from t_mf)),
          jsonb_build_object('file_path', tests.chat_path((select d1 from t_s), 'a.png'), 'file_name', 'artwork', 'mime_type', 'image/png',
                             'size_bytes', 500, 'width', 1600, 'height', 1200),
          'attachment fields');
select is((select attachments from api.list_step_messages((select d1 from t_s)) where id = (select id from t_m1)), '[]'::jsonb, 'a text-only message has an empty attachment list');
select is((select can_delete from api.list_step_messages((select d1 from t_s)) where id = (select id from t_m1)), false, 'B cannot delete A''s message');
reset role;
select tests.login(tests.user('exec@i.test'));
select is((select author_name from api.list_step_messages((select d2 from t_s)) where id = (select id from t_mx)), 'exec', 'blank full name falls back to the e-mail name');
select is((select can_delete from api.list_step_messages((select d2 from t_s)) where id = (select id from t_mx)), true, 'the author may delete');
reset role;

-- Storage --------------------------------------------------------------------------------
select tests.login(tests.user('staff@i.test'));
select lives_ok($$ insert into storage.objects (bucket_id, name, owner_id)
                   values ('step-chat-files', tests.chat_path((select d1 from t_s), 's1.jpg'), auth.uid()::text),
                          ('step-chat-files', tests.chat_path((select d1 from t_s), 's2.jpg'), auth.uid()::text) $$, 'staff uploads to the own shop');
select throws_ok($$ insert into storage.objects (bucket_id, name, owner_id)
                    values ('step-chat-files', (select tenant_j from t_ctx) || '/x/y/s.jpg', auth.uid()::text) $$, '42501', null, 'not into another shop''s folder');
select throws_ok($$ select tests.upload(tests.chat_path((select p from t_s), 'p.jpg')) $$, '42501', null, 'not into a non-design step''s folder');
select throws_ok($$ select tests.upload((select tenant_i from t_ctx) || '/' || (select id from t_job) || '/x.jpg') $$, '42501', null, 'not a 3-part path');
select throws_ok($$ select tests.upload(tests.chat_path((select d1 from t_s), 'sub/x.jpg')) $$, '42501', null, 'not a 5-part path');
select throws_ok($$ select tests.upload((select tenant_i from t_ctx) || '/' || gen_random_uuid() || '/' || (select d1 from t_s) || '/x.jpg') $$,
  '42501', null, 'not with a job that does not own the step');
select throws_ok($$ select tests.upload((select tenant_i from t_ctx) || '/not-a-uuid/' || (select d1 from t_s) || '/x.jpg') $$,
  '42501', null, 'not with a malformed job id');
select is((select count(*)::int from storage.objects where name like '%/s_.jpg'), 2, 'the uploader sees the own unsent files');
reset role;
select tests.login(tests.user('staff2@i.test'));
select is((select count(*)::int from storage.objects where name like '%/s_.jpg'), 0, 'others do not see unsent files');
reset role;
select tests.login(tests.user('staff@i.test'));
create temp table t_ms as select api.add_step_message((select d1 from t_s), 'มีไฟล์',
  jsonb_build_array(tests.chat_file(tests.chat_path((select d1 from t_s), 's1.jpg')))) as id;
grant select on t_ms to public;
delete from storage.objects where name = tests.chat_path((select d1 from t_s), 's1.jpg');
delete from storage.objects where name = tests.chat_path((select d1 from t_s), 's2.jpg');
reset role;
select is((select count(*)::int from storage.objects where name = tests.chat_path((select d1 from t_s), 's1.jpg')), 1, 'an attached file cannot be deleted, even by its uploader');
select is((select count(*)::int from storage.objects where name = tests.chat_path((select d1 from t_s), 's2.jpg')), 0, 'an unsent own file can be deleted');
select tests.login(tests.user('exec@i.test'));
select is((select count(*)::int from storage.objects where name = tests.chat_path((select d1 from t_s), 's1.jpg')), 1, 'once attached, every member of the shop can read it');
select lives_ok($$ insert into storage.objects (bucket_id, name, owner_id)
                   values ('step-chat-files', tests.chat_path((select d1 from t_s), 'e.jpg'), auth.uid()::text) $$, 'an executive uploads too');
reset role;
select tests.login(tests.user('staff2@i.test'));
select is((select count(*)::int from storage.objects where name = tests.chat_path((select d1 from t_s), 's1.jpg')), 1, 'another member sees the attached file');
select is((select count(*)::int from storage.objects where bucket_id = 'step-chat-files'
           and name = tests.chat_path((select d1 from t_s), 'e.jpg')), 0, 'not someone else''s unsent upload');
delete from storage.objects where name = tests.chat_path((select d1 from t_s), 'e.jpg');
reset role;
select is((select count(*)::int from storage.objects where name = tests.chat_path((select d1 from t_s), 'e.jpg')), 1, 'nor delete it');
select tests.login(tests.user('owner@j.test'));
select is((select count(*)::int from storage.objects where bucket_id = 'step-chat-files'), 0, 'another shop sees no files');
select is(app.step_chat_file_linked(tests.chat_path((select d1 from t_s), 's1.jpg')), false, 'and cannot probe whether another shop''s path is attached');
reset role;

-- 7. Delete ------------------------------------------------------------------------------
select tests.login(tests.user('staff2@i.test'));
select throws_ok($$ select api.delete_step_message((select id from t_m1)) $$, 'P0001', 'auth.forbidden', 'another staff cannot delete it');
reset role;
select tests.login(tests.user('sup@i.test'));
select throws_ok($$ select api.delete_step_message((select id from t_m1)) $$, 'P0001', 'auth.forbidden', 'a supervisor cannot delete another''s message');
reset role;
select tests.login(tests.user('staff@i.test'));
select lives_ok($$ select api.delete_step_message((select id from t_m1)) $$, 'the author deletes');
select lives_ok($$ select api.delete_step_message((select id from t_ms)) $$, 'the author deletes the message with the file');
select ok((select body is null and attachments is null and not can_delete and deleted_at is not null
           from api.list_step_messages((select d1 from t_s)) where id = (select id from t_m1)), 'deleted: no body, no files, no delete button');
select lives_ok($$ select api.delete_step_message((select id from t_m1)) $$, 'deleting again is a no-op');
reset role;
select ok((select body = 'ส่งแบบร่างแรก' and deleted_by = tests.user('staff@i.test') from app.job_step_messages where id = (select id from t_m1)),
          'the row and body stay for the record');
select tests.login(tests.user('staff2@i.test'));
select is((select count(*)::int from storage.objects where name = tests.chat_path((select d1 from t_s), 's1.jpg')), 0, 'files of a deleted message are no longer readable');
select is((select count(*)::int from storage.objects where name = tests.chat_path((select d1 from t_s), 'm1.jpg')), 1, 'files of live messages still are');
reset role;
select tests.login(tests.user('staff@i.test'));
select is((select count(*)::int from storage.objects where name = tests.chat_path((select d1 from t_s), 's1.jpg')), 0, 'not even by their uploader');
reset role;
select tests.login(tests.user('mgr@i.test'));
select is((select can_delete from api.list_step_messages((select d2 from t_s)) where id = (select id from t_mx)), true, 'a manager may delete anyone''s message');
select lives_ok($$ select api.delete_step_message((select id from t_mx)) $$, 'a manager deletes the executive''s message');
reset role;
select tests.login(tests.user('admin@i.test'));
select lives_ok($$ select api.delete_step_message((select id from api.list_step_messages((select d2 from t_s)) where author_name = 'mgr')) $$,
                'an admin deletes the manager''s message');
reset role;

-- 8. No direct table access --------------------------------------------------------------
select tests.login(tests.user('staff@i.test'));
select throws_ok($$ select count(*) from app.job_step_messages $$, '42501', null, 'no direct select on messages');
select throws_ok($$ select count(*) from app.job_step_message_files $$, '42501', null, 'no direct select on files');
select throws_ok($$ insert into app.job_step_messages (job_step_id, body) values ((select d1 from t_s), 'x') $$, '42501', null, 'no direct insert');
select throws_ok($$ update app.job_step_messages set deleted_at = null $$, '42501', null, 'no direct update');
select throws_ok($$ delete from app.job_step_messages $$, '42501', null, 'no direct delete');
reset role;

-- 9. Other shop --------------------------------------------------------------------------
select tests.login(tests.user('owner@j.test'));
select throws_ok($$ select * from api.list_step_messages((select d1 from t_s)) $$, 'P0001', 'step.not_found', 'another shop cannot read the thread');
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x') $$, 'P0001', 'step.not_found', 'nor post');
select throws_ok($$ select api.delete_step_message((select id from t_mf)) $$, 'P0001', 'chat.not_found', 'nor delete');
select throws_ok($$ select * from api.step_message_counts((select id from t_job)) $$, 'P0001', 'job.not_found', 'nor count');
reset role;

-- 12. Counts -----------------------------------------------------------------------------
select tests.login(tests.user('staff@i.test'));
select is((select message_count from api.step_message_counts((select id from t_job)) where job_step_id = (select d1 from t_s)),
          (select count(*)::int from api.list_step_messages((select d1 from t_s)) where deleted_at is null), 'counts leave out deleted messages');
select is((select message_count from api.step_message_counts((select id from t_job)) where job_step_id = (select d2 from t_s)), 2, 'd2: four posted, two deleted');
select is((select last_at from api.step_message_counts((select id from t_job)) where job_step_id = (select d1 from t_s)),
          (select created_at from api.list_step_messages((select d1 from t_s)) where id = (select id from t_mf)), 'last_at is the newest live message');
select is((select count(*)::int from api.step_message_counts((select id from t_job)) where job_step_id = (select p from t_s)), 0, 'steps without messages are not listed');
reset role;

-- Flood guard ----------------------------------------------------------------------------
insert into app.job_step_messages (tenant_id, job_step_id, body, author_id)
select (select tenant_i from t_ctx), (select d2 from t_s), 'รัว ' || i, tests.user('staff2@i.test') from generate_series(1, 30) i;
select tests.login(tests.user('staff2@i.test'));
select throws_ok($$ select api.add_step_message((select d2 from t_s), 'อีก') $$, 'P0001', 'chat.rate_limited', '30 messages in a minute on one step: the 31st is refused');
select lives_ok($$ select api.add_step_message((select d1 from t_s), 'อีก') $$, 'other steps are not affected');
reset role;
select tests.login(tests.user('staff@i.test'));
select lives_ok($$ select api.add_step_message((select d2 from t_s), 'อีก') $$, 'nor other people');
reset role;
update app.job_step_messages set created_at = created_at - interval '2 minutes' where author_id = tests.user('staff2@i.test') and job_step_id = (select d2 from t_s);
select tests.login(tests.user('staff2@i.test'));
select lives_ok($$ select api.add_step_message((select d2 from t_s), 'อีก') $$, 'a minute later it works again');
reset role;

-- 14. Quarantine after delete (security review M1) ---------------------------------------
-- The Edge Function moves files with the Storage API as the service role; here the move is
-- simulated by renaming the object row (shim only).
select tests.login(tests.user('staff@i.test'));
select throws_ok($$ select * from api.step_chat_files_to_quarantine() $$, '42501', null, 'members cannot list files to quarantine');
select throws_ok($$ select api.step_chat_mark_quarantined(gen_random_uuid(), 'quarantine/x') $$, '42501', null, 'nor record a move');
select throws_ok($$ select * from api.step_chat_orphans() $$, '42501', null, 'nor list orphans');
reset role;
select tests.login(tests.user('mgr@i.test'));
select throws_ok($$ select * from api.step_chat_files_to_quarantine() $$, '42501', null, 'not even a manager');
reset role;
create temp table t_q as
select f.id, f.file_path from app.job_step_message_files f where f.message_id = (select id from t_ms);
create temp table t_live as
select f.id, f.file_path from app.job_step_message_files f where f.message_id = (select id from t_mf) order by f.sort_order limit 1;
create temp table t_names as
select tests.chat_path((select d2 from t_s), 'fresh.jpg') as fresh,
       tests.chat_path((select d2 from t_s), 'stale.jpg') as stale,
       'quarantine/' || tests.chat_path((select d2 from t_s), 'ghost.jpg') as ghost;
grant select on t_q, t_live, t_names to public;

set local role service_role;
select is((select count(*)::int from api.step_chat_files_to_quarantine((select id from t_ms))), 1, 'the deleted message has one file to move');
select ok((select o_source and not o_target and target_path = 'quarantine/' || file_path
           from api.step_chat_files_to_quarantine((select id from t_ms))), 'source present, target free, target = quarantine/<path>');
select ok(exists (select 1 from api.step_chat_files_to_quarantine() where file_path = (select file_path from t_q)), 'listed without a message id too (sweep)');
select ok(not exists (select 1 from api.step_chat_files_to_quarantine() where file_path = (select file_path from t_live)), 'files of live messages are not listed');
select throws_ok($$ select api.step_chat_mark_quarantined((select id from t_q), 'quarantine/elsewhere.jpg') $$, 'P0001', 'chat.bad_file', 'only to quarantine/<same path>');
select throws_ok($$ select api.step_chat_mark_quarantined((select id from t_live), 'quarantine/' || (select file_path from t_live)) $$,
                 'P0001', 'chat.bad_file', 'never for a live message');
select throws_ok($$ select api.step_chat_mark_quarantined(gen_random_uuid(), 'quarantine/x') $$, 'P0001', 'chat.not_found', 'unknown file');
reset role;
update storage.objects set name = 'quarantine/' || name where bucket_id = 'step-chat-files' and name = (select file_path from t_q);
set local role service_role;
select ok((select not o_source and o_target from api.step_chat_files_to_quarantine((select id from t_ms))), 'after the move: target present, source gone');
select lives_ok($$ select api.step_chat_mark_quarantined((select id from t_q), 'quarantine/' || (select file_path from t_q)) $$, 'the move is recorded');
select lives_ok($$ select api.step_chat_mark_quarantined((select id from t_q), 'quarantine/' || (select file_path from t_q)) $$, 'recording again is a no-op');
select is((select count(*)::int from api.step_chat_files_to_quarantine((select id from t_ms))), 0, 'nothing left to move');
reset role;
select is((select file_path from app.job_step_message_files where id = (select id from t_q)), 'quarantine/' || (select file_path from t_q),
          'the row points at the quarantined object');

select tests.login(tests.user('staff@i.test'));
select is((select count(*)::int from storage.objects where name in ((select file_path from t_q), 'quarantine/' || (select file_path from t_q))), 0,
          'the uploader reads neither the old nor the quarantined path');
select throws_ok($$ select tests.upload((select file_path from t_q)) $$, '42501', null, 'the old path cannot be uploaded again (old URLs stay dead)');
select throws_ok($$ select tests.upload('quarantine/' || tests.chat_path((select d1 from t_s), 'q.jpg')) $$, '42501', null, 'nobody uploads into quarantine/');
delete from storage.objects where name = 'quarantine/' || (select file_path from t_q);
reset role;
select is((select count(*)::int from storage.objects where name = 'quarantine/' || (select file_path from t_q)), 1, 'nor deletes there');
select tests.login(tests.user('admin@i.test'));
select is((select count(*)::int from storage.objects where name like 'quarantine/%'), 0, 'an admin does not read quarantine/ either');
reset role;

-- Orphans: never-attached uploads after 24 h, quarantined objects no row points at.
select tests.login(tests.user('staff@i.test'));
select tests.upload((select fresh from t_names));
select tests.upload((select stale from t_names));
reset role;
update storage.objects set created_at = now() - interval '25 hours' where name = (select stale from t_names);
update storage.objects set created_at = now() - interval '2 hours' where name = (select fresh from t_names);
select tests.login(tests.user('staff@i.test'));
select throws_ok($$ select api.add_step_message((select d2 from t_s), null, jsonb_build_array(tests.chat_file((select stale from t_names)))) $$,
                 'P0001', 'chat.bad_file', 'an upload older than 23 h cannot be attached (the sweep may remove it)');
select is(app.step_chat_upload_ok((select file_path from t_live)), false, 'no upload to a path a file row points at (move not yet recorded)');
reset role;
insert into storage.objects (bucket_id, name) values ('step-chat-files', (select ghost from t_names)),
  ('step-chat-files', 'quarantine/' || (select file_path from t_live));
set local role service_role;
select ok(exists (select 1 from api.step_chat_orphans() where name = (select stale from t_names)), 'an upload never attached for over 24 h is an orphan');
select ok(not exists (select 1 from api.step_chat_orphans() where name = (select fresh from t_names)), 'an unattached upload under 24 h old is kept (composer preview)');
select ok(exists (select 1 from api.step_chat_orphans(p_grace => interval '1 hour') where name = (select fresh from t_names)), 'the grace is a parameter');
select ok(not exists (select 1 from api.step_chat_orphans() where name = (select ghost from t_names)), 'nothing under quarantine/ is ever an orphan (kept forever, D2)');
select ok(not exists (select 1 from api.step_chat_orphans() where name = 'quarantine/' || (select file_path from t_q)), 'a quarantined file of a deleted message is kept for the record');
select ok(not exists (select 1 from api.step_chat_orphans() where name = 'quarantine/' || (select file_path from t_live)), 'a move not yet recorded is not taken for an orphan');
select ok(not exists (select 1 from api.step_chat_orphans() where name = (select file_path from t_live)), 'attached files are kept');
reset role;
delete from storage.objects where name = 'quarantine/' || (select file_path from t_live);

-- 11. Closed job: read-only, delete still works --------------------------------------------
select tests.login(tests.user('owner@i.test'));
select api.cancel_job((select id from t_job), 'ลูกค้ายกเลิก');
reset role;
select tests.login(tests.user('staff@i.test'));
select throws_ok($$ select api.add_step_message((select d1 from t_s), 'x') $$, 'P0001', 'chat.job_closed', 'a cancelled job takes no messages');
select throws_ok($$ select tests.upload(tests.chat_path((select d1 from t_s), 'late.jpg')) $$, '42501', null, 'nor uploads');
select ok((select count(*) > 0 from api.list_step_messages((select d1 from t_s))), 'the thread is still readable');
select lives_ok($$ select api.delete_step_message((select id from t_mf)) $$, 'and the author may still delete');
reset role;

-- 13. Cascade ----------------------------------------------------------------------------
select set_config('app.in_command', 'on', true);
delete from app.job_steps where id = (select d1 from t_s);
select is((select count(*)::int from app.job_step_messages where job_step_id = (select d1 from t_s)), 0, 'removing the step removes its messages');
select is((select count(*)::int from app.job_step_message_files where file_path like '%/' || (select d1 from t_s) || '/%'), 0, 'and their file rows');
select ok((select count(*) > 0 from app.job_step_messages where job_step_id = (select d2 from t_s)), 'other threads stay');

set local role service_role;
select ok(exists (select 1 from api.step_chat_orphans() where name = (select file_path from t_live)), 'files of a removed step are orphans at once (no grace)');
select ok(not exists (select 1 from api.step_chat_orphans() where name = 'quarantine/' || (select file_path from t_q)), 'but its quarantined files are kept (D2)');
select ok(not exists (select 1 from api.step_chat_orphans() where name = (select fresh from t_names)), 'uploads for steps that still exist keep their grace');
reset role;

select * from finish();
rollback;
