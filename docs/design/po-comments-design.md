# Design note: กระทู้ความเห็นบน PO (Sales Order comments)

สถานะ: ร่างโดย SA, 2026-11-29 · ขอบเขต: data/API เท่านั้น (layout หน้าจอเป็นงานของ ux-designer)

## 1. ขอบเขต

- Requirement จากเจ้าของโครงการ: "กระทู้ความเห็น" บน PO ให้หลายคนโพสต์ได้ แต่ละความเห็นแสดง **ชื่อผู้เขียน + เวลา**
- อ้างอิง: `docs/02-system-design.md` โมดูล **orders** (§ตารางโมดูล, `sales_orders`), RBAC D-17 (Supervisor/Manager นำ PO เข้าระบบ), D-25 (Staff ไม่เห็น PO), G-23 (Executive อ่านอย่างเดียว), §6.8 Realtime
- ไม่อยู่ในขอบเขต: แนบไฟล์/รูปในความเห็น, @mention, reaction, แก้ไขความเห็น (ดูคำถาม Q3), notification (ดู Q5)
- ไม่ใช้ช่อง `sales_orders.note` เดิม (note คือหมายเหตุของเอกสาร แก้ได้เฉพาะ draft และ `cancel_sales_order` ต่อท้ายเหตุผลยกเลิกไว้ที่นั่น) — กระทู้เป็นข้อมูลแยก

## 2. การเปลี่ยนแปลงต่อชั้น

| ชั้น | ไฟล์ | สิ่งที่เพิ่ม |
|---|---|---|
| DB | `supabase/migrations/20261120000001_order_comments.sql` (ใหม่) | table `app.sales_order_comments`, RLS, `api.list_order_comments`, `api.add_order_comment`, `api.delete_order_comment`, `audit.enable` |
| Test | `supabase/tests/database/026_order_comments.test.sql` (ใหม่) | pgTAP ตาม §7 |
| Frontend data | `apps/web/src/modules/orders/api.ts` | types + hooks `useOrderComments`, `useAddOrderComment`, `useDeleteOrderComment` |
| Frontend i18n | `apps/web/src/shared/i18n.ts` | `errors.comment.*` (th/en) + ข้อความของ thread |
| Frontend UI | component ใหม่ `apps/web/src/modules/orders/order-comments.tsx` | วางในหน้า editor ตาม layout ของ ux-designer (`order-editor-page.tsx` แตะแค่จุด mount) |

## 3. ข้อมูล (schema)

ตารางใหม่ ไม่แก้ตารางเดิม → ไม่กระทบข้อมูลเดิม ไม่ต้อง backfill

```sql
create table app.sales_order_comments (
  id              uuid primary key default gen_random_uuid(),
  tenant_id       uuid not null default app.tenant_id() references app.tenants on delete cascade,
  sales_order_id  uuid not null,
  body            text not null check (length(btrim(body)) between 1 and 2000),
  author_id       uuid default auth.uid() references auth.users on delete set null, -- RPC ใส่ค่าเสมอ; null = ผู้ใช้ถูกลบ
  created_at      timestamptz not null default now(),
  deleted_at      timestamptz,
  deleted_by      uuid,
  unique (tenant_id, id),
  foreign key (tenant_id, sales_order_id) references app.sales_orders (tenant_id, id) on delete cascade
);
create index on app.sales_order_comments (tenant_id, sales_order_id, created_at);
```

