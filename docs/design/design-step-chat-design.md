# Design note: แชทบนขั้นตอนออกแบบ (Design step chat)

สถานะ: ร่างโดย SA, 2026-12-10 · ขอบเขต: data / API / จุดวาง UI (layout ละเอียดเป็นงานของ frontend-dev ตาม pattern เดิม)

## 1. ขอบเขต

- Requirement เจ้าของโครงการ (2026-12-10): ขั้นตอนของ job ที่ `step_type = 'design'` มีกระทู้แชทให้คุยกันไปมาจนกว่า artwork จะสรุป
- การตัดสินใจที่ยืนยันแล้ว (ห้ามเปลี่ยน)
  1. อ่าน/โพสต์: ทุก role ภายในร้าน — admin, executive, manager, supervisor, staff
  2. แนบรูปภาพ / PDF ของ artwork ในข้อความได้
  3. **ไม่ใช่ gate** — แชทไม่บล็อกการเริ่ม/ปิด/เลื่อน step
  4. แจ้งเตือนเมื่อมีข้อความใหม่: คนที่เคยโพสต์ในกระทู้ + คนที่ถูก assign กับ step นั้น ยกเว้นผู้ส่ง ผ่าน `app.notify`
- อ้างอิง precedent: `20261120000001_order_comments.sql` + `docs/design/po-comments-design.md` (กระทู้, soft delete, ไม่มี edit), `20261111000001_step_notes.sql` (job ปิด → fail), `20261112000001_job_images.sql` (storage), `20261103000001_settings_notifications.sql` (`app.notify`), `20261104000001_reapproval_rework_realtime.sql` (§6.8 broadcast)
- Executive: ปกติ "อ่านอย่างเดียว" (G-23, Board §8.1) แต่เจ้าของยืนยันให้โพสต์ได้ในข้อ 1 — สอดคล้องกับการตัดสินใจ PO comments #1 (ข้อความไม่เปลี่ยนข้อมูลการผลิต) จึงไม่ถามซ้ำ
- Staff: เห็น job/step อยู่แล้ว (D-25 จำกัดแค่ PO/ราคา/dashboard) — แชทอยู่บน job ไม่แสดงราคาหรือ PO จึงไม่ขัด D-25
- ไม่อยู่ในขอบเขต v1: แก้ไขข้อความ, @mention, reaction, unread ต่อคน (v2 ดู §7.4), แชทบน step ประเภทอื่น

## 2. ข้อเท็จจริงจากโค้ดเดิมที่กำหนดแบบ

| ข้อเท็จจริง | ที่มา | ผลต่อแบบ |
|---|---|---|
| บันทึกแผนตอน `planning` **ลบ step ทั้งหมดแล้ว insert ใหม่** (id เปลี่ยน) | `apps/web/src/modules/production/api.ts` `useSaveJob` (`job_steps.delete().eq('job_id')`) | แชทเปิดได้เฉพาะ job ที่ผ่านการอนุมัติแล้ว ไม่งั้นกระทู้หายทุกครั้งที่กดบันทึกแผน |
| job ที่ release แล้วถูก reject → `on_hold` ไม่กลับ `planning` | `api.reject_jobs` (20261104) | step ของ job ที่ release แล้วอยู่ถาวร ยกเว้นข้อถัดไป |
| `api.edit_workflow` ลบ step ที่ยังไม่ lock (`pending`, `ready`) ที่ไม่อยู่ในรายการใหม่ และเปลี่ยน `process_id` ได้ | 20261113 `edit_workflow` | step ที่ถูกลบ → กระทู้ cascade หาย (Q3); step ที่เปลี่ยนเป็น process อื่น → กระทู้เดิมอ่านได้ แต่โพสต์ไม่ได้ |
| step ส่งจ้างนอกได้ `step_type = 'outsource'`; rework step สร้าง step ใหม่ (id ใหม่) | 20261113, `add_rework_step` | rework ของ design step ได้กระทู้ใหม่ว่าง ๆ (ของเดิมยังอยู่บน step เดิม) |
| "คนที่ assign กับ step": `job_steps.assignee_id` **มีคอลัมน์แต่ไม่มีโค้ดใดตั้งค่า**; การ assign จริงคือคน↔เครื่อง `app.machine_operators` | 20261029, 20261116/17 | นิยาม assignee = `assignee_id` ∪ operator ปัจจุบันของ `machine_id` ของ step (Q2) |
| bucket `job-images` จำกัดรูป ≤ 3 MB, ไม่รับ PDF, delete policy ผูก `app.job_images` | 20261112 | ใช้ bucket ใหม่ `step-chat-files` แต่ pattern เดียวกัน |
| `app.notify` ตัดผู้ส่ง (`auth.uid()`) และไม่ซ้ำ notification ที่ยังไม่อ่าน kind+link เดียวกันใน 10 นาที | 20261103 | ข้อความรัว ๆ → ผู้รับได้ 1 รายการต่อ 10 นาทีจนกว่าจะอ่าน (ต้องการแบบนี้) |

