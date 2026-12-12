import { useEffect, useRef } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import { useAuth } from './auth'

// Everything a board change can affect; refetched together.
const keys = ['board', 'machine-load', 'downtimes', 'job', 'jobs', 'dashboard', 'notifications', 'outsource', 'vendor-performance', 'stock', 'scan']
// Tables whose change needs only a few keys refetched.
const narrow: Record<string, string[]> = { job_step_messages: ['step-chat', 'notifications'] }

// Private per-tenant topic fed by app.broadcast_board() (design §6.8). One "changed" event per
// transaction; bursts are coalesced before refetching. Polling stays as the fallback.
export function useTenantRealtime() {
  const { claims, session } = useAuth()
  const qc = useQueryClient()
  const tenantId = claims?.tenant_id
  const userId = session?.user.id
  const token = useRef(session?.access_token)
  token.current = session?.access_token

  useEffect(() => {
    if (!tenantId || !userId || !token.current) return
    let timer: ReturnType<typeof setTimeout> | undefined
    const pending = new Set<string>()
    let cancelled = false
    let channel: ReturnType<typeof supabase.channel> | undefined

    supabase.realtime.setAuth(token.current).then(() => {
      if (cancelled) return
      channel = supabase
        .channel(`tenant:${tenantId}:board`, { config: { private: true } })
        .on('broadcast', { event: 'changed' }, (msg) => {
          // A chat message touches only the threads and the bell (design-step-chat §6), not the board.
          const table = (msg.payload as { table?: string } | undefined)?.table
          const affected = table && Object.hasOwn(narrow, table) ? narrow[table] : keys
          affected.forEach((k) => pending.add(k))
          clearTimeout(timer)
          timer = setTimeout(() => {
            pending.forEach((k) => qc.invalidateQueries({ queryKey: [k, tenantId] }))
            pending.clear()
          }, 300)
        })
        .subscribe()
    })

    return () => {
      cancelled = true
      clearTimeout(timer)
      if (channel) supabase.removeChannel(channel)
    }
    // Not the token: supabase-js hands each refreshed one to the open channel. Rejoining for it would
    // miss the events of that moment.
  }, [tenantId, userId, qc])
}