หมายเหตุการออกแบบ
- **FK แบบ composite `(tenant_id, sales_order_id)`** ตาม pattern `sales_order_items` / `job_images` → comment ข้าม tenant ไม่ได้ในระดับ constraint
- **body 1–2000 ตัวอักษร** (หลัง trim) ให้เท่ากับ step note (`step.note_too_long`) ตรวจทั้ง check constraint และใน RPC (เพื่อได้ error key ที่แปลได้)
- **author_id** nullable เพื่อรองรับ `on delete set null`: RPC ใส่ `auth.uid()` เสมอ; ถ้า user ถูกลบจาก auth ความเห็นยังอยู่ แสดงเป็น "ผู้ใช้ที่ถูกลบ"
- **Soft delete** (`deleted_at`, `deleted_by`) ไม่ลบแถวจริง เพื่อให้ลำดับกระทู้ไม่ขาดและตรวจย้อนได้; RPC อ่านจะ **ไม่คืน body** ของความเห็นที่ถูกลบ (แสดง "ความเห็นนี้ถูกลบแล้ว")
- **ไม่มีการแก้ไข** ใน v1 (ไม่มี `updated_at`) — รอ Q3
- ลบ PO ฉบับร่าง (`tenant_delete_draft`) → ความเห็น cascade หายไปด้วย (ยอมรับได้ เพราะ draft ที่ถูกลบคือเอกสารที่ไม่ใช้แล้ว) — ถ้าไม่ต้องการ ดู Q6
- `select audit.enable('app.sales_order_comments')` เพื่อให้มีประวัติการ insert/soft delete ตามมาตรฐานโปรเจกต์ (ไม่ใช้ `app.log_job` เพราะเป็น log ของ job ไม่ใช่ของ PO)

## 4. สิทธิ์ (RLS / roles)

สิทธิ์ปัจจุบันของ PO: อ่าน = ทุก member ในระดับ RLS แต่ UI ซ่อนจาก Staff (D-25, `isFloorOnly` redirect `/orders` → `/floor`); แก้/ยืนยัน = admin, manager, supervisor; reopen/cancel = admin, manager

ข้อเสนอสำหรับความเห็น (ทุกอย่างผูก `tenant_id = app.tenant_id()`)

| การกระทำ | Role (ค่าเริ่มต้นที่เสนอ) | หมายเหตุ |
|---|---|---|
| อ่าน | admin, executive, manager, supervisor | **ไม่รวม staff** ตาม D-25 (เข้มกว่า RLS ของ `sales_orders` ที่มีอยู่ ไม่ผ่อนลง) |
| โพสต์ | admin, manager, supervisor (+ executive ถ้า Q1 = ใช่) | |
| ลบ (soft) | ผู้เขียนเอง หรือ admin, manager | ตาม pattern `remove_job_image` (เจ้าของ หรือ role สูงกว่า) |
| แก้ไข | ไม่มีใน v1 | Q3 |

RLS / grants
- `alter table ... enable row level security`
- policy `tenant_read` for select using `tenant_id = app.tenant_id() and app.has_role('admin','executive','manager','supervisor')` (defense-in-depth)
- **ไม่ grant insert/update/delete** ให้ `authenticated` — เขียนผ่าน `api.*` (security definer) เท่านั้น เหมือน `job_images`
- **ไม่ grant select ตรง** ด้วย (อ่านผ่าน `api.list_order_comments`) เพื่อไม่ให้ body ของความเห็นที่ลบแล้วรั่วทาง PostgREST — ถ้าภายหลังอยากอ่านตรง ให้เพิ่ม view ที่ mask body
- ไม่มีเมนู/route ใหม่; ไม่แตะ storage, auth hook หรือ policy ของตารางเดิม

สถานะ PO และ PO ใหม่
- PO ใหม่ที่ยังไม่บันทึกไม่มี `id` → **คอมเมนต์ได้หลังบันทึกร่างครั้งแรกเท่านั้น**; UI แสดงช่องกระทู้แบบ disabled พร้อมข้อความ "บันทึกร่างก่อนจึงจะแสดงความเห็นได้" (`NewOrderPage` ไม่ mount query)
- ค่าเริ่มต้นที่เสนอ: **โพสต์ได้ทุกสถานะ** (draft, confirmed, in_progress, delivered, closed, cancelled) เพราะความเห็นไม่เปลี่ยนข้อมูลเอกสารและใช้อธิบายเหตุการณ์หลังยืนยัน/ยกเลิกได้ — รอยืนยัน Q2; ออกแบบให้เพิ่มเงื่อนไขใน RPC ได้บรรทัดเดียว (`order.closed_for_comments`)

