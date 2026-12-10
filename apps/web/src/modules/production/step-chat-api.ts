import { useMutation, useQuery, useQueryClient, type UseMutationResult, type UseQueryResult } from '@tanstack/react-query'
import { useAuth } from '@/app/auth'
import { shrinkImage } from '@/lib/image'
import { rpc, supabase } from '@/lib/supabase'
import { useTenantKey } from '@/shared/data'
import type { JobStatus } from './api'

// Chat on design steps (docs/design/design-step-chat-design.md §4). Read and write through api.* only.

export type StepChatFile = {
  id: string; file_path: string; file_name: string; mime_type: string; size_bytes: number
  width: number | null; height: number | null; url?: string | null
}
export type StepMessage = {
  id: string; body: string | null; author_id: string | null; author_name: string | null
  created_at: string; deleted_at: string | null; can_delete: boolean; attachments: StepChatFile[] | null
}

/** Shape of errors from PostgREST, and of the client-side checks below (same `details` key → errors.*). */
export type ChatError = { code?: string; message?: string; details?: string | null }

export const CHAT_BUCKET = 'step-chat-files'
export const CHAT_MAX_BODY = 2000
export const CHAT_MAX_FILES = 5
export const CHAT_MAX_BYTES = 20 * 1024 * 1024
export const CHAT_TYPES = ['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
export const CHAT_OPEN_JOB: JobStatus[] = ['approved', 'in_production', 'on_hold', 'ready_to_deliver', 'partially_delivered']
export const CHAT_UNRELEASED_JOB: JobStatus[] = ['planning', 'pending_approval']

const EXT: Record<string, string> = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'application/pdf': 'pdf' }
const BY_EXT: Record<string, string> = { jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp', pdf: 'application/pdf' }

/** Some browsers leave `type` empty (often for PDFs picked from cloud drives): fall back to the extension. */
export function chatFileType(file: File): string | null {
  if (CHAT_TYPES.includes(file.type)) return file.type
  if (file.type) return null
  return BY_EXT[file.name.split('.').pop()?.toLowerCase() ?? ''] ?? null
}

export const isImageType = (mime: string) => mime.startsWith('image/')

// Signed URLs are short-lived. Since M1 was fixed, deleting a message moves its files away, so
// their URLs return 404 at once; the short TTL stays as defence in depth. The thread refetches every 30 s, so keep each URL until it is close
// to expiry; signing again each time would give every image a new URL and reload it.
const SIGN_SECONDS = 10 * 60
const signed = new Map<string, { url: string; until: number }>()

async function signPaths(paths: string[]) {
  const now = Date.now()
  const missing = paths.filter((p) => (signed.get(p)?.until ?? 0) < now + 3 * 60_000)
  if (missing.length > 0) {
    const res = await supabase.storage.from(CHAT_BUCKET).createSignedUrls(missing, SIGN_SECONDS)
    if (res.error) throw res.error
    for (const s of res.data) if (s.path && s.signedUrl) signed.set(s.path, { url: s.signedUrl, until: now + SIGN_SECONDS * 1000 })
  }
  return (p: string) => signed.get(p)?.url ?? null
}

/** Oldest first. Realtime (app/realtime.ts) invalidates this; polling every 30 s is the fallback. */
export function useStepMessages(stepId: string | null): UseQueryResult<StepMessage[]> {
  const key = useTenantKey('step-chat', stepId)
  return useQuery({
    queryKey: key,
    enabled: !!stepId,
    refetchOnWindowFocus: true,
    refetchInterval: 30_000,
    queryFn: async () => {
      const { data, error } = await rpc().rpc('list_step_messages', { p_step: stepId! })
      if (error) throw error
      const rows = (data ?? []) as StepMessage[]
      const paths = rows.flatMap((m) => (m.deleted_at ? [] : (m.attachments ?? []).map((f) => f.file_path)))
      if (paths.length === 0) return rows
      // A file that cannot be signed shows as unavailable instead of failing the whole thread.
      const urlOf = await signPaths(paths).catch(() => () => null)
      return rows.map((m) => (m.attachments ? { ...m, attachments: m.attachments.map((f) => ({ ...f, url: urlOf(f.file_path) })) } : m))
    },
  })
}

async function imageSize(blob: Blob) {
  try {
    const bitmap = await createImageBitmap(blob)
    const size = { width: bitmap.width, height: bitmap.height }
    bitmap.close()
    return size
  } catch {
    return { width: null, height: null }
  }
}

type Prepared = { blob: Blob; mime: string; name: string; width: number | null; height: number | null }

// Originals are uploaded as they are (artwork detail matters, §3.1). Only a photo over 20 MB is
// re-encoded so it fits; a PDF over the limit is refused.
async function prepare(file: File): Promise<Prepared> {
  const mime = chatFileType(file)
  if (!mime) throw { details: 'chat.bad_file' } satisfies ChatError
  if (file.size > CHAT_MAX_BYTES) {
    if (!isImageType(mime)) throw { details: 'chat.bad_file' } satisfies ChatError
    const { blob, width, height } = await shrinkImage(file, 4096, 0.9)
    if (blob.size > CHAT_MAX_BYTES) throw { details: 'chat.bad_file' } satisfies ChatError
    return { blob, mime: 'image/jpeg', name: file.name.replace(/\.[^.]*$/, '') + '.jpg', width, height }
  }
  if (file.size === 0) throw { details: 'chat.bad_file' } satisfies ChatError
  const size = isImageType(mime) ? await imageSize(file) : { width: null, height: null }
  return { blob: file, mime, name: file.name, ...size }
}

/** Upload each file under <tenant>/<job>/<step>/<uuid>.<ext>, then post. On failure the uploaded files are removed. */
export function useAddStepMessage(stepId: string, jobId: string): UseMutationResult<string, ChatError, { body: string; files: File[] }> {
  const { claims } = useAuth()
  const qc = useQueryClient()
  const base = useTenantKey('step-chat')
  return useMutation<string, ChatError, { body: string; files: File[] }>({
    mutationFn: async ({ body, files }) => {
      const text = body.trim()
      if (!text && files.length === 0) throw { details: 'chat.empty' } satisfies ChatError
      if (text.length > CHAT_MAX_BODY) throw { details: 'chat.too_long' } satisfies ChatError
      if (files.length > CHAT_MAX_FILES) throw { details: 'chat.too_many_files' } satisfies ChatError

      const uploaded: string[] = []
      const cleanup = () => (uploaded.length ? supabase.storage.from(CHAT_BUCKET).remove(uploaded) : Promise.resolve())
      try {
        const meta = []
        for (const file of files) {
          const p = await prepare(file)
          const path = `${claims?.tenant_id}/${jobId}/${stepId}/${crypto.randomUUID()}.${EXT[p.mime]}`
          const up = await supabase.storage.from(CHAT_BUCKET).upload(path, p.blob, { contentType: p.mime })
          if (up.error) throw up.error
          uploaded.push(path)
          meta.push({ file_path: path, file_name: p.name.slice(0, 255), mime_type: p.mime, size_bytes: p.blob.size, width: p.width, height: p.height })
        }
        const { data, error } = await rpc().rpc('add_step_message', { p_step: stepId, p_body: text || null, p_files: meta })
        if (error) throw error
        return data as string
      } catch (err) {
        await cleanup().catch(() => undefined)   // cleanup only; the original error is what the user needs
        throw err
      }
    },
    // List and counts both sit under ['step-chat', tenant].
    onSettled: () => qc.invalidateQueries({ queryKey: base }),
  })
}

export function useDeleteStepMessage(_stepId: string): UseMutationResult<void, ChatError, string> {
  const qc = useQueryClient()
  const base = useTenantKey('step-chat')
  return useMutation<void, ChatError, string>({
    // Through the Edge Function: it soft-deletes with the caller's rights, then moves the files to
    // quarantine/ so signed URLs already handed out stop working (security review M1).
    mutationFn: async (messageId) => {
      const { error } = await supabase.functions.invoke('delete-step-message', { body: { messageId } })
      if (error) {
        const body = await (error as { context?: Response }).context?.json?.().catch(() => null)
        throw { message: body?.message ?? error.message, details: body?.code ?? null } satisfies ChatError
      }
    },
    onSettled: () => qc.invalidateQueries({ queryKey: base }),
  })
}

/** Messages (not deleted) per step of a job, for the badge on each design step. */
export function useStepMessageCounts(jobId: string, enabled = true): UseQueryResult<Map<string, { count: number; lastAt: string }>> {
  const key = useTenantKey('step-chat', 'counts', jobId)
  return useQuery({
    queryKey: key,
    enabled: enabled && !!jobId,
    retry: false,   // only a badge; never worth a retry storm
    queryFn: async () => {
      const { data, error } = await rpc().rpc('step_message_counts', { p_job: jobId })
      if (error) throw error
      const rows = (data ?? []) as { job_step_id: string; message_count: number; last_at: string }[]
      return new Map(rows.map((r) => [r.job_step_id, { count: Number(r.message_count), lastAt: r.last_at }]))
    },
  })
}
