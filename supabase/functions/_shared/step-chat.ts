// Design step chat, security review M1: move the files of deleted messages to
// quarantine/<original path> so signed URLs minted for the original path stop working (404).
// Used by delete-step-message (right after a delete) and step-chat-sweep (hourly catch-up).
// Every call here uses the service role; callers check permission first.
import type { SupabaseClient } from 'npm:@supabase/supabase-js@2.118.0'

export const CHAT_BUCKET = 'step-chat-files'

type Pending = { file_id: string; file_path: string; target_path: string; o_source: boolean | null; o_target: boolean | null }

/** Move every pending file (of one message, or of all deleted messages). Returns counts; never throws. */
export async function quarantineFiles(admin: SupabaseClient, messageId: string | null, limit = 200) {
  const { data, error } = await admin.schema('api').rpc('step_chat_files_to_quarantine', { p_message: messageId, p_limit: limit })
  if (error) return { quarantined: 0, pending: -1, error: error.message }
  let quarantined = 0
  let pending = 0
  for (const f of (data ?? []) as Pending[]) {
    // Moved before but not recorded (the function stopped in between): only record it.
    if (!(f.o_target && !f.o_source)) {
      if (f.o_source === false && !f.o_target) {
        pending++   // no object at either path: nothing to serve, leave the row for a look
        continue
      }
      const moved = await admin.storage.from(CHAT_BUCKET).move(f.file_path, f.target_path)
      if (moved.error) {
        pending++
        continue
      }
    }
    const { error: markError } = await admin.schema('api').rpc('step_chat_mark_quarantined', { p_file: f.file_id, p_new_path: f.target_path })
    if (markError) pending++
    else quarantined++
  }
  return { quarantined, pending }
}

/** Remove orphaned objects (never-attached uploads past the grace, files of deleted steps). */
export async function removeOrphans(admin: SupabaseClient, limit = 500) {
  const { data, error } = await admin.schema('api').rpc('step_chat_orphans', { p_limit: limit })
  if (error) return { removed: 0, error: error.message }
  const names = ((data ?? []) as { name: string }[]).map((r) => r.name)
  let removed = 0
  for (let i = 0; i < names.length; i += 100) {
    const batch = names.slice(i, i + 100)
    const res = await admin.storage.from(CHAT_BUCKET).remove(batch)
    if (!res.error) removed += res.data?.length ?? 0
  }
  return { removed }
}