## 5. API (สัญญาระหว่างชั้น)

Convention ที่ใช้: เขียนผ่าน `api.*` RPC (`security definer`, `set search_path = ''`, `app.require_role(...)`, error ผ่าน `app.fail('<i18n key>')`, `revoke ... from public, anon; grant ... to authenticated`) — เหมือน `set_step_note`, `add_job_image`

### 5.1 RPC

```sql
-- อ่าน: เก่า → ใหม่, รวมชื่อผู้เขียน (อ่านชื่อได้แม้ผู้เขียนออกจากร้านแล้ว)
api.list_order_comments(p_order uuid)
  returns table (id uuid, body text, author_id uuid, author_name text,
                 created_at timestamptz, deleted_at timestamptz, can_delete boolean)
  -- language sql/plpgsql stable security definer
  -- require_role('admin','executive','manager','supervisor')
  -- PO ไม่อยู่ใน tenant → fail 'order.not_found'
  -- author_name = coalesce(nullif(btrim(profiles.full_name),''), split_part(auth.users.email,'@',1))
  -- body = null เมื่อ deleted_at is not null
  -- can_delete = deleted_at is null and (author_id = auth.uid() or has_role('admin','manager'))

api.add_order_comment(p_order uuid, p_body text) returns uuid
  -- require_role('admin','manager','supervisor'[, 'executive' ตาม Q1])
  -- PO ไม่พบใน tenant → 'order.not_found'
  -- v_body := btrim(p_body); ว่าง → 'comment.empty'; > 2000 → 'comment.too_long'
  -- (ถ้า Q2 จำกัดสถานะ → 'order.closed_for_comments')
  -- insert (tenant_id, sales_order_id, body, author_id = auth.uid())

api.delete_order_comment(p_comment uuid) returns void
  -- require_role อ่านได้ทั้งหมด แล้วตรวจ: author_id = auth.uid() หรือ has_role('admin','manager') ไม่งั้น 'auth.forbidden'
  -- ไม่พบใน tenant → 'comment.not_found'; ลบแล้ว → no-op (idempotent)
  -- update set deleted_at = now(), deleted_by = auth.uid()
```

เหตุผลที่อ่านผ่าน RPC แทน select ตรง: (1) ชื่อผู้เขียนต้อง join `profiles` + `auth.users` — `profiles_read` จะซ่อนชื่อของคนที่ออกจากร้านแล้ว; (2) ซ่อน body ที่ลบแล้ว; (3) คืน `can_delete` ให้ UI ไม่ต้องคำนวณสิทธิ์เอง

### 5.2 TypeScript (`apps/web/src/modules/orders/api.ts`)

```ts
export type OrderComment = {
  id: string
  body: string | null          // null = ถูกลบ
  author_id: string | null
  author_name: string | null   // null = ผู้ใช้ถูกลบ
  created_at: string           // ISO
  deleted_at: string | null
  can_delete: boolean
}

// queryKey: useTenantKey('order-comments', orderId); enabled: !!orderId
export function useOrderComments(orderId: string | null): UseQueryResult<OrderComment[]>
// rpc().rpc('add_order_comment', { p_order, p_body }) → id; onSettled invalidate key ของ order นั้น
export function useAddOrderComment(): UseMutationResult<string, PgError, { orderId: string; body: string }>
// rpc().rpc('delete_order_comment', { p_comment }); onSettled invalidate
export function useDeleteOrderComment(): UseMutationResult<void, PgError, { orderId: string; commentId: string }>
export const COMMENT_MAX = 2000
```

- error แสดงด้วย `errorMessage(err)` เดิม; เพิ่ม key `errors.comment.empty`, `errors.comment.too_long`, `errors.comment.not_found` (th/en) ใน `shared/i18n.ts`
- เวลาแสดงตาม locale ด้วย formatter ที่มีใน `modules/orders/format.ts` (ถ้ายังไม่มี date-time ให้เพิ่มฟังก์ชันที่นั่น)
- UI ซ่อนช่องโพสต์ถ้า `!hasRole(<roles โพสต์>)`; ซ่อนปุ่มลบถ้า `!can_delete`

