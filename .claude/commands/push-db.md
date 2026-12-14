---
description: ดู migration บน main ที่ยังไม่ขึ้น แล้ว push ขึ้น Supabase project จริง
---

Push migration ของ Uniflow ขึ้น project จริง (ref `jsixbvqqkxgbcjpefybk`):

1. `pnpm db:push` (dry run จาก `origin/main`) แสดงรายการ migration ที่จะขึ้น ถ้าไม่มี ให้บอกว่าเป็นปัจจุบันแล้วและจบ
2. ถ้า migration ที่ต้องการยังไม่เข้า `main` ให้เปิด PR และ merge ก่อน
3. แสดงรายการให้เจ้าของดูและรออนุมัติ
4. `pnpm db:push --apply` แล้วยืนยันว่าคอลัมน์ Local และ Remote ตรงกัน
5. รายงานผลเป็นภาษาไทย

ห้ามรัน `supabase db push` จาก working tree และห้ามใช้ `supabase config push` ในคำสั่งนี้
