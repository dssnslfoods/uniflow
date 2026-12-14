---
description: เริ่ม Sprint ถัดไป (หรือขอบเขตที่ระบุ) ตามขั้นตอนมาตรฐานของ Uniflow
argument-hint: [ขอบเขต เช่น "Phase 2: คลังวัตถุดิบ"]
---

เริ่ม Sprint ของ Uniflow ขอบเขต: $ARGUMENTS
ถ้าไม่ได้ระบุขอบเขต ให้เลือกงานถัดไปจาก Delivery Plan ใน `docs/02-system-design.md` §12 แล้วบอกก่อนเริ่มว่าจะทำอะไร

อ่าน `AGENTS.md` ก่อน แล้ว `git fetch --prune` และแตก branch จาก `origin/main`

ทำตามขั้นตอนที่ใช้มาทุก Sprint:
1. **Migration ใหม่** ใน `supabase/migrations/` ตามกติกาใน README (tenant_id + composite FK, `app.apply_tenant_policies`, เขียนผ่าน `api.*` เมื่อเปลี่ยนสถานะ, error ด้วย `app.fail('<i18n.key>')`)
2. **pgTAP test** ไฟล์ใหม่ใน `supabase/tests/database/` และเพิ่ม fixture ใน `002_tenant_isolation` ถ้ามีตารางใหม่
3. รัน `/db-test` จนผ่านทั้งหมด
4. **UI** ใน `apps/web/src/modules/` พร้อมคำแปลไทย/อังกฤษใน `shared/i18n.ts` และเพิ่ม route/เมนูถ้าจำเป็น
5. `pnpm typecheck` และ `pnpm build` ต้องผ่าน
6. Commit → push → เปิด PR → รอ CI (`web`, `db`) ผ่าน → merge เข้า `main`
7. ถ้ามี migration: จาก `main` ล่าสุดที่ไม่มีไฟล์แก้ค้าง รัน `supabase db push --dry-run` แสดงให้เจ้าของดูและขออนุมัติก่อน push ขึ้น project จริง
8. Deploy ด้วย `/deploy` (จาก `main` เท่านั้น) และตรวจว่าหน้าเว็บโหลดได้ไม่มี error
9. รายงานผลเป็นภาษาไทย