## 6. Notification / Realtime

ค่าเริ่มต้นที่เสนอ (v1, เล็กที่สุด)
- **ไม่ส่ง notification** และ **ไม่ใช้ Realtime broadcast**
- Thread refetch เมื่อ: โพสต์/ลบเอง (invalidate), window focus (default ของ react-query), และ `refetchInterval: 30_000` ขณะหน้า PO เปิดอยู่
- เหตุผล: topic `tenant:<id>:board` เดิมอ่านได้ทุก member (รวม staff) และทุก event จะ invalidate key ของ board ทั้งชุด — ผูกความเห็นเข้าไปจะเพิ่มโหลดโดยไม่จำเป็น

ทางเลือกถ้าเจ้าของต้องการ (Q5)
- Notification: trigger หลัง insert เรียก `app.notify(tenant, users, 'order_comment', {doc_no}, '/orders/<id>')` — ผู้รับที่เป็นไปได้: ผู้ที่เคยคอมเมนต์ใน PO นั้น + `sales_orders.created_by` (ไม่รวมผู้โพสต์; `app.notify` กันซ้ำ 10 นาทีอยู่แล้ว)
- Live: broadcast payload `{table:'sales_order_comments', order_id}` บน topic ใหม่ `tenant:<id>:orders` + policy ใน `realtime.messages` จำกัด role อ่าน — ไม่ส่ง body ใน payload

## 7. Migration, ทดสอบ, rollback

- ไฟล์: `supabase/migrations/20261120000001_order_comments.sql`
- Test: `supabase/tests/database/026_order_comments.test.sql` (ใช้ `\ir ../helpers/auth.sql`, `tests.tenant/member/login` เหมือน 018)

กรณีทดสอบ pgTAP (ขั้นต่ำ)
1. supervisor โพสต์บน PO draft ได้; `author_id` = ผู้โพสต์, body ถูก trim
2. โพสต์บน PO confirmed และ cancelled ได้ (หรือ throws `order.closed_for_comments` ตามคำตอบ Q2)
3. body ว่าง/ช่องว่างล้วน → `comment.empty`; 2001 ตัว → `comment.too_long`; 2000 ตัวผ่าน
4. staff: `add_order_comment` และ `list_order_comments` → throws (forbidden)
5. executive: `list_order_comments` ได้; `add_order_comment` ตาม Q1
6. tenant อื่น: list/add บน PO ของ tenant N → `order.not_found`; delete comment ของ tenant อื่น → `comment.not_found`
7. list คืนเรียง `created_at` จากเก่าไปใหม่, `author_name` = `full_name` (fallback อีเมลก่อน @)
8. ผู้เขียนลบของตัวเองได้; supervisor คนอื่นลบไม่ได้ (`auth.forbidden`); manager ลบของคนอื่นได้
9. หลังลบ: แถวยังอยู่, `deleted_at` ไม่ null, list คืน `body` null และ `can_delete` false; ลบซ้ำไม่ error
10. authenticated insert/update/delete ตรงที่ตาราง → permission denied (42501); select ตรง → permission denied
11. ลบ PO draft → ความเห็น cascade หาย
12. ชื่อผู้เขียนยังแสดงหลังลบ membership ของผู้เขียน

รันชุดเดิมทั้งหมด (`supabase test db`) เพื่อยืนยันว่าไม่กระทบ 004_orders, 002_tenant_isolation; frontend `pnpm -r typecheck` / lint / test ตามที่ repo ใช้

