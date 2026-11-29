import { forwardRef, useRef } from 'react'
import { useTranslation } from 'react-i18next'
import { FileText, FileUp, Loader2, RefreshCw, X } from 'lucide-react'
import { cn } from '@/lib/utils'

export const PO_FILE_TYPES = ['application/pdf', 'image/png', 'image/jpeg']

type Props = {
  /** Shown file: a local (unsaved) one or the saved one; null = none. */
  name: string | null
  size?: number
  isImage: boolean
  /** Thumbnail source for images (local object URL or signed URL). */
  thumbUrl: string | null
  pending: boolean
  uploading: boolean
  editable: boolean
  error: string | null
  viewerOpen: boolean
  viewerId: string
  onToggleViewer: () => void
  onFile: (f: File | undefined) => void
  onRemove: () => void
}

const formatSize = (bytes: number) =>
  bytes >= 1024 * 1024 ? `${(bytes / 1024 / 1024).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`

// "PO file" slot in the header grid: a 36px chip that opens the viewer, sized like the inputs beside it.
export const PoFileField = forwardRef<HTMLDivElement, Props>(function PoFileField(
  { name, size, isImage, thumbUrl, pending, uploading, editable, error, viewerOpen, viewerId, onToggleViewer, onFile, onRemove },
  chipRef,
) {
  const { t } = useTranslation()
  const input = useRef<HTMLInputElement>(null)
  const pick = () => input.current?.click()
  const iconBtn =
    'grid size-7 shrink-0 place-items-center rounded-md text-muted hover:bg-surface hover:text-fg disabled:opacity-50 pointer-coarse:size-11'

  return (
    <div className="flex min-w-0 flex-col gap-1.5">
      <span className="text-[13px] font-medium text-fg">{t('orders.file')}</span>
      <input
        ref={input}
        type="file"
        accept={PO_FILE_TYPES.join(',')}
        className="hidden"
        onChange={(e) => {
          onFile(e.target.files?.[0])
          e.target.value = ''
        }}
      />

      {name ? (
        <div
          ref={chipRef}
          role="button"
          tabIndex={0}
          aria-expanded={viewerOpen}
          aria-controls={viewerId}
          aria-label={`${t('orders.file')}: ${name}`}
          onClick={onToggleViewer}
          onKeyDown={(e) => {
            if (e.target !== e.currentTarget) return
            if (e.key === 'Enter' || e.key === ' ') {
              e.preventDefault()
              onToggleViewer()
            }
          }}
          className={cn(
            'flex h-9 min-w-0 cursor-pointer items-center gap-2 rounded-lg border bg-surface-2 py-1 pl-1.5 pr-1 pointer-coarse:h-11',
            'focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-brand',
            viewerOpen ? 'border-brand' : 'border-transparent hover:border-border',
          )}
        >
          <span
            className={cn(
              'grid size-7 shrink-0 place-items-center overflow-hidden rounded-[5px]',
              !uploading && !isImage && 'bg-status-risk/10 text-status-risk',
            )}
            aria-hidden
          >
            {uploading ? (
              <Loader2 className="size-4 animate-spin text-muted" />
            ) : isImage && thumbUrl ? (
              <img src={thumbUrl} alt="" className="size-full object-cover" />
            ) : (
              <FileText className="size-4" />
            )}
          </span>
          <span className="min-w-0 flex-1 truncate text-[13px]" title={name}>{name}</span>
          {uploading && <span className="sr-only">{t('orders.uploading')}</span>}
          {editable && (
            <>
              <button
                type="button"
                className={iconBtn}
                disabled={uploading}
                aria-label={t('orders.replaceFile')}
                title={t('orders.replaceFile')}
                onClick={(e) => {
                  e.stopPropagation()
                  pick()
                }}
              >
                <RefreshCw className="size-3.5" />
              </button>
              <button
                type="button"
                className={iconBtn}
                disabled={uploading}
                aria-label={t('orders.removeFile')}
                title={t('orders.removeFile')}
                onClick={(e) => {
                  e.stopPropagation()
                  onRemove()
                }}
              >
                <X className="size-4" />
              </button>
            </>
          )}
        </div>
      ) : editable ? (
        <button
          type="button"
          onClick={pick}
          className="flex h-9 w-full items-center gap-2 rounded-lg border-[1.5px] border-dashed border-border px-3 text-muted transition-colors hover:border-brand hover:text-brand focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-brand pointer-coarse:h-11"
        >
          <FileUp className="size-4 shrink-0" aria-hidden />
          <span className="truncate">{t('orders.attachFile')}</span>
        </button>
      ) : (
        <p className="flex h-9 items-center text-muted pointer-coarse:h-11">{t('orders.noFile')}</p>
      )}

      {error ? (
        <p className="text-xs text-status-risk" role="alert">{error}</p>
      ) : name ? (
        // Under the chip, not in it: the chip is ~180px wide in the 4-column header and the name needs the room.
        (pending || size != null) && (
          <p className="flex flex-wrap items-center gap-1.5 text-xs text-muted">
            {size != null && <span className="tabular">{formatSize(size)}</span>}
            {pending && (
              <span className="whitespace-nowrap rounded-full bg-status-paused/10 px-1.5 text-[11px] text-status-paused">
                {t('orders.pendingUpload')}
              </span>
            )}
          </p>
        )
      ) : (
        editable && <p className="text-xs text-muted">{t('orders.fileHint')}</p>
      )}
    </div>
  )
})
