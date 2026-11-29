import { useEffect, useRef, useState, useSyncExternalStore, type KeyboardEvent, type PointerEvent, type ReactNode, type RefObject } from 'react'
import { Maximize2, Minimize2, X } from 'lucide-react'
import { cn } from '@/lib/utils'

const DESKTOP = '(min-width: 1024px)'

// true at lg+ (where the sidebar shows): the panel is a side sheet there, a bottom sheet below.
export function useIsDesktop() {
  return useSyncExternalStore(
    (cb) => {
      const mq = matchMedia(DESKTOP)
      mq.addEventListener('change', cb)
      return () => mq.removeEventListener('change', cb)
    },
    () => matchMedia(DESKTOP).matches,
  )
}

export const SIDE_PANEL_MIN = 360
export const sidePanelMax = () => Math.round(window.innerWidth * 0.6)
export const clampPanelWidth = (w: number) => Math.max(SIDE_PANEL_MIN, Math.min(sidePanelMax(), Math.round(w)))
export const defaultPanelWidth = () => clampPanelWidth(Math.min(640, window.innerWidth * 0.4))

type Labels = { close: string; resize: string; expand: string; collapse: string }

type Props = {
  id?: string
  open: boolean
  /** Accessible name of the panel (role="complementary"). */
  label: string
  title: ReactNode
  /** Extra header buttons, before the close button. */
  actions?: ReactNode
  children: ReactNode
  onClose: () => void
  labels: Labels
  /** Desktop width in px (controlled, so the page can make room for it). */
  width: number
  onWidthChange: (w: number) => void
  /** Phone bottom sheet: 55vh or full screen (controlled). */
  expanded: boolean
  onExpandedChange: (v: boolean) => void
  /** Where focus goes when Esc closes the panel while focus is inside it. */
  returnFocus?: RefObject<HTMLElement | null>
  className?: string
}

// Non-modal panel: no backdrop, no aria-modal, focus stays where it was — the page behind stays usable
// (unlike Drawer/Modal). Fixed to the right edge on desktop (resizable), a bottom sheet on phones.
export function SidePanel({
  id,
  open,
  label,
  title,
  actions,
  children,
  onClose,
  labels,
  width,
  onWidthChange,
  expanded,
  onExpandedChange,
  returnFocus,
  className,
}: Props) {
  const desktop = useIsDesktop()
  const panel = useRef<HTMLElement>(null)
  const [resizing, setResizing] = useState(false)

  useEffect(() => {
    if (!open) return
    const onKey = (e: globalThis.KeyboardEvent) => {
      if (e.key !== 'Escape' || e.defaultPrevented) return
      // A Modal or Drawer above owns Esc.
      if (document.querySelector('[aria-modal="true"]')) return
      const inside = !!panel.current?.contains(document.activeElement)
      onClose()
      if (inside) returnFocus?.current?.focus()
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [open, onClose, returnFocus])

  if (!open) return null

  function onPointerDown(e: PointerEvent<HTMLDivElement>) {
    e.preventDefault()
    const handle = e.currentTarget
    handle.setPointerCapture(e.pointerId)
    setResizing(true)
    const move = (ev: globalThis.PointerEvent) => onWidthChange(clampPanelWidth(window.innerWidth - ev.clientX))
    const up = () => {
      setResizing(false)
      handle.removeEventListener('pointermove', move)
      handle.removeEventListener('pointerup', up)
      handle.removeEventListener('pointercancel', up)
    }
    handle.addEventListener('pointermove', move)
    handle.addEventListener('pointerup', up)
    handle.addEventListener('pointercancel', up)
  }

  function onHandleKey(e: KeyboardEvent<HTMLDivElement>) {
    if (e.key === 'ArrowLeft') onWidthChange(clampPanelWidth(width + 32))
    else if (e.key === 'ArrowRight') onWidthChange(clampPanelWidth(width - 32))
    else return
    e.preventDefault()
  }

  const iconBtn = 'grid size-9 shrink-0 place-items-center rounded-md text-muted hover:bg-surface-2 hover:text-fg pointer-coarse:size-11'

  return (
    <aside
      ref={panel}
      id={id}
      role="complementary"
      aria-label={label}
      style={desktop ? { width } : undefined}
      className={cn(
        'fixed z-30 flex flex-col border-border bg-surface shadow-xl print:hidden',
        desktop
          ? 'right-0 top-0 h-screen border-l animate-[slide-in_180ms_ease-out]'
          : cn(
              'inset-x-0 bottom-0 animate-[slide-up_180ms_ease-out]',
              expanded ? 'h-dvh' : 'h-[55vh] rounded-t-2xl border-t',
            ),
        className,
      )}
    >
      {desktop && (
        <div
          role="separator"
          aria-orientation="vertical"
          aria-label={labels.resize}
          aria-valuenow={width}
          aria-valuemin={SIDE_PANEL_MIN}
          aria-valuemax={sidePanelMax()}
          tabIndex={0}
          onPointerDown={onPointerDown}
          onKeyDown={onHandleKey}
          className={cn(
            'absolute -left-[3px] top-0 z-10 h-full w-1.5 cursor-col-resize touch-none hover:bg-brand focus-visible:bg-brand focus-visible:outline-none',
            resizing && 'bg-brand',
          )}
        />
      )}
      <header className="flex items-center gap-1 border-b border-border py-2 pl-4 pr-2 pt-[max(0.5rem,env(safe-area-inset-top))] lg:pt-2">
        <h2 className="min-w-0 flex-1 truncate text-sm font-semibold">{title}</h2>
        {actions}
        {!desktop && (
          <button
            type="button"
            className={iconBtn}
            aria-label={expanded ? labels.collapse : labels.expand}
            title={expanded ? labels.collapse : labels.expand}
            onClick={() => onExpandedChange(!expanded)}
          >
            {expanded ? <Minimize2 className="size-4" /> : <Maximize2 className="size-4" />}
          </button>
        )}
        <button type="button" className={iconBtn} aria-label={labels.close} title={labels.close} onClick={onClose}>
          <X className="size-5" />
        </button>
      </header>
      {/* While dragging, the iframe below would swallow pointer events. */}
      <div className={cn('flex min-h-0 flex-1 flex-col', resizing && 'pointer-events-none select-none')}>{children}</div>
    </aside>
  )
}