Rollback (ไม่มี down-migration ใน convention ของโปรเจกต์ — เขียน migration ใหม่ถ้าต้องถอย)
```sql
drop function if exists api.delete_order_comment(uuid), api.add_order_comment(uuid, text), api.list_order_comments(uuid);
drop table if exists app.sales_order_comments;  -- ข้อมูลความเห็นหายถาวร: export ก่อนถ้ามีข้อมูลจริง
```
ตารางเป็นอิสระ ไม่มีตารางอื่นอ้าง → rollback ไม่กระทบ PO/job

## 8. ลำดับงานและการแบ่ง dev

1. **backend-dev**: migration + pgTAP 026 (ทำได้ทันที; ใช้คำตอบ Q1–Q2 ถ้าได้ ไม่งั้นใช้ค่าเริ่มต้นแล้วแก้ role array/เงื่อนไขทีหลัง)
2. **frontend-dev** (ขนานกับข้อ 1 โดยยึดสัญญา §5): `orders/api.ts` hooks/types, `orders/order-comments.tsx`, i18n keys — mock ด้วย type จนกว่า migration ขึ้น local
3. **frontend-dev** (รอ layout จาก ux-designer): mount `OrderComments` ใน `order-editor-page.tsx` — เป็นไฟล์เดียวที่อาจชนกับงาน redesign ให้คนเดียวกันถือไฟล์นี้
4. Deploy migration ขึ้น hosted: **ต้องขออนุญาตเจ้าของโครงการก่อน** (schema ใหม่ + RLS)

## 9. Acceptance criteria

- **AC1** Given PO ที่บันทึกแล้ว และผู้ใช้ role supervisor/manager/admin, When พิมพ์ข้อความแล้วกดส่ง, Then ความเห็นแสดงท้ายกระทู้พร้อมชื่อผู้เขียนและวันเวลา และช่องพิมพ์ว่าง
- **AC2** Given มีหลายคนโพสต์ใน PO เดียวกัน, When เปิดหน้า PO, Then เห็นทุกความเห็นเรียงจากเก่าไปใหม่ แต่ละอันมีชื่อ + เวลา
- **AC3** Given PO ใหม่ที่ยังไม่บันทึก, When เปิดหน้าสร้าง PO, Then ช่องกระทู้ปิดอยู่พร้อมข้อความให้บันทึกร่างก่อน; When บันทึกร่างแล้ว, Then โพสต์ได้
- **AC4** Given ข้อความว่างหรือเกิน 2000 ตัวอักษร, When กดส่ง, Then ไม่บันทึกและแสดงข้อความ error ภาษาไทย
- **AC5** Given ผู้ใช้เป็นผู้เขียน (หรือ manager/admin), When กดลบความเห็น, Then ความเห็นแสดงเป็น "ความเห็นนี้ถูกลบแล้ว" ทั้งของตนและของคนอื่นหลัง refetch; ผู้อื่นไม่เห็นปุ่มลบ
- **AC6** Given ผู้ใช้ role staff อย่างเดียว, Then เปิดกระทู้ไม่ได้ทั้งทาง UI และเรียก RPC ตรง
- **AC7** Given ผู้ใช้ร้าน A, When เรียก RPC ด้วย id PO/ความเห็นของร้าน B, Then ได้ not_found ไม่เห็นข้อมูล
- **AC8** Given คนอื่นโพสต์ขณะเราเปิดหน้า PO อยู่, Then เห็นความเห็นใหม่ภายใน ~30 วินาทีหรือเมื่อกลับมาที่หน้าต่าง (ตามค่าเริ่มต้น §6)
- **AC9** Given PO สถานะ confirmed/cancelled, When โพสต์, Then ทำได้ (หรือถูกปฏิเสธ ตามคำตอบ Q2)

## 10. ความเสี่ยง

- `order-editor-page.tsx` กำลังถูก redesign — จำกัดการแตะให้เป็นจุด mount เดียว
- ความเห็นที่ "ลบ" ยังเก็บ body ใน DB และ audit log (เจ้าของร้าน/ผู้ดูแลระบบเข้าถึงได้ทาง SQL เท่านั้น) — ประเด็นความเป็นส่วนตัว ดู Q4
- Polling 30s ต่อแท็บที่เปิด PO — โหลดต่ำ (query เล็ก มี index) แต่ถ้าต้องการ live จริงต้องทำ Q5

