import { useEffect, useLayoutEffect, useMemo, useRef, useState, type ClipboardEvent, type KeyboardEvent } from 'react'
import { useTranslation } from 'react-i18next'
import { FileText, Lock, MessageCircle, Paperclip, Send, Trash2, X } from 'lucide-react'
import { useAuth } from '@/app/auth'
import { errorMessage } from '@/lib/errors'
import { cn } from '@/lib/utils'
import { appLocale } from '@/shared/locale'
import { Button } from '@/shared/ui/button'
import { Textarea } from '@/shared/ui/input'
import { ErrorNote, ListSkeleton } from '@/shared/ui/page'
import { useToast } from '@/shared/ui/toast'
import { formatDateTime, formatRelative } from '../orders/format'
import type { StepType } from '../masters/processes/api'
import type { JobStatus } from './api'
import {
  CHAT_MAX_BODY, CHAT_MAX_BYTES, CHAT_MAX_FILES, CHAT_OPEN_JOB, CHAT_TYPES, CHAT_UNRELEASED_JOB,
  chatFileType, isImageType, useAddStepMessage, useDeleteStepMessage, useStepMessages,
  type StepChatFile, type StepMessage,
} from './step-chat-api'

const fmtBytes = (n: number) =>
  n >= 1024 * 1024
    ? `${new Intl.NumberFormat(appLocale(), { maximumFractionDigits: 1 }).format(n / 1024 / 1024)} MB`
    : `${new Intl.NumberFormat(appLocale(), { maximumFractionDigits: 0 }).format(Math.max(1, n / 1024))} KB`

type Props = {
  stepId: string
  jobId: string
  jobStatus: JobStatus
  stepType: StepType
  /** Bigger targets for the shop-floor sheet. */
  big?: boolean
  className?: string
}

// Thread on a design step (docs/design/design-step-chat-design.md §7). Not a gate: nothing here
// blocks starting or finishing the step. Every internal role reads and posts; delete follows can_delete.
export function StepChat({ stepId, jobId, jobStatus, stepType, big, className }: Props) {
  const { t } = useTranslation()
  const released = !CHAT_UNRELEASED_JOB.includes(jobStatus)
  const canPost = stepType === 'design' && CHAT_OPEN_JOB.includes(jobStatus)
  // Posting waits for approval, but a thread that already exists stays readable: a re-flow sends a
  // released job back to pending approval (or planning) and keeps its steps and their chat.
  const messages = useStepMessages(stepId)
  const showThread = released || (messages.data?.length ?? 0) > 0

  const notice = !released ? t('stepChat.notReleased')
    : jobStatus === 'completed' || jobStatus === 'cancelled' ? t('stepChat.closed')
    : stepType !== 'design' ? t('stepChat.notDesign')
    : null

  return (
    <div className={cn('flex flex-col gap-2', big ? 'text-base' : 'text-sm', className)}>
      {showThread && (
        messages.isLoading ? <ListSkeleton rows={2} />
        : messages.error ? (
          <div className="flex flex-col items-start gap-2">
            <ErrorNote>{errorMessage(messages.error)}</ErrorNote>
            <Button variant="ghost" size="sm" onClick={() => messages.refetch()}>{t('stepChat.retry')}</Button>
          </div>
        ) : <Thread items={messages.data ?? []} stepId={stepId} big={big} />
      )}
      {notice && (
        <p className="flex items-center gap-2 rounded-lg bg-surface-2 px-3 py-2.5 text-muted">
          <Lock className="size-4 shrink-0" aria-hidden />{notice}
        </p>
      )}
      {canPost && <Composer stepId={stepId} jobId={jobId} big={big} />}
    </div>
  )
}

