---
description: Deploy หน้าเว็บจาก main ล่าสุดบน GitHub ขึ้น Firebase Hosting (uniflow-mrp.web.app)
---

Deploy หน้าเว็บ Uniflow (อ่าน `AGENTS.md` ก่อน):

1. `git fetch --prune` แล้วบอกว่าจะ deploy commit ไหนของ `origin/main`
2. ถ้ามีงานที่ยังไม่เข้า `main` ให้แจ้งว่างานนั้นจะไม่ขึ้นเว็บ
3. `pnpm deploy:hosting` (ตั้ง `FIREBASE_ACCOUNT` ถ้าบัญชี Firebase ในเครื่องไม่ใช่เจ้าของโปรเจกต์) ห้ามรัน `firebase deploy` จาก working tree
4. เปิด https://uniflow-mrp.web.app ใน Browser แท็บใหม่ ตรวจว่าโหลดได้และไม่มี error ใน console แล้วปิดแท็บ
5. รายงานผลเป็นภาษาไทย พร้อม commit และ URL
