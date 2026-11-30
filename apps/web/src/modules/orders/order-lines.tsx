import { useEffect, useRef, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { Plus, Trash2 } from 'lucide-react'
import { cn } from '@/lib/utils'
import { Button } from '@/shared/ui/button'
import { Input, Select } from '@/shared/ui/input'
import { useJobTypes } from '../masters/templates/api'
import type { OrderItem } from './api'
import { formatMoney } from './format'

export type Line = OrderItem & { key: string }

const SPEC = ['size', 'paper', 'colors', 'finishing'] as const

type Props = {
  lines: Line[]
  total: number
  editable: boolean
  onChange: (key: string, patch: Partial<OrderItem>) => void
  onSpec: (key: string, k: keyof OrderItem['spec'], v: string) => void
  onRemove: (key: string) => void
  onAdd: () => void
  /** Key of a just-added line: its description gets focus. */
  focusKey: string | null
}

// One column set for the table header and both rows of each line (≥880px container). The description
// minimum is 160px, not the 240px in the design: the fixed columns + gaps + padding take 712px, so 240px
// would overflow between 880px and 952px.
const COLS = 'grid grid-cols-[32px_minmax(160px,1fr)_96px_72px_112px_148px_120px_36px] items-center gap-2 px-5'

// Line items: a two-row table when the section is wide (≥880px), the stacked cards below that.
// Both are rendered from the same state and switched by a container query, so opening/closing the
// PO viewer flips the layout without losing anything typed.
export function OrderLines({ lines, total, editable, onChange, onSpec, onRemove, onAdd, focusKey }: Props) {
  const { t } = useTranslation()
  const root = useRef<HTMLElement>(null)
  const types = useJobTypes().data ?? []
  // Shops that do not use job types keep the plain layout.
  const withType = types.some((x) => x.is_active) || lines.some((l) => l.job_type_id)

  useEffect(() => {
    if (!focusKey) return
    // Focus the copy that is actually visible (table or card).
    const inputs = root.current?.querySelectorAll<HTMLInputElement>(`[data-line-desc="${focusKey}"]`) ?? []
    Array.from(inputs).find((el) => el.offsetParent !== null)?.focus()
  }, [focusKey])

  const canRemove = editable && lines.length > 1
  const removeBtn = (l: Line) =>
    canRemove ? (
      <button
        type="button"
        aria-label={t('common.delete')}
        className="grid size-8 place-items-center rounded-md text-muted hover:bg-surface-2 hover:text-status-risk pointer-coarse:size-11"
        onClick={() => onRemove(l.key)}
      >
        <Trash2 className="size-4" />
      </button>
    ) : (
      <span />
    )

  const typeSelect = (l: Line, className: string) => (
    <Select aria-label={t('orders.jobType')} className={cn('h-8 text-[13px]', className)} value={l.job_type_id ?? ''} disabled={!editable}
      onChange={(e) => onChange(l.key, { job_type_id: e.target.value || null })}>
      <option value="">{t('orders.jobType')}</option>
      {types.filter((x) => x.is_active || x.id === l.job_type_id).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
    </Select>
  )

  const num = (l: Line, k: 'qty' | 'unit_price', label: string) => (
    <Input
      type="number"
      inputMode="decimal"
      min={0}
      step="any"
      aria-label={label}
      className="tabular h-8 text-right"
      value={l[k] || ''}
      disabled={!editable}
      onChange={(e) => onChange(l.key, { [k]: Number(e.target.value || 0) })}
    />
  )

  return (
    <section ref={root} className="@container rounded-[var(--radius-card)] border border-border bg-surface">
      <header className="flex items-center justify-between border-b border-border px-5 py-3">
        <h2 className="font-semibold">{t('orders.items')}</h2>
        <span className="tabular text-sm text-muted">
          {t('common.total')} <b className="text-fg">{formatMoney(total)}</b>
        </span>
      </header>

      {/* Table (container ≥ 880px) */}
      <div className="hidden @min-[880px]:block">
        <div className={cn(COLS, 'pt-2.5 text-xs text-muted')} aria-hidden>
          <span>{t('orders.lineNo')}</span>
          <span>{t('orders.description')}</span>
          <span className="text-right">{t('orders.qty')}</span>
          <span>{t('orders.uom')}</span>
          <span className="text-right">{t('orders.unitPrice')}</span>
          <span title={t('orders.lineDue')}>{t('orders.lineDueShort')}</span>
          <span className="text-right">{t('common.total')}</span>
          <span />
        </div>
        <div className={cn(COLS, 'border-b border-border pb-2 text-xs text-muted')} aria-hidden>
          <span />
          <span className={cn('col-[2/7] grid gap-2', withType ? 'grid-cols-5' : 'grid-cols-4')}>
            {withType && <span>{t('orders.jobType')}</span>}
            {SPEC.map((k) => <span key={k}>{t(`orders.${k}`)}</span>)}
          </span>
        </div>
        <ol>
          {lines.map((l, i) => (
            <li key={l.key} className={cn('py-2.5', i && 'border-t border-border')}>
              <div className={COLS}>
                <span className="tabular text-sm text-muted">{i + 1}</span>
                <Input
                  data-line-desc={l.key}
                  aria-label={t('orders.description')}
                  className="h-8"
                  value={l.description}
                  disabled={!editable}
                  onChange={(e) => onChange(l.key, { description: e.target.value })}
                />
                {num(l, 'qty', t('orders.qty'))}
                <Input aria-label={t('orders.uom')} className="h-8" value={l.uom} disabled={!editable} onChange={(e) => onChange(l.key, { uom: e.target.value })} />
                {num(l, 'unit_price', t('orders.unitPrice'))}
                <Input
                  type="date"
                  aria-label={t('orders.lineDue')}
                  title={t('orders.lineDue')}
                  className="h-8"
                  value={l.due_date ?? ''}
                  disabled={!editable}
                  onChange={(e) => onChange(l.key, { due_date: e.target.value || null })}
                />
                <span className="tabular text-right text-sm font-medium">{formatMoney(l.qty * l.unit_price)}</span>
                {removeBtn(l)}
              </div>
              <div className={cn(COLS, 'mt-1.5')}>
                <span />
                <div className={cn('col-[2/7] grid gap-2', withType ? 'grid-cols-5' : 'grid-cols-4')}>
                  {withType && typeSelect(l, '')}
                  {SPEC.map((k) => (
                    <Input key={k} aria-label={t(`orders.${k}`)} className="h-8 text-[13px]"
                      value={l.spec[k] ?? ''} disabled={!editable} onChange={(e) => onSpec(l.key, k, e.target.value)} />
                  ))}
                </div>
              </div>
            </li>
          ))}
        </ol>
      </div>

      {/* Cards (container < 880px) — the stacked layout with a label on every field */}
      <ol className="flex flex-col @min-[880px]:hidden">
        {lines.map((l, i) => (
          <li key={l.key} className={cn('grid gap-2 px-5 py-4 @min-[640px]:grid-cols-12', i && 'border-t border-border')}>
            <div className="tabular flex items-start pt-2 text-sm font-semibold text-muted @min-[640px]:col-span-1">{i + 1}</div>
            <Input
              data-line-desc={l.key}
              aria-label={t('orders.description')}
              placeholder={t('orders.description')}
              className="@min-[640px]:col-span-11"
              value={l.description}
              disabled={!editable}
              onChange={(e) => onChange(l.key, { description: e.target.value })}
            />
            <div className={cn('grid grid-cols-2 gap-2 @min-[640px]:col-span-11 @min-[640px]:col-start-2', withType ? '@min-[640px]:grid-cols-5' : '@min-[640px]:grid-cols-4')}>
              {withType && typeSelect(l, 'col-span-2 @min-[640px]:col-span-1')}
              {SPEC.map((k) => (
                <Input key={k} aria-label={t(`orders.${k}`)} placeholder={t(`orders.${k}`)} className="h-8 text-[13px]"
                  value={l.spec[k] ?? ''} disabled={!editable} onChange={(e) => onSpec(l.key, k, e.target.value)} />
              ))}
            </div>
            <div className="grid grid-cols-2 gap-2 @min-[640px]:col-span-11 @min-[640px]:col-start-2 @min-[640px]:grid-cols-[1fr_0.7fr_1fr_1.2fr_auto] @min-[640px]:items-end">
              <MiniField label={t('orders.qty')}>{num(l, 'qty', t('orders.qty'))}</MiniField>
              <MiniField label={t('orders.uom')}>
                <Input className="h-8" value={l.uom} disabled={!editable} onChange={(e) => onChange(l.key, { uom: e.target.value })} />
              </MiniField>
              <MiniField label={t('orders.unitPrice')}>{num(l, 'unit_price', t('orders.unitPrice'))}</MiniField>
              <MiniField label={t('orders.lineDue')}>
                <Input type="date" className="h-8" value={l.due_date ?? ''} disabled={!editable} onChange={(e) => onChange(l.key, { due_date: e.target.value || null })} />
              </MiniField>
              <div className="col-span-2 flex h-8 items-center justify-end gap-2 @min-[640px]:col-span-1">
                <span className="tabular text-sm font-medium">{formatMoney(l.qty * l.unit_price)}</span>
                {removeBtn(l)}
              </div>
            </div>
          </li>
        ))}
      </ol>

      <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2 border-t border-border px-5 py-3">
        {editable ? (
          <Button variant="ghost" size="sm" onClick={onAdd}>
            <Plus className="size-4" aria-hidden />
            {t('orders.addLine')}
          </Button>
        ) : (
          <span />
        )}
        <p className="hidden text-xs text-muted @min-[880px]:block">{t('orders.lineDueNote')}</p>
      </div>
    </section>
  )
}

function MiniField({ label, children }: { label: string; children: ReactNode }) {
  return (
    <label className="flex flex-col gap-1">
      <span className="text-[11px] text-muted">{label}</span>
      {children}
    </label>
  )
}
