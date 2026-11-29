import { useEffect, useRef, useState, type KeyboardEvent } from 'react'
import { useTranslation } from 'react-i18next'
import { MessageSquare, Send, Trash2 } from 'lucide-react'
import { useAuth } from '@/app/auth'
import { errorMessage } from '@/lib/errors'
import { cn } from '@/lib/utils'
import { Button } from '@/shared/ui/button'
import { Textarea } from '@/shared/ui/input'
import { ErrorNote, ListSkeleton } from '@/shared/ui/page'
import { useToast } from '@/shared/ui/toast'
import { COMMENT_MAX, useAddOrderComment, useDeleteOrderComment, useOrderComments, type OrderComment } from './api'
import { formatDateTime, formatRelative } from './format'

// Who may read and write the thread (owner decision 2026-11-29; staff never sees POs, D-25).
const COMMENT_ROLES = ['admin', 'executive', 'manager', 'supervisor'] as const

// Two leading characters, keeping Thai vowel/tone marks with their consonant.
function initials(name: string) {
  const words = name.trim().split(/\s+/)
  if (words.length > 1 && /^[A-Za-z]/.test(words[0]) && /^[A-Za-z]/.test(words[1])) return (words[0][0] + words[1][0]).toUpperCase()
  const chars = Array.from(name.trim())
  let out = chars.slice(0, 2).join('')
  for (let i = 2; i < chars.length && /\p{M}/u.test(chars[i]); i++) out += chars[i]
  return out.toUpperCase()
}

// Comment thread on a PO. Posting is immediate and independent of the form's Save buttons.
export function OrderComments({ orderId }: { orderId: string | null }) {
  const { t } = useTranslation()
  const { hasRole } = useAuth()
  const allowed = hasRole(...COMMENT_ROLES)
  const comments = useOrderComments(orderId && allowed ? orderId : null)
  const count = comments.data?.filter((c) => !c.deleted_at).length

  if (!allowed) return null

  return (
    <section className="rounded-[var(--radius-card)] border border-border bg-surface">
      <header className="border-b border-border px-5 py-3">
        <h2 className="font-semibold">
          {t('comments.title')}
          {orderId && count != null && <span className="tabular ml-1 font-normal text-muted">({count})</span>}
        </h2>
      </header>
      <div className="px-5 pb-5 pt-1">
        {!orderId ? (
          <p className="mt-4 flex items-center gap-2 rounded-lg bg-surface-2 p-3.5 text-muted">
            <MessageSquare className="size-4 shrink-0" aria-hidden />
            {t('comments.saveFirst')}
          </p>
        ) : comments.isLoading ? (
          <div className="pt-4"><ListSkeleton rows={2} /></div>
        ) : comments.error ? (
          <div className="flex flex-col items-start gap-2 pt-4">
            <ErrorNote>{errorMessage(comments.error)}</ErrorNote>
            <Button variant="ghost" size="sm" onClick={() => comments.refetch()}>{t('comments.retry')}</Button>
          </div>
        ) : (
          <Thread orderId={orderId} items={comments.data ?? []} />
        )}
      </div>
    </section>
  )
}