## 11. คำถามที่ต้องให้เจ้าของโครงการตอบ

| # | คำถาม | ค่าเริ่มต้นที่แนะนำ |
|---|---|---|
| Q1 | Executive (ปัจจุบัน "อ่านอย่างเดียว" ตาม G-23) โพสต์ความเห็นได้ไหม | **ได้** — ความเห็นไม่เปลี่ยนข้อมูล PO และผู้บริหารมักเป็นคนถาม/สั่งการ |
| Q2 | โพสต์ได้ในสถานะใดบ้าง (draft / confirmed / in_progress / delivered / closed / cancelled) | **ทุกสถานะ** |
| Q3 | แก้ไขความเห็นที่โพสต์แล้วได้ไหม | **ไม่ได้ใน v1** (ลบแล้วโพสต์ใหม่) |
| Q4 | ใครลบได้ และลบแล้วเก็บข้อความไว้หรือไม่ | ผู้เขียน + admin/manager; **soft delete เก็บข้อความไว้** แต่ไม่แสดงในแอป |
| Q5 | ต้องการแจ้งเตือน (กระดิ่ง) และ/หรือ แสดงความเห็นใหม่แบบ live ไหม | **ไม่ใน v1** — refetch ทุก 30 วินาที + เมื่อกลับมาที่หน้าต่าง; ถ้าต้องการ แนะนำแจ้งผู้ที่เคยคอมเมนต์ใน PO + ผู้สร้าง PO |
| Q6 | ลบ PO ฉบับร่างแล้ว ให้ความเห็นหายตามไปด้วยหรือไม่ | **หายตามไป** (cascade) |
| Q7 | Staff (หน้างาน) ควรเห็น/โพสต์ความเห็นบน PO ไหม (ขัดกับ D-25 ถ้าใช่) | **ไม่** — ใช้ step note บน job สำหรับหน้างานแทน |

---

## การตัดสินใจของเจ้าของโครงการ (2026-11-29) — ใช้ค่าที่แนะนำทุกข้อ

| # | เรื่อง | ตัดสิน |
|---|---|---|
| 1 | Executive เขียนความเห็นได้ไหม | ได้ (อ่าน/เขียน: admin, executive, manager, supervisor) |
| 2 | สถานะที่เขียนความเห็นได้ | ทุกสถานะ รวม confirmed/closed/cancelled |
| 3 | แก้ความเห็น | ไม่ได้ใน v1 — ลบแล้วเขียนใหม่ |
| 4 | ใครลบได้ | คนเขียนเอง + admin/manager · soft delete เก็บข้อความ แอปแสดง "ความเห็นนี้ถูกลบแล้ว" |
| 5 | แจ้งเตือน/realtime | ไม่ทำใน v1 · refetch หลังส่ง/ลบ, เมื่อกลับมาที่หน้าต่าง, ทุก 30 วินาที |
| 6 | ลบใบร่าง | ความเห็นถูกลบตาม (cascade) |
| 7 | Staff | ไม่เห็น/ไม่เขียน (ตาม D-25) |
| 8 | เอาไฟล์ PO ที่บันทึกแล้วออก | ได้ เฉพาะใบ draft (ตั้ง po_file_path = null) |
| 9 | ชื่อไฟล์ต้นฉบับ | เก็บ — เพิ่มคอลัมน์ `sales_orders.po_file_name text` (null สำหรับใบเก่า → UI แสดงชื่อจาก path) |
| 10 | ข้อความอ่านอย่างเดียวของใบ cancelled | แยกข้อความ "ยกเลิกแล้ว" ไม่ใช้ "ยืนยันแล้ว" |
| UX-Q5 | หัวคอลัมน์ "กำหนดส่ง*" + หมายเหตุใต้ตาราง | ใช้ได้ |
