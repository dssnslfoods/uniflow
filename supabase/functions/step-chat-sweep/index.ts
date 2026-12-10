// Hourly clean-up of design step chat files, called by pg_cron through pg_net
// (app.step_chat_sweep_kick, migration 20261210000002). Not for browsers: deployed without JWT
// verification and accepts only the shared secret STEP_CHAT_SWEEP_SECRET in x-sweep-secret.
//   1. finishes quarantine moves that did not complete (and deletes made before M1 was fixed);
//   2. removes orphaned objects (uploads never attached after 24 h, files of deleted steps).
import { createClient } from 'npm:@supabase/supabase-js@2.118.0'
import { quarantineFiles, removeOrphans } from '../_shared/step-chat.ts'

function reply(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

function sameSecret(a: string, b: string) {
  if (a.length !== b.length) return false
  let diff = 0
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i)
  return diff === 0
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return reply(405, { code: 'method_not_allowed' })
  const secret = Deno.env.get('STEP_CHAT_SWEEP_SECRET') ?? ''
  if (secret.length < 32 || !sameSecret(req.headers.get('x-sweep-secret') ?? '', secret)) {
    return reply(401, { code: 'auth.required' })
  }

  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, {
    auth: { persistSession: false },
  })
  const moved = await quarantineFiles(admin, null, 500)
  const orphans = await removeOrphans(admin, 500)
  return reply(200, { ...moved, ...orphans })
})