## 3. ข้อมูล (schema)

ไฟล์: `supabase/migrations/20261210000001_step_chat.sql` — ตารางใหม่ 2 ตาราง + bucket ใหม่ ไม่แก้ตาราง/ฟังก์ชันเดิม ไม่ต้อง backfill

```sql
create table app.job_step_messages (
  id           uuid primary key default gen_random_uuid(),
  tenant_id    uuid not null default app.tenant_id() references app.tenants on delete cascade,
  job_step_id  uuid not null,
  body         text check (body is null or length(btrim(body)) between 1 and 2000),  -- null = ไฟล์อย่างเดียว
  author_id    uuid default auth.uid() references auth.users on delete set null,     -- null = ผู้ใช้ถูกลบ
  created_at   timestamptz not null default now(),
  deleted_at   timestamptz,
  deleted_by   uuid,
  unique (tenant_id, id),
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
-- Defense in depth; ไม่มี grant ตรง อ่าน/เขียนผ่าน api.* เท่านั้น (body/ไฟล์ของข้อความที่ลบแล้วไม่รั่วทาง PostgREST)
create policy tenant_read on app.job_step_messages for select to authenticated using (tenant_id = app.tenant_id());
create policy tenant_read on app.job_step_message_files for select to authenticated using (tenant_id = app.tenant_id());
revoke all on app.job_step_messages, app.job_step_message_files from public, anon, authenticated;

select audit.enable('app.job_step_messages');
select audit.enable('app.job_step_message_files');
```

