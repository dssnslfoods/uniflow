// Delete (soft) a message of a design step chat, then move its files to quarantine/ so a signed
// URL minted while the message was live stops working (security review M1).
// The caller's own JWT runs api.delete_step_message, which checks the caller is the author or an
// admin/manager of the same shop and soft-deletes; only then is the service role used to move the
// files. A move that fails is retried by the hourly step-chat-sweep.
import { createClient } from 'npm:@supabase/supabase-js@2.118.0'
import { quarantineFiles } from '../_shared/step-chat.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
}

function reply(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } })
}

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  if (req.method !== 'POST') return reply(405, { code: 'method_not_allowed' })

  const url = Deno.env.get('SUPABASE_URL')!
  const asCaller = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
    global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    auth: { persistSession: false },
  })
  const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } })

  let body: { messageId?: string }
  try {
    body = await req.json()
  } catch {
    return reply(400, { code: 'invalid_body' })
  }
  const messageId = body.messageId ?? ''
  if (!UUID.test(messageId)) return reply(400, { code: 'chat.not_found' })

  const { error } = await asCaller.schema('api').rpc('delete_step_message', { p_message: messageId })
  if (error) {
    const code = error.details ?? (error.code === 'PGRST301' || error.code === '401' ? 'auth.required' : 'chat.delete_failed')
    const status = code === 'auth.forbidden' ? 403 : code === 'chat.not_found' ? 404 : code === 'auth.required' ? 401 : 400
    return reply(status, { code, message: error.message })
  }

  const result = await quarantineFiles(admin, messageId)
  return reply(200, { ok: true, quarantined: result.quarantined, pending: result.pending })
})
