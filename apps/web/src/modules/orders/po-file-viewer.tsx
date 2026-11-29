import { useCallback, useEffect, useState, type RefObject } from 'react'
import { useTranslation } from 'react-i18next'
import { ExternalLink, Loader2 } from 'lucide-react'
import { cn } from '@/lib/utils'
import { Button } from '@/shared/ui/button'
import { ErrorNote } from '@/shared/ui/page'
import { clampPanelWidth, defaultPanelWidth, SidePanel, useIsDesktop } from '@/shared/ui/side-panel'

const STORE = 'uniflow.poViewer'

type Stored = { open?: boolean; width?: number }

function readStored(): Stored {
  try {
    return JSON.parse(localStorage.getItem(STORE) ?? '{}') as Stored
  } catch {
    return {}
  }
}

function writeStored(patch: Stored) {
  try {
    localStorage.setItem(STORE, JSON.stringify({ ...readStored(), ...patch }))
  } catch {
    // private mode / quota: the viewer still works, it just isn't remembered
  }
}

// Open/width of the PO viewer. Desktop remembers both (uniflow.poViewer); phones always start closed.
export function usePoViewer(hasFile: boolean) {
  const desktop = useIsDesktop()
  const [open, setOpenState] = useState(() => hasFile && desktop && !!readStored().open)
  const [width, setWidthState] = useState(() => (readStored().width ? clampPanelWidth(readStored().width!) : defaultPanelWidth()))
  const [expanded, setExpanded] = useState(false)

  const setOpen = useCallback(
    (v: boolean) => {
      setOpenState(v)
      if (!v) setExpanded(false)
      if (desktop) writeStored({ open: v })
    },
    [desktop],
  )
  const setWidth = useCallback((w: number) => {
    setWidthState(w)
    writeStored({ width: w })
  }, [])

  // No file left (removed) → nothing to show.
  useEffect(() => {
    if (!hasFile) setOpenState(false)
  }, [hasFile])

  // Keep the width inside 360px–60vw when the window shrinks.
  useEffect(() => {
    const onResize = () => setWidthState((w) => clampPanelWidth(w))
    window.addEventListener('resize', onResize)
    return () => window.removeEventListener('resize', onResize)
  }, [])

  return { open: open && hasFile, setOpen, width, setWidth, expanded, setExpanded, desktop }
}

export type PoViewerState = ReturnType<typeof usePoViewer>

type Props = {
  id: string
  viewer: PoViewerState
  name: string
  url: string | null
  isImage: boolean
  loading: boolean
  error: boolean
  onRetry: () => void
  returnFocus: RefObject<HTMLElement | null>
}

// The customer's PO beside the form while lines are keyed in (SRS D-13), without taking half the page.
export function PoFileViewer({ id, viewer, name, url, isImage, loading, error, onRetry, returnFocus }: Props) {
  const { t } = useTranslation()
  const [actualSize, setActualSize] = useState(false)

  return (
    <SidePanel
      id={id}
      open={viewer.open}
      label={t('orders.file')}
      title={<span title={name}>{name}</span>}
      onClose={() => viewer.setOpen(false)}
      width={viewer.width}
      onWidthChange={viewer.setWidth}
      expanded={viewer.expanded}
      onExpandedChange={viewer.setExpanded}
      returnFocus={returnFocus}
      labels={{ close: t('orders.viewer.close'), resize: t('orders.viewer.resize'), expand: t('orders.viewer.expand'), collapse: t('orders.viewer.collapse') }}
      actions={
        url && (
          <a
            href={url}
            target="_blank"
            rel="noreferrer"
            aria-label={t('orders.viewer.openNewTab')}
            title={t('orders.viewer.openNewTab')}
            className={cn(
              'inline-flex shrink-0 items-center justify-center gap-1.5 rounded-md text-muted hover:bg-surface-2 hover:text-fg',
              // On phones the link is the dependable way to read a multi-page PDF (iOS iframes show page 1 only).
              viewer.desktop ? 'size-9' : 'h-11 px-3 text-sm font-medium text-brand',
            )}
          >
            <ExternalLink className="size-4" aria-hidden />
            {!viewer.desktop && t('orders.viewer.openNewTab')}
          </a>
        )
      }
    >
      {error ? (
        <div className="flex flex-col items-start gap-3 p-4">
          <ErrorNote>{t('orders.viewer.loadError')}</ErrorNote>
          <Button variant="ghost" size="sm" onClick={onRetry}>{t('orders.viewer.retry')}</Button>
        </div>
      ) : loading || !url ? (
        <div className="grid flex-1 place-items-center bg-surface-2 text-muted">
          <Loader2 className="size-6 animate-spin" aria-hidden />
        </div>
      ) : isImage ? (
        <div className="flex-1 overflow-auto bg-surface-2 p-3">
          <button
            type="button"
            className={cn('block', actualSize ? 'cursor-zoom-out' : 'mx-auto cursor-zoom-in')}
            aria-label={actualSize ? t('orders.viewer.fitWidth') : t('orders.viewer.actualSize')}
            onClick={() => setActualSize((v) => !v)}
          >
            <img src={url} alt={name} className={actualSize ? 'max-w-none' : 'max-w-full'} />
          </button>
        </div>
      ) : (
        <iframe src={url} title={name} className="min-h-0 flex-1 bg-surface-2" />
      )}
    </SidePanel>
  )
}