หมายเหตุ
- Composite FK `(tenant_id, …)` ตาม pattern เดิม → ข้าม tenant ไม่ได้ระดับ constraint
- ข้อความต้องมี body หรือไฟล์ ≥ 1 — ตรวจใน RPC (ข้ามตารางจึงทำเป็น check ไม่ได้)
- ไม่ใส่ `job_id` ซ้ำในตาราง (derive จาก `job_steps`) — ลดการเปลี่ยน
- Cascade: ลบ tenant / job / step → ข้อความและแถวไฟล์หาย; **ไฟล์ใน Storage ค้าง** (เหมือน `job_images` เมื่อ job ถูกลบ) ยอมรับใน v1
- Soft delete เก็บ body และไฟล์ไว้ (ตาม PO comments #4) แต่ API ไม่คืน body/ไฟล์ และ storage policy ไม่ให้อ่านไฟล์ของข้อความที่ลบแล้ว
- ไม่ใช้ `app.log_job` ต่อข้อความ (แชทถี่ จะท่วม timeline ของ job) — ใช้ `audit.enable` แทน

### 3.1 Storage

```sql
do $$
begin
  if to_regclass('storage.objects') is null then return; end if;   -- local tests ไม่มี storage

  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('step-chat-files', 'step-chat-files', false, 20971520,
          array['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
  on conflict (id) do nothing;

  -- อ่าน: ไฟล์ของ tenant ตัวเองที่ผูกกับข้อความที่ยังไม่ถูกลบ หรือไฟล์ที่ตัวเองเพิ่งอัปโหลด (ยังไม่ผูก)
  create policy step_chat_files_read on storage.objects for select to authenticated
    using (bucket_id = 'step-chat-files' and (storage.foldername(name))[1] = app.tenant_id()::text
           and app.step_chat_file_readable(name, owner_id));
  create policy step_chat_files_insert on storage.objects for insert to authenticated
    with check (bucket_id = 'step-chat-files' and (storage.foldername(name))[1] = app.tenant_id()::text
                and app.has_role('admin', 'executive', 'manager', 'supervisor', 'staff'));
  -- ลบ: เฉพาะไฟล์ของตัวเองที่ยังไม่ผูกกับข้อความ (ล้างไฟล์เมื่อ add_step_message ล้มเหลว)
  create policy step_chat_files_delete on storage.objects for delete to authenticated
    using (bucket_id = 'step-chat-files' and (storage.foldername(name))[1] = app.tenant_id()::text
           and owner_id = auth.uid()::text and not app.step_chat_file_linked(name));
end $$;
```

- helper `app.step_chat_file_readable(p_name text, p_owner text) returns boolean` และ `app.step_chat_file_linked(p_name text) returns boolean` — `language sql stable security definer set search_path = ''` (จำเป็นเพราะ `authenticated` ไม่มีสิทธิ์อ่านตารางแชทตรง) · readable = มีแถวไฟล์ที่ข้อความ `deleted_at is null` **หรือ** (`p_owner = auth.uid()::text` และยังไม่ linked)
- Path: `<tenant_id>/<job_id>/<step_id>/<uuid>.<ext>` — RPC ตรวจว่า path ขึ้นต้นด้วย tenant/job/step ของ step นั้น
- ขีดจำกัด: 20 MB/ไฟล์ (เท่า `po-files`), สูงสุด 5 ไฟล์/ข้อความ, ชนิด jpeg/png/webp/pdf (Q4)
- รูป: อัปโหลดไฟล์ต้นฉบับ **ไม่ย่อ** (ต่างจาก job-images) เพราะต้องดูรายละเอียด artwork — ถ้าเกิน 20 MB client ใช้ `shrinkImage` ก่อน
- Supabase Storage ใส่ `owner_id` = ผู้อัปโหลดอยู่แล้ว (มี precedent ใช้ใน `20261123000001_po_file_lock_trigger.sql`)

## 4. API (สัญญา DB ↔ frontend)

ทุกฟังก์ชัน: `security definer`, `set search_path = ''`, `revoke execute … from public, anon; grant execute … to authenticated`

ค่าคงที่ใน migration
- `ROLES_ALL = ('admin','executive','manager','supervisor','staff')`
- สถานะ job ที่โพสต์ได้ (open) = `approved, in_production, on_hold, ready_to_deliver, partially_delivered`

```sql
-- เก่า → ใหม่. body/attachments = null เมื่อถูกลบ
api.list_step_messages(p_step uuid)
returns table (
  id uuid, body text, author_id uuid, author_name text,
  created_at timestamptz, deleted_at timestamptz, can_delete boolean,
  attachments jsonb   -- [{id, file_path, file_name, mime_type, size_bytes, width, height}] เรียง sort_order; null ถ้าลบ
)
  -- stable; require_role(ROLES_ALL)
  -- step ไม่อยู่ใน tenant → 'step.not_found'
  -- อ่านได้ทุกสถานะ job และแม้ step ไม่ใช่ design แล้ว (ประวัติไม่หาย)
  -- author_name: สูตรเดียวกับ list_order_comments (profiles.full_name → ส่วนหน้า @ ของอีเมล)
  -- can_delete = deleted_at is null and (author_id = auth.uid() or has_role('admin','manager'))

api.add_step_message(p_step uuid, p_body text default null, p_files jsonb default '[]') returns uuid
  -- p_files: [{file_path, file_name, mime_type, size_bytes, width?, height?}]
  -- ลำดับการตรวจ:
  --   require_role(ROLES_ALL)
  --   select step ... for share; ไม่พบ → 'step.not_found'
  --   step_type <> 'design'                         → 'chat.not_design_step'
  --   job.status in (planning, pending_approval)    → 'chat.job_not_released'
  --   job.status in (completed, cancelled)          → 'chat.job_closed'        (Q1)
  --   v_body := nullif(btrim(p_body), ''); ไม่มี body และไม่มีไฟล์ → 'chat.empty'
  --   length(v_body) > 2000                         → 'chat.too_long'
  --   jsonb_array_length(p_files) > 5               → 'chat.too_many_files'
  --   ไฟล์ใดไม่ผ่าน (path ไม่ขึ้นต้น '<tenant>/<job>/<step>/', mime/size/name ผิด, path ซ้ำ) → 'chat.bad_file'
  -- insert message + files (sort_order = ลำดับใน array)
  -- notify (§5) แล้ว return id

api.delete_step_message(p_message uuid) returns void
  -- require_role(ROLES_ALL); ไม่พบใน tenant → 'chat.not_found'
  -- ไม่ใช่ผู้เขียน และไม่ใช่ admin/manager → 'auth.forbidden'
  -- ลบแล้ว → no-op; ลบได้ทุกสถานะ job (เป็นการ moderate)
  -- update deleted_at = now(), deleted_by = auth.uid()

-- จำนวนข้อความ (ไม่นับที่ลบ) ต่อ step ของ job — ใช้แสดง badge บนรายการ step
api.step_message_counts(p_job uuid)
returns table (job_step_id uuid, message_count int, last_at timestamptz)
  -- stable; require_role(ROLES_ALL); job ไม่อยู่ใน tenant → 'job.not_found'
```

i18n (th/en ใน `apps/web/src/shared/i18n.ts`)
- `errors.chat.{empty, too_long, too_many_files, bad_file, not_found, not_design_step, job_not_released, job_closed}` (`errors.step.not_found`, `errors.job.not_found`, `errors.auth.forbidden` มีแล้ว)
- `notifications.step_message`: th `'{{author}} ส่งข้อความในงานออกแบบ {{job_no}} {{title}}'` / en `'{{author}} posted in the design chat of {{job_no}} {{title}}'`
- `stepChat.*` (ข้อความ UI: title, placeholder, send, attach, deleted "ข้อความนี้ถูกลบแล้ว", notReleased "แชทเปิดเมื่อแผนได้รับอนุมัติ", closed "งานปิดแล้ว อ่านได้อย่างเดียว", empty)

### 4.1 TypeScript (`apps/web/src/modules/production/step-chat-api.ts` ใหม่)

```ts
export type StepChatFile = { id: string; file_path: string; file_name: string; mime_type: string; size_bytes: number; width: number | null; height: number | null; url?: string | null }
export type StepMessage = {
  id: string; body: string | null; author_id: string | null; author_name: string | null
  created_at: string; deleted_at: string | null; can_delete: boolean; attachments: StepChatFile[] | null
}
export const CHAT_BUCKET = 'step-chat-files'
export const CHAT_MAX_BODY = 2000, CHAT_MAX_FILES = 5, CHAT_MAX_BYTES = 20 * 1024 * 1024
export const CHAT_TYPES = ['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
export const CHAT_OPEN_JOB = ['approved', 'in_production', 'on_hold', 'ready_to_deliver', 'partially_delivered']

// key: useTenantKey('step-chat', stepId); refetchInterval 30_000 ขณะเปิด; signed URL 1 ชม. (pattern job-images)
export function useStepMessages(stepId: string | null): UseQueryResult<StepMessage[]>
// upload ทีละไฟล์ → rpc add_step_message; ล้มเหลว → storage.remove(paths ที่อัปแล้ว)
export function useAddStepMessage(stepId: string, jobId: string): UseMutationResult<string, PgError, { body: string; files: File[] }>
export function useDeleteStepMessage(stepId: string): UseMutationResult<void, PgError, string /* messageId */>
// key: useTenantKey('step-chat', 'counts', jobId)
export function useStepMessageCounts(jobId: string): UseQueryResult<Map<string, { count: number; lastAt: string }>>
```

## 5. Notification

ใน `api.add_step_message` หลัง insert:

```sql
perform app.notify(
  v_tenant,
  array(
    select distinct u from (
      select m.author_id as u from app.job_step_messages m where m.job_step_id = p_step     -- เคยโพสต์ (รวมที่ลบแล้ว)
      union select v_step.assignee_id                                                      -- assignee (ปัจจุบันยังไม่มีใครตั้ง)
      union select ms.user_id from app.machine_operators o
              join app.memberships ms on ms.id = o.membership_id
             where o.machine_id = v_step.machine_id                                       -- operator ของเครื่องของ step
    ) x
    join app.memberships mm on mm.user_id = x.u and mm.tenant_id = v_tenant
                           and mm.is_active and not mm.is_support                         -- เฉพาะสมาชิกที่ยัง active
  ),
  'step_message',
  jsonb_build_object('job_no', v_job.job_no, 'title', v_job.title, 'author', <author_name ของผู้ส่ง>),
  '/jobs/' || v_job.id || '/steps/' || p_step
);
```

- ผู้ส่งถูกตัดโดย `app.notify` (`u is distinct from auth.uid()`)
- **ไม่ใส่เนื้อความใน params** — notification ไม่ถูกลบตามเมื่อ soft delete ข้อความ
- Dedupe: ผู้รับที่ยังไม่อ่าน notification `step_message` ของ link เดียวกันภายใน 10 นาที จะไม่ได้รายการซ้ำ
- ข้อความแรกบน design step ที่ไม่มีเครื่อง/assignee จะไม่แจ้งใคร (มีแต่ผู้ส่ง) — Q2

## 6. Realtime

เลือก **broadcast ผ่าน topic เดิม + polling สำรอง** เพราะแชทต้องโต้ตอบต่อเนื่อง (ต่างจาก PO comments ที่เลือก polling)

- Migration: `create trigger broadcast after insert or update on app.job_step_messages for each statement execute function app.broadcast_board();` (ใน `do` block ที่ตรวจ `to_regproc('realtime.send')`) — payload คือ `{table:'job_step_messages'}` ไม่มีเนื้อความ; topic `tenant:<id>:board` ทุก member ฟังได้อยู่แล้ว และทุก role อ่านแชทได้ จึงไม่รั่ว
- Frontend `apps/web/src/app/realtime.ts`: ถ้า `payload.table === 'job_step_messages'` ให้ invalidate เฉพาะ `['step-chat', tenantId]` และ `['notifications', tenantId]` — **ไม่** refetch key ของ board ทั้งชุด
- Fallback: `refetchInterval: 30_000` ขณะเปิดกระทู้ + refetch on window focus

## 7. Frontend

### 7.1 ไฟล์

| ไฟล์ | การเปลี่ยน |
|---|---|
| `modules/production/step-chat-api.ts` (ใหม่) | types + hooks §4.1 |
| `modules/production/step-chat.tsx` (ใหม่) | `StepChat({ stepId, jobId, jobStatus, stepType, big?, className? })` — รายการข้อความ (ชื่อ + เวลา, ของตัวเองชิดขวา), thumbnail รูป/ไอคอน PDF เปิดด้วย signed URL, composer (textarea + แนบไฟล์ + ส่ง), ปุ่มลบเมื่อ `can_delete`; ซ่อน composer เมื่อ job ไม่ open หรือ `stepType !== 'design'` พร้อมข้อความ `stepChat.notReleased` / `stepChat.closed` · `StepChatButton({ stepId, count })` ปุ่มเปิดพร้อม badge |
| `modules/production/job-page.tsx` | แถว step ที่ `step_type === 'design'`: ปุ่ม `StepChatButton` (จำนวนจาก `useStepMessageCounts`) กดแล้วขยาย `StepChat` ใต้ step; รับ prop ใหม่ `openChatStepId?` เพื่อเปิดอัตโนมัติ |
| `modules/production/step-drawer.tsx` (Board) | section "แชทงานออกแบบ" เมื่อ `step.step_type === 'design'` |
| `modules/production/floor-page.tsx` (`SpecSheet`) | section เดียวกันแบบ `big` เมื่อเป็น design step |
| `app/router.tsx` | route ใหม่ `/jobs/$jobId/steps/$stepId` → `<JobPage jobId focusStepId={stepId} openChatStepId={stepId} />` (ปลายทางของ notification; ไม่อยู่ใน `isOfficeOnly` → Staff เปิดได้) |
| `app/realtime.ts` | แยก invalidate ตาม §6 |
| `shared/i18n.ts` | keys §4 (th/en) |

ไม่แตะ `plan-page.tsx` (job ใน planning ยังเปิดแชทไม่ได้) และไม่เพิ่มเมนูใหม่

### 7.2 พฤติกรรม UI
- Enter = ขึ้นบรรทัด, ปุ่มส่ง/⌘+Enter = ส่ง; ตัวนับ 2,000 ตัวอักษร; ตรวจชนิด/ขนาด/จำนวนไฟล์ฝั่ง client ก่อนอัปโหลด (DB ตรวจซ้ำ)
- error แสดงผ่าน `errorMessage(err)` เดิม
- เลื่อนลงข้อความล่าสุดเมื่อเปิดและเมื่อมีข้อความใหม่

### 7.3 Executive / staff ใน UI
- ทุก role เห็น composer (ตามข้อ 1); สิทธิ์ลบตาม `can_delete` จาก API เท่านั้น

### 7.4 Unread indicator — **v2**
ต้องมีตาราง `job_step_chat_reads (user_id, job_step_id, last_read_at)` + RPC mark-read — ไม่ทำใน v1; v1 ใช้ badge จำนวนข้อความ + notification แทน

## 8. Permission matrix

| การกระทำ | admin | executive | manager | supervisor | staff | หมายเหตุ |
|---|---|---|---|---|---|---|
| อ่านกระทู้ + ไฟล์ | ✓ | ✓ | ✓ | ✓ | ✓ | เฉพาะ tenant ตัวเอง |
| โพสต์ / แนบไฟล์ | ✓ | ✓ | ✓ | ✓ | ✓ | design step, job open เท่านั้น |
| ลบข้อความตัวเอง | ✓ | ✓ | ✓ | ✓ | ✓ | soft delete |
| ลบข้อความคนอื่น | ✓ | – | ✓ | – | – | ตาม PO comments |
| แก้ไขข้อความ | – | – | – | – | – | ไม่มีใน v1 |
| เข้าตารางตรง (PostgREST) | – | – | – | – | – | ไม่มี grant |

ผลต่อ security: ไม่ผ่อนสิทธิ์เดิมใด ๆ — เพิ่ม policy ใหม่เฉพาะ bucket ใหม่ และ policy อ่านของ topic realtime เดิมไม่เปลี่ยน

## 9. แผนทดสอบ

### 9.1 pgTAP — `supabase/tests/database/033_step_chat.test.sql`
setup แบบ `019_job_images` (tenant I: owner, supervisor, staff ×2, executive; tenant J; job ที่มี design step + internal step; อนุมัติแผนแล้ว)

1. job planning → `add_step_message` throws `chat.job_not_released`; หลังอนุมัติ → staff โพสต์ได้, body ถูก trim, `author_id` = ผู้โพสต์
2. executive, supervisor, manager, admin โพสต์ได้; ผู้ใช้ไม่มี role ใน tenant → `auth.forbidden`
3. internal step → `chat.not_design_step`
4. body ว่าง + ไม่มีไฟล์ → `chat.empty`; ไฟล์อย่างเดียวไม่มี body → ผ่าน; 2000 ตัวผ่าน / 2001 → `chat.too_long`
5. 6 ไฟล์ → `chat.too_many_files`; path ของ step/job/tenant อื่น, mime `text/plain`, size 0 หรือ > 20 MB, path ซ้ำ → `chat.bad_file`
6. list: เรียงเก่า→ใหม่, `author_name` ถูก, attachments เรียงตาม sort_order
7. ลบ: ผู้เขียนลบได้; staff คนอื่น/supervisor → `auth.forbidden`; manager ลบของคนอื่นได้; หลังลบ body/attachments = null, `can_delete` false, แถวยังอยู่; ลบซ้ำไม่ error
8. ตารางตรง: select/insert/update/delete โดย authenticated → 42501
9. tenant J: list/add บน step ของ I → `step.not_found`; delete → `chat.not_found`; counts บน job ของ I → `job.not_found`
10. notification: A โพสต์ → ไม่มีใครได้ (ไม่มีผู้เกี่ยวข้อง); ใส่ B เป็น operator ของเครื่องของ step → A โพสต์ → B ได้ 1 (kind `step_message`, link `/jobs/<job>/steps/<step>`); B ตอบ → A ได้ 1, B ไม่ได้ของตัวเอง; A โพสต์อีก 2 ครั้งใน 10 นาที → B ยังมี unread 1 รายการ; สมาชิก inactive ไม่ได้รับ
11. job cancelled → `chat.job_closed` (หรือผ่าน ตามคำตอบ Q1); list ยังอ่านได้; delete ยังทำได้
12. `step_message_counts` ไม่นับข้อความที่ลบ
13. ลบ job/step (cascade) → ข้อความ + แถวไฟล์หาย

รันทั้งชุด `supabase test db` (ยืนยัน 002_tenant_isolation, 010_settings_notifications, 019_job_images ไม่แดง) + `pnpm -r typecheck`, lint, test, build

### 9.2 UAT (Given / When / Then)
- **AC1** Given job ที่อนุมัติแล้วมี step ออกแบบ, When staff เปิดหน้า Job แล้วกดแชทของ step ออกแบบ พิมพ์และส่ง, Then ข้อความขึ้นท้ายกระทู้พร้อมชื่อและเวลา
- **AC2** Given ข้อความพร้อมรูป JPG และ PDF, When ส่ง, Then เห็น thumbnail รูป และ PDF เปิดดูได้ในแท็บใหม่
- **AC3** Given ผู้ใช้สองคนเปิดกระทู้เดียวกัน, When คนหนึ่งส่ง, Then อีกคนเห็นภายในไม่กี่วินาที (realtime) หรือไม่เกิน 30 วินาที
- **AC4** Given B เป็น operator ของเครื่องของ step และ C เคยโพสต์, When A ส่งข้อความ, Then B และ C ได้กระดิ่ง กดแล้วเปิดหน้า Job ที่ step นั้นพร้อมแชทเปิดอยู่; A ไม่ได้
- **AC5** Given กระทู้มีข้อความ, When กด เริ่ม/จบ step ออกแบบ, Then ทำได้ตามปกติ (แชทไม่ใช่ gate)
- **AC6** Given job ยังอยู่ขั้นวางแผน, Then ไม่มีช่องพิมพ์ และเห็นข้อความ "แชทเปิดเมื่อแผนได้รับอนุมัติ"
- **AC7** Given job เสร็จ/ยกเลิก, Then อ่านกระทู้ได้แต่ส่งไม่ได้ (ตาม Q1)
- **AC8** Given ข้อความของตัวเอง (หรือเป็น manager/admin), When ลบ, Then แสดง "ข้อความนี้ถูกลบแล้ว" และไฟล์แนบเปิดไม่ได้อีก; คนอื่นไม่เห็นปุ่มลบ
- **AC9** Given ไฟล์ .docx หรือไฟล์ > 20 MB หรือเกิน 5 ไฟล์, When แนบ, Then ถูกปฏิเสธพร้อมข้อความภาษาไทย
- **AC10** Given step งานพิมพ์ (ไม่ใช่ design), Then ไม่มีปุ่มแชท
- **AC11** Given Board และหน้า Shop floor, When เปิดการ์ด/สเปกของ step ออกแบบ, Then มี section แชทเดียวกัน

## 10. ลำดับงานและการแบ่ง dev

| ลำดับ | ผู้ทำ | ไฟล์ (ไม่ซ้อนกัน) |
|---|---|---|
| 1 (เริ่มได้ทันที) | backend-dev | `supabase/migrations/20261210000001_step_chat.sql`, `supabase/tests/database/033_step_chat.test.sql` |
| 1 (ขนาน ยึดสัญญา §4) | frontend-dev | `modules/production/step-chat-api.ts`, `modules/production/step-chat.tsx`, `shared/i18n.ts` |
| 2 (หลัง component พร้อม) | frontend-dev | `job-page.tsx`, `step-drawer.tsx`, `floor-page.tsx`, `app/router.tsx`, `app/realtime.ts` |
| 3 | backend-dev + frontend-dev | ทดสอบรวมบน local (`supabase start` ที่มี storage + realtime) ตาม AC |
| 4 | **เจ้าของโครงการ** | รัน migration บน hosted (schema ใหม่ + storage policy + trigger) — งานมือของเจ้าของเสมอ |

## 11. ความเสี่ยง

- Step ที่ยัง `pending`/`ready` ถูกลบใน `edit_workflow` → กระทู้หายแบบ cascade (Q3)
- Broadcast ใช้ guard "ครั้งเดียวต่อ transaction" ร่วมกับ board — ถ้า transaction เดียวแก้ทั้ง step และส่งข้อความ (ไม่มีใน v1) payload จะเป็นตารางแรกเท่านั้น; polling 30s ครอบไว้
- ไฟล์ใน Storage ไม่ถูกลบเมื่อ cascade/soft delete → พื้นที่โตตามเวลา (ทำ cleanup job ภายหลังได้)
- Signed URL ที่ออกไปก่อนลบข้อความยังใช้ได้ถึงหมดอายุ (≤ 1 ชม.)

## 12. คำถามค้างถึงเจ้าของโครงการ

| # | คำถาม | ค่าเริ่มต้นที่แนะนำ |
|---|---|---|
| Q1 | job ที่เสร็จ/ยกเลิกแล้ว ยังส่งข้อความได้ไหม | **อ่านอย่างเดียว** (ตาม step note / job images) |
| Q2 | "คนที่ assign กับ step" = operator ของเครื่องที่ step ใช้ (ระบบยังไม่มีการ assign คนรายขั้นตอน) ใช่ไหม และถ้า step ออกแบบไม่มีเครื่อง/ไม่มีใคร ข้อความแรกไม่แจ้งใครเลย — รับได้ไหม | ใช้ operator ของเครื่อง + `assignee_id`; **ไม่มี fallback** (ถ้าต้องการ ให้เพิ่ม supervisor ของร้านเป็นผู้รับสำรอง) |
| Q3 | แชทเปิดหลังแผนได้รับอนุมัติเท่านั้น และถ้าแก้ workflow จนลบ step ออกแบบที่ยังไม่เริ่ม กระทู้หายตาม — รับได้ไหม | **รับได้** (ทางเลือก: บล็อกการลบ step ที่มีข้อความ ซึ่งต้องแก้ `edit_workflow`) |
| Q4 | ขีดจำกัดไฟล์: jpg/png/webp/pdf, 20 MB/ไฟล์, 5 ไฟล์/ข้อความ พอไหม (ไฟล์ AI/PSD ไม่รองรับ) | ใช้ค่านี้ |

### 12.1 คำตอบเจ้าของโครงการ (2026-12-10) — ใช้เป็นข้อกำหนด
- **Q1:** อ่านอย่างเดียว เมื่อ job completed/cancelled → `chat.job_closed`
- **Q2:** ผู้รับ = ผู้เคยโพสต์ ∪ `assignee_id` ∪ operator ปัจจุบันของเครื่อง; **ถ้าเซตนี้ (หลังตัดผู้ส่ง) ว่าง → แจ้ง supervisor ที่ active ทุกคนของ tenant เป็นผู้รับสำรอง** (ไม่รวมผู้ส่ง)
- **Q3:** รับได้ — เปิดเฉพาะ job ที่ released, cascade ตาม step
- **Q4:** jpg/png/webp/pdf, 20 MB/ไฟล์, 5 ไฟล์/ข้อความ

## 13. แก้ security finding M1 — ไฟล์ของข้อความที่ถูกลบ (2026-12-10)

**ปัญหา:** signed URL ของ Storage คือ token ของ bucket + path และ Storage เสิร์ฟโดยไม่ผ่าน RLS เดิม `api.delete_step_message` แค่ตั้ง `deleted_at` ไฟล์ยังอยู่ path เดิม URL ที่ออกไว้ก่อนลบจึงยังเปิดได้จนหมดอายุ (ผู้ใช้สร้าง URL อายุยาวเองได้ตอนข้อความยังไม่ถูกลบ)

**คำตอบเจ้าของโครงการ (2026-12-10):** D1 ย้ายไป `quarantine/` (ไม่ลบทิ้ง) · D2 เก็บใน quarantine ถาวร ไม่ purge · D3 sweep อัตโนมัติทุกชั่วโมงด้วย pg_cron + pg_net · D4 ระยะผ่อนไฟล์ที่อัปโหลดแต่ไม่ได้แนบ = 24 ชม. (ค่าเริ่มต้นทางเทคนิค เปลี่ยนได้)

**แบบ:**
- ลบข้อความผ่าน Edge Function `delete-step-message` — ใช้ JWT ผู้เรียกรัน `api.delete_step_message` (สิทธิ์: ผู้เขียน หรือ admin/manager ร้านเดียวกัน, soft delete เหมือนเดิม) แล้วใช้ service role ย้าย object ไป `quarantine/<path เดิม>` ด้วย Storage API และบันทึก `file_path` ใหม่ → path เดิมตอบ 404 ทันที
- `quarantine/` อยู่นอกโฟลเดอร์ tenant ทุก policy ของ `step-chat-files` (อ่าน/อัปโหลด/ลบ) จึงไม่ให้ผู้ใช้แตะ; `app.step_chat_upload_ok` ไม่รับ path เดิมของไฟล์ที่ถูก quarantine แล้ว
- migration `20261210000002_step_chat_quarantine.sql` (service_role เท่านั้น): `api.step_chat_files_to_quarantine`, `api.step_chat_mark_quarantined`, `api.step_chat_orphans`; `app.step_chat_sweep_kick` + cron `uniflow-step-chat-sweep` (นาทีที่ 7 ทุกชั่วโมง)
- Edge Function `step-chat-sweep` (ไม่ตรวจ JWT, ต้องมี header `x-sweep-secret` = `STEP_CHAT_SWEEP_SECRET`): ย้ายไฟล์ที่ค้าง (ย้ายไม่สำเร็จ, ข้อความที่ลบก่อนแก้ M1) และลบ object กำพร้าผ่าน Storage API:
  - อัปโหลดแล้วไม่ได้แนบ เกิน 24 ชม.
  - ไฟล์ของ step/job/ร้านที่ถูกลบ (แถวหายไปตาม cascade) — ลบทันทีไม่มีระยะผ่อน
  - **ไม่ลบอะไรใน `quarantine/` เลย** (D2 เก็บถาวร แม้แถวจะหายไปตาม cascade ของ step)
- `api.add_step_message` ไม่รับไฟล์ที่อัปโหลดเกิน 23 ชม. (`chat.bad_file`) กันไม่ให้ sweep ลบไฟล์ที่เพิ่งแนบ — client อัปโหลดตอนกดส่งจึงไม่กระทบผู้ใช้
- อัปโหลดไม่ได้ที่ path ที่มีแถวไฟล์อ้างถึงอยู่ หรือ path เดิมของไฟล์ที่ quarantine แล้ว
- ไม่แก้ `storage.objects` ด้วย SQL ตรง — Storage API เป็นเจ้าของ object
- ตั้งค่าครั้งเดียวบน hosted (เจ้าของทำ): เปิด pg_net, Vault secrets `project_url` และ `step_chat_sweep_secret`, function secret `STEP_CHAT_SWEEP_SECRET` — ก่อนตั้งค่า cron ทำงานแต่ไม่ทำอะไร