function Thread({ items, stepId, big }: { items: StepMessage[]; stepId: string; big?: boolean }) {
  const { t } = useTranslation()
  const toast = useToast()
  const { session } = useAuth()
  const me = session?.user.id
  const remove = useDeleteStepMessage(stepId)
  const list = useRef<HTMLOListElement>(null)
  const nearBottom = useRef(true)
  const [now, setNow] = useState(() => new Date())
  useEffect(() => {
    const id = setInterval(() => setNow(new Date()), 60_000)
    return () => clearInterval(id)
  }, [])

  // Open at the latest message; follow new ones unless the reader has scrolled up into history.
  const last = items.at(-1)
  const lastKey = last ? `${last.id}:${last.deleted_at ?? ''}` : ''
  const mine = !!last && last.author_id === me
  useLayoutEffect(() => {
    const el = list.current
    if (el && (nearBottom.current || mine)) el.scrollTop = el.scrollHeight
  }, [lastKey, mine])

  function onDelete(m: StepMessage) {
    if (!window.confirm(t('stepChat.deleteConfirm'))) return
    remove.mutate(m.id, { onError: (err) => toast({ tone: 'error', message: errorMessage(err) }) })
  }

  if (items.length === 0) {
    return (
      <p className="flex items-center gap-2 rounded-lg bg-surface-2 px-3 py-2.5 text-muted">
        <MessageCircle className="size-4 shrink-0" aria-hidden />{t('stepChat.empty')}
      </p>
    )
  }

  return (
    <ol ref={list} aria-live="polite" aria-label={t('stepChat.title')}
      onScroll={(e) => {
        const el = e.currentTarget
        nearBottom.current = el.scrollHeight - el.scrollTop - el.clientHeight < 80
      }}
      className={cn('flex flex-col gap-3 overflow-y-auto overscroll-contain rounded-lg bg-surface-2/50 p-2.5', big ? 'max-h-[28rem]' : 'max-h-96')}>
      {items.map((m) => {
        const own = !!me && m.author_id === me
        const name = m.author_name ?? t('stepChat.deletedUser')
        return (
          <li key={m.id} className={cn('group flex max-w-[88%] flex-col gap-0.5', own ? 'items-end self-end' : 'items-start self-start')}>
            <div className={cn('flex flex-wrap items-baseline gap-x-1.5 px-1 text-xs text-muted', own && 'flex-row-reverse')}>
              {/* Sender and full date-time on every message, own ones too (owner, 2026-12-10). */}
              <span className={cn('font-medium', m.author_name && 'text-fg')}>{name}</span>
              <span aria-hidden="true">·</span>
              <time dateTime={m.created_at} title={formatRelative(m.created_at, now)}>{formatDateTime(m.created_at)}</time>
            </div>
            <div className={cn('flex items-start gap-1', own && 'flex-row-reverse')}>
              <div className={cn('min-w-0 rounded-2xl px-3 py-2', own ? 'rounded-tr-sm bg-brand/15' : 'rounded-tl-sm border border-border bg-surface')}>
                {m.deleted_at ? (
                  <p className="italic text-muted">{t('stepChat.deleted')}</p>
                ) : (
                  <>
                    {m.body && <p className="whitespace-pre-line break-words">{m.body}</p>}
                    {m.attachments && m.attachments.length > 0 && (
                      <div className={cn('flex flex-wrap gap-1.5', m.body && 'mt-2', own && 'justify-end')}>
                        {m.attachments.map((f) => <Attachment key={f.id} file={f} big={big} />)}
                      </div>
                    )}
                  </>
                )}
              </div>
              {m.can_delete && !m.deleted_at && (
                <button type="button" aria-label={t('stepChat.delete')} title={t('stepChat.delete')}
                  disabled={remove.isPending && remove.variables === m.id}
                  onClick={() => onDelete(m)}
                  className="grid size-8 shrink-0 place-items-center rounded-md text-muted hover:bg-surface-2 hover:text-status-risk disabled:opacity-50 pointer-coarse:size-11">
                  <Trash2 className="size-4" />
                </button>
              )}
            </div>
          </li>
        )
      })}
    </ol>
  )
}

// Opens the original in a new tab: full resolution for artwork, the browser's own PDF viewer.
function Attachment({ file, big }: { file: StepChatFile; big?: boolean }) {
  const { t } = useTranslation()
  const image = isImageType(file.mime_type)
  const box = big ? 'size-28' : 'size-20'
  const label = t('stepChat.openFile', { name: file.file_name })
  if (!file.url) {
    return (
      <span className={cn('grid place-items-center rounded-lg border border-dashed border-border p-1 text-center text-[11px] text-muted', box)}>
        {t('stepChat.fileUnavailable')}
      </span>
    )
  }
  if (image) {
    return (
      <a href={file.url} target="_blank" rel="noopener noreferrer" aria-label={label} title={file.file_name}
        className={cn('block overflow-hidden rounded-lg border border-border bg-surface-2', box)}>
        <img src={file.url} alt={file.file_name} loading="lazy" className="size-full object-cover" />
      </a>
    )
  }
  return (
    <a href={file.url} target="_blank" rel="noopener noreferrer" aria-label={label} title={file.file_name}
      className={cn('flex max-w-60 items-center gap-2 rounded-lg border border-border bg-surface px-2.5 py-2 hover:border-brand pointer-coarse:min-h-11')}>
      <FileText className="size-5 shrink-0 text-status-risk" aria-hidden />
      <span className="min-w-0">
        <span className="block truncate text-sm">{file.file_name}</span>
        <span className="tabular block text-xs text-muted">PDF · {fmtBytes(file.size_bytes)}</span>
      </span>
    </a>
  )
}