function Thread({ orderId, items }: { orderId: string; items: OrderComment[] }) {
  const { t } = useTranslation()
  const toast = useToast()
  const add = useAddOrderComment()
  const remove = useDeleteOrderComment()
  const [body, setBody] = useState('')
  const [error, setError] = useState<string | null>(null)
  const box = useRef<HTMLTextAreaElement>(null)
  const list = useRef<HTMLOListElement>(null)
  // Re-render relative times ("5 minutes ago") once a minute.
  const [now, setNow] = useState(() => new Date())
  useEffect(() => {
    const id = setInterval(() => setNow(new Date()), 60_000)
    return () => clearInterval(id)
  }, [])

  // Grow with the text up to ~8 lines, then scroll.
  useEffect(() => {
    const el = box.current
    if (!el) return
    el.style.height = 'auto'
    el.style.height = `${Math.min(el.scrollHeight + 2, 200)}px`
  }, [body])

  const trimmed = body.trim()
  const tooLong = trimmed.length > COMMENT_MAX

  function send() {
    if (add.isPending) return
    if (!trimmed) return setError(t('errors.comment.empty'))
    if (tooLong) return setError(t('errors.comment.too_long'))
    setError(null)
    add.mutate(
      { orderId, body: trimmed },
      {
        // The hook refetches before this runs, so the new comment is already the last item.
        onSuccess: () => {
          setBody('')
          requestAnimationFrame(() => list.current?.lastElementChild?.scrollIntoView({ block: 'nearest', behavior: 'smooth' }))
        },
        // Keep the text so nothing typed is lost.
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

  function onDelete(c: OrderComment) {
    if (!window.confirm(t('comments.deleteConfirm'))) return
    remove.mutate({ orderId, commentId: c.id }, { onError: (err) => toast({ tone: 'error', message: errorMessage(err) }) })
  }

  return (
    <>
      <ol ref={list} aria-live="polite" className="flex flex-col">
        {items.length === 0 && <li className="py-4 text-muted">{t('comments.empty')}</li>}
        {items.map((c) => {
          const name = c.author_name ?? t('comments.deletedUser')
          return (
            <li key={c.id} className="group flex gap-2.5 py-3">
              <span className="grid size-7 shrink-0 place-items-center rounded-full bg-surface-2 text-xs text-muted" aria-hidden>
                {initials(name)}
              </span>
              <div className="min-w-0 flex-1">
                <div className="flex flex-wrap items-baseline gap-x-1.5">
                  <span className={cn('font-medium', !c.author_name && 'text-muted')}>{name}</span>
                  <time dateTime={c.created_at} title={formatDateTime(c.created_at)} className="text-xs text-muted">
                    · {formatRelative(c.created_at, now)}
                  </time>
                </div>
                {c.deleted_at ? (
                  <p className="mt-0.5 italic text-muted">{t('comments.deleted')}</p>
                ) : (
                  <p className="mt-0.5 max-w-[72ch] whitespace-pre-line break-words">{c.body}</p>
                )}
              </div>
              {c.can_delete && !c.deleted_at && (
                <button
                  type="button"
                  aria-label={t('comments.delete')}
                  title={t('comments.delete')}
                  disabled={remove.isPending && remove.variables?.commentId === c.id}
                  onClick={() => onDelete(c)}
                  className="grid size-8 shrink-0 place-items-center self-start rounded-md text-muted hover:bg-surface-2 hover:text-status-risk disabled:opacity-50 pointer-coarse:size-11"
                >
                  <Trash2 className="size-4" />
                </button>
              )}
            </li>
          )
        })}
      </ol>

      <div className="mt-2 rounded-lg border border-border focus-within:border-brand focus-within:ring-2 focus-within:ring-brand/40">
        <Textarea
          ref={box}
          aria-label={t('comments.placeholder')}
          placeholder={t('comments.placeholder')}
          value={body}
          onChange={(e) => {
            setBody(e.target.value)
            if (error) setError(null)
          }}
          onKeyDown={onKeyDown}
          aria-invalid={!!error || tooLong}
          className="resize-none overflow-y-auto border-0 focus:ring-0"
        />
        <div className="flex items-center justify-end gap-2 px-2 pb-2">
          {trimmed.length > COMMENT_MAX - 200 && (
            <span className={cn('tabular text-xs', tooLong ? 'text-status-risk' : 'text-muted')}>
              {trimmed.length.toLocaleString()}/{COMMENT_MAX.toLocaleString()}
            </span>
          )}
          <span className="hidden text-xs text-muted pointer-fine:inline">{t('comments.sendHint')}</span>
          <Button size="sm" onClick={send} loading={add.isPending} disabled={!trimmed}>
            <Send className="size-3.5" aria-hidden />
            {t('comments.send')}
          </Button>
        </div>
      </div>
      {error && <p className="mt-1.5 text-xs text-status-risk" role="alert">{error}</p>}
    </>
  )
}