type Pending = { key: string; file: File; preview: string | null }

function Composer({ stepId, jobId, big }: { stepId: string; jobId: string; big?: boolean }) {
  const { t } = useTranslation()
  const toast = useToast()
  const add = useAddStepMessage(stepId, jobId)
  const [body, setBody] = useState('')
  const [files, setFiles] = useState<Pending[]>([])
  const [error, setError] = useState<string | null>(null)
  const box = useRef<HTMLTextAreaElement>(null)
  const input = useRef<HTMLInputElement>(null)

  // Grow with the text up to ~8 lines, then scroll.
  useEffect(() => {
    const el = box.current
    if (!el) return
    el.style.height = 'auto'
    el.style.height = `${Math.min(el.scrollHeight + 2, 200)}px`
  }, [body])

  // Free the preview URLs when the composer goes away.
  const filesRef = useRef(files)
  filesRef.current = files
  useEffect(() => () => filesRef.current.forEach((f) => f.preview && URL.revokeObjectURL(f.preview)), [])

  const trimmed = body.trim()
  const tooLong = trimmed.length > CHAT_MAX_BODY
  const accept = useMemo(() => [...CHAT_TYPES, '.jpg', '.jpeg', '.png', '.webp', '.pdf'].join(','), [])

  // Check type, size and count before anything is uploaded (the database checks again).
  function addFiles(picked: File[]) {
    if (input.current) input.current.value = ''
    if (picked.length === 0) return
    const problems: string[] = []
    const ok: Pending[] = []
    for (const file of picked) {
      const mime = chatFileType(file)
      if (!mime) problems.push(t('stepChat.badType', { name: file.name }))
      // Photos over the limit are re-encoded on send; a PDF cannot be.
      else if (file.size === 0 || (file.size > CHAT_MAX_BYTES && !isImageType(mime))) problems.push(t('stepChat.tooBig', { name: file.name }))
      else ok.push({ key: crypto.randomUUID(), file, preview: isImageType(mime) ? URL.createObjectURL(file) : null })
    }
    const room = CHAT_MAX_FILES - files.length
    if (ok.length > room) {
      problems.push(t('stepChat.tooMany', { n: CHAT_MAX_FILES }))
      ok.splice(room).forEach((f) => f.preview && URL.revokeObjectURL(f.preview))
    }
    if (ok.length) setFiles((all) => [...all, ...ok])
    setError(problems.length ? problems.join(' · ') : null)
  }

  function removeFile(key: string) {
    setFiles((all) => {
      const gone = all.find((f) => f.key === key)
      if (gone?.preview) URL.revokeObjectURL(gone.preview)
      return all.filter((f) => f.key !== key)
    })
  }

  function send() {
    if (add.isPending) return
    if (!trimmed && files.length === 0) return setError(t('errors.chat.empty'))
    if (tooLong) return setError(t('errors.chat.too_long'))
    setError(null)
    add.mutate(
      { body: trimmed, files: files.map((f) => f.file) },
      {
        onSuccess: () => {
          setBody('')
          files.forEach((f) => f.preview && URL.revokeObjectURL(f.preview))
          setFiles([])
        },
        // Keep the text and the files so nothing is lost.
        onError: (err) => toast({ tone: 'error', message: errorMessage(err) }),
      },
    )
  }

  function onKeyDown(e: KeyboardEvent<HTMLTextAreaElement>) {
    if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) {
      e.preventDefault()
      send()
    }
  }

  // Pasting a screenshot attaches it.
  function onPaste(e: ClipboardEvent<HTMLTextAreaElement>) {
    if (add.isPending) return e.preventDefault()
    const pasted = Array.from(e.clipboardData.files)
    if (pasted.length === 0) return
    e.preventDefault()
    addFiles(pasted)
  }

  return (
    <div>
      <div className="rounded-lg border border-border bg-surface focus-within:border-brand focus-within:ring-2 focus-within:ring-brand/40">
        {files.length > 0 && (
          <ul className="flex flex-wrap gap-2 px-2 pt-2" aria-label={t('stepChat.attached')}>
            {files.map((f) => (
              <li key={f.key} className="relative">
                {f.preview ? (
                  <img src={f.preview} alt={f.file.name} className={cn('rounded-lg border border-border object-cover', big ? 'size-20' : 'size-16')} />
                ) : (
                  <span className={cn('flex flex-col items-center justify-center gap-1 rounded-lg border border-border bg-surface-2 p-1 text-center', big ? 'size-20' : 'size-16')}>
                    <FileText className="size-5 text-status-risk" aria-hidden />
                    <span className="w-full truncate text-[10px]">{f.file.name}</span>
                  </span>
                )}
                <button type="button" onClick={() => removeFile(f.key)} disabled={add.isPending}
                  aria-label={t('stepChat.removeFile', { name: f.file.name })}
                  className="absolute -right-2 -top-2 grid size-6 place-items-center rounded-full bg-fg text-bg shadow disabled:opacity-50 pointer-coarse:size-8">
                  <X className="size-3.5" />
                </button>
              </li>
            ))}
          </ul>
        )}
        <Textarea
          ref={box}
          aria-label={t('stepChat.placeholder')}
          placeholder={t('stepChat.placeholder')}
          value={body}
          onChange={(e) => {
            setBody(e.target.value)
            if (error) setError(null)
          }}
          onKeyDown={onKeyDown}
          onPaste={onPaste}
          // Locked while sending: success clears the draft, so later edits would be lost.
          readOnly={add.isPending}
          aria-busy={add.isPending}
          aria-invalid={!!error || tooLong}
          className={cn('resize-none overflow-y-auto border-0 focus:ring-0', big ? 'min-h-24 text-base' : 'min-h-16')}
        />
        <div className="flex items-center gap-2 px-2 pb-2">
          <Button variant="ghost" size={big ? 'lg' : 'sm'} onClick={() => input.current?.click()}
            disabled={add.isPending || files.length >= CHAT_MAX_FILES} title={t('stepChat.attachHint', { n: CHAT_MAX_FILES })}>
            <Paperclip className="size-4" aria-hidden />{t('stepChat.attach')}
          </Button>
          <span className="ml-auto" />
          {trimmed.length > CHAT_MAX_BODY - 200 && (
            <span className={cn('tabular text-xs', tooLong ? 'text-status-risk' : 'text-muted')}>
              {new Intl.NumberFormat(appLocale()).format(trimmed.length)}/{new Intl.NumberFormat(appLocale()).format(CHAT_MAX_BODY)}
            </span>
          )}
          <span className="hidden text-xs text-muted pointer-fine:inline">{t('stepChat.sendHint')}</span>
          <Button size={big ? 'lg' : 'sm'} onClick={send} loading={add.isPending} disabled={(!trimmed && files.length === 0) || tooLong}>
            <Send className="size-3.5" aria-hidden />
            {add.isPending && files.length > 0 ? t('stepChat.uploading') : t('stepChat.send')}
          </Button>
        </div>
      </div>
      {error && <p className="mt-1.5 text-xs text-status-risk" role="alert">{error}</p>}
      <input ref={input} type="file" accept={accept} multiple hidden onChange={(e) => addFiles(Array.from(e.target.files ?? []))} />
    </div>
  )
}

/** Opens the thread under a step; the badge is the number of messages (v1 has no per-person unread). */
export function StepChatButton({ count, expanded, onClick, big, className }: {
  stepId?: string; count?: number; expanded: boolean; onClick: () => void; big?: boolean; className?: string
}) {
  const { t } = useTranslation()
  return (
    <button type="button" onClick={onClick} aria-expanded={expanded}
      className={cn('inline-flex shrink-0 items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs font-medium hover:border-brand hover:text-brand pointer-coarse:min-h-11 pointer-coarse:px-3',
        expanded ? 'border-brand bg-brand/10 text-brand' : 'border-border text-muted', big && 'px-3 py-2 text-sm', className)}>
      <MessageCircle className="size-3.5" aria-hidden />
      {expanded ? t('stepChat.hide') : t('stepChat.open')}
      {count != null && count > 0 && (
        <span className="tabular min-w-5 rounded-full bg-brand px-1.5 text-center text-[11px] leading-5 text-brand-fg">{count > 99 ? '99+' : count}</span>
      )}
    </button>
  )
}
