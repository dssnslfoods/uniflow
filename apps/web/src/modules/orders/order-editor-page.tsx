import { useEffect, useId, useMemo, useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import { Link, useNavigate } from '@tanstack/react-router'
import { ArrowLeft, FileUp, Lock, Workflow } from 'lucide-react'
import { useAuth } from '@/app/auth'
import { errorMessage } from '@/lib/errors'
import { localDate } from '@/shared/locale'
import { Button } from '@/shared/ui/button'
import { Field, Input, Select, Textarea } from '@/shared/ui/input'
import { ErrorNote, ListSkeleton } from '@/shared/ui/page'
import { useToast } from '@/shared/ui/toast'
import { defaultAddress, useCustomers } from '../masters/customers/api'
import { useJobTypes } from '../masters/templates/api'
import {
  orderTotal,
  useCancelOrder,
  useConfirmOrder,
  useOrder,
  usePoFileUrl,
  useReopenOrder,
  useSaveOrder,
  type Order,
  type OrderHeader,
  type OrderItem,
} from './api'
import { formatMoney } from './format'
import { OrderComments } from './order-comments'
import { OrderLines, type Line } from './order-lines'
import { PO_FILE_TYPES, PoFileField } from './po-file-field'
import { PoFileViewer, usePoViewer } from './po-file-viewer'
import { SoStatusPill } from './so-status'

const MAX_FILE = 20 * 1024 * 1024
const ADDRESS_MAX = 1000   // as sales_orders_address_length
const today = localDate
// Horizontal padding of <main> at lg (lg:px-8): the viewer sits over it, so the page gives up that much less.
const MAIN_PAD = 32

const newKey = () => Math.random().toString(36).slice(2)
const blankLine = (): Line => ({
  key: newKey(),
  line_no: 0,
  description: '',
  spec: {},
  qty: 0,
  uom: 'ชิ้น',
  unit_price: 0,
  due_date: null,
  note: null,
  job_type_id: null,
})

// Saved POs without po_file_name (before it was stored): show the last part of the storage path.
const fileNameOf = (order: Order) => order.po_file_name || order.po_file_path?.split('/').pop() || ''

export function NewOrderPage() {
  // Whether lines have a job type column is known before they are drawn, so nothing jumps.
  if (useJobTypes().isLoading) return <ListSkeleton />
  return <OrderEditor order={null} />
}

export function OrderEditorPage({ orderId }: { orderId: string }) {
  const order = useOrder(orderId)
  const types = useJobTypes()
  if (order.isLoading || types.isLoading) return <ListSkeleton />
  if (order.error) return <ErrorNote>{errorMessage(order.error)}</ErrorNote>
  return <OrderEditor key={`${order.data!.id}-${order.data!.status}`} order={order.data!} />
}

function OrderEditor({ order }: { order: Order | null }) {
  const { t } = useTranslation()
  const { hasRole } = useAuth()
  const toast = useToast()
  const navigate = useNavigate()
  const customers = useCustomers()
  const save = useSaveOrder()
  const confirm = useConfirmOrder()
  const reopen = useReopenOrder()
  const cancel = useCancelOrder()

  const editable = (!order || order.status === 'draft') && hasRole('admin', 'manager', 'supervisor')
  const canManage = hasRole('admin', 'manager')

  const [header, setHeader] = useState<OrderHeader>(() => ({
    customer_id: order?.customer_id ?? '',
    customer_po_no: order?.customer_po_no ?? '',
    po_date: order?.po_date ?? today(),
    due_date: order?.due_date ?? null,
    delivery_info: order?.delivery_info ?? {},
    note: order?.note ?? null,
  }))
  const [lines, setLines] = useState<Line[]>(() =>
    order?.items.length ? order.items.map((i) => ({ ...i, key: newKey() })) : [blankLine()],
  )
  const [focusKey, setFocusKey] = useState<string | null>(null)
  const savedId = useRef(order?.id)

  // ---- PO file: a local one waiting for Save, or the saved one (which a draft may remove on Save) ----
  const [file, setFile] = useState<File | null>(null)
  const [fileRemoved, setFileRemoved] = useState(false)
  const [fileError, setFileError] = useState<string | null>(null)
  const savedPath = !fileRemoved && order?.po_file_path ? order.po_file_path : null
  const remote = usePoFileUrl(file ? null : savedPath)
  const localUrl = useMemo(() => (file ? URL.createObjectURL(file) : null), [file])
  useEffect(() => () => { if (localUrl) URL.revokeObjectURL(localUrl) }, [localUrl])
  const fileName = file ? file.name : savedPath && order ? fileNameOf(order) : null
  const fileUrl = localUrl ?? remote.data ?? null
  const isImage = file ? file.type.startsWith('image/') : /\.(png|jpe?g)$/i.test(savedPath ?? '')
  const viewer = usePoViewer(!!fileName)
  const viewerId = useId()
  const chip = useRef<HTMLDivElement>(null)

  const set = <K extends keyof OrderHeader>(k: K, v: OrderHeader[K]) => setHeader((h) => ({ ...h, [k]: v }))
  const setLine = (key: string, patch: Partial<OrderItem>) =>
    setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...patch } : l)))
  const setSpec = (key: string, k: keyof OrderItem['spec'], v: string) =>
    setLines((ls) => ls.map((l) => (l.key === key ? { ...l, spec: { ...l.spec, [k]: v } } : l)))
  function addLine() {
    const line = blankLine()
    setLines((ls) => [...ls, line])
    setFocusKey(line.key)
  }

  // Prefill the delivery address from the customer when it is still empty.
  function pickCustomer(id: string) {
    set('customer_id', id)
    const c = customers.data?.find((x) => x.id === id)
    if (c && !header.delivery_info.address) set('delivery_info', { ...header.delivery_info, address: defaultAddress(c) })
  }

  function acceptFile(f: File | undefined) {
    if (!f) return
    if (!PO_FILE_TYPES.includes(f.type) || f.size > MAX_FILE) return setFileError(t('orders.fileHint'))
    setFileError(null)
    setFile(f)
    setFileRemoved(false)
    // Desktop: read the PO while keying it in. Phones keep the form in view.
    if (viewer.desktop) viewer.setOpen(true)
  }

  function removeFile() {
    setFileError(null)
    // A pending local file: discard only it, so the saved file (if any) comes back.
    if (file) return setFile(null)
    setFileRemoved(true)
  }

  // Drop a file anywhere on the page (not just a drop zone).
  const [dragging, setDragging] = useState(false)
  const acceptRef = useRef(acceptFile)
  acceptRef.current = acceptFile
  useEffect(() => {
    if (!editable) return
    let depth = 0
    const hasFiles = (e: DragEvent) => !!e.dataTransfer?.types.includes('Files')
    const enter = (e: DragEvent) => {
      if (!hasFiles(e)) return
      depth++
      setDragging(true)
    }
    const over = (e: DragEvent) => {
      if (!hasFiles(e)) return
      e.preventDefault()
      if (e.dataTransfer) e.dataTransfer.dropEffect = 'copy'
    }
    const leave = (e: DragEvent) => {
      if (!hasFiles(e)) return
      depth = Math.max(0, depth - 1)
      if (!depth) setDragging(false)
    }
    const drop = (e: DragEvent) => {
      if (!hasFiles(e)) return
      e.preventDefault()
      depth = 0
      setDragging(false)
      acceptRef.current(e.dataTransfer?.files[0])
    }
    window.addEventListener('dragenter', enter)
    window.addEventListener('dragover', over)
    window.addEventListener('dragleave', leave)
    window.addEventListener('drop', drop)
    return () => {
      window.removeEventListener('dragenter', enter)
      window.removeEventListener('dragover', over)
      window.removeEventListener('dragleave', leave)
      window.removeEventListener('drop', drop)
    }
  }, [editable])

  const filled = lines.filter((l) => l.description.trim() || l.qty > 0)
  const total = orderTotal(filled)
  const busy = save.isPending || confirm.isPending

  async function persist(): Promise<string> {
    return save.mutateAsync({
      id: savedId.current,
      onCreated: (id) => { savedId.current = id },
      header: { ...header, customer_po_no: header.customer_po_no.trim(), note: header.note?.trim() || null },
      items: filled.map(({ key: _key, ...item }) => item),
      file,
      removeFile: fileRemoved && !!order?.po_file_path,
    })
  }

  async function onSaveDraft() {
    try {
      const id = await persist()
      setFile(null)
      setFileRemoved(false)
      toast({ tone: 'success', message: t('common.saved') })
      if (!order) navigate({ to: '/orders/$orderId', params: { orderId: id } })
    } catch {
      // shown inline from save.error
    }
  }

  async function onConfirm() {
    try {
      const id = await persist()
      await confirm.mutateAsync({ id })
      toast({ tone: 'success', message: t('orders.confirmed') })
      navigate({ to: '/orders/$orderId/plan', params: { orderId: id } })
    } catch {
      // shown inline
    }
  }

  function onCancelOrder() {
    const reason = window.prompt(t('orders.cancelReason'))
    if (reason === null || !order) return
    cancel.mutate({ id: order.id, reason }, { onError: (err) => toast({ tone: 'error', message: errorMessage(err) }) })
  }

  const error = save.error ?? confirm.error
  const sheetOpen = viewer.open && !viewer.desktop
  // Push, don't cover: the page makes room for the viewer (desktop: on the right; phones: below).
  const pushStyle = viewer.open
    ? viewer.desktop
      ? { marginRight: Math.max(0, viewer.width - MAIN_PAD) }
      : viewer.expanded
        ? undefined
        : { paddingBottom: '55vh' }
    : undefined

  return (
    <div className="transition-[margin] duration-180 ease-out" style={pushStyle}>
      <div className="mb-4 flex flex-wrap items-center gap-3">
        <Link to="/orders" className="rounded-lg p-1.5 text-muted hover:bg-surface-2 hover:text-fg pointer-coarse:p-3" aria-label={t('common.back')}>
          <ArrowLeft className="size-5" />
        </Link>
        <h1 className="text-xl font-semibold">{order ? order.doc_no : t('orders.newTitle')}</h1>
        {order && <SoStatusPill status={order.status} />}
        <div className="ml-auto flex flex-wrap gap-2">
          {order && (order.status === 'confirmed' || order.status === 'in_progress') && (
            <Link to="/orders/$orderId/plan" params={{ orderId: order.id }}>
              <Button>
                <Workflow className="size-4" aria-hidden />
                {t('plan.open')}
              </Button>
            </Link>
          )}
          {order?.status === 'confirmed' && canManage && (
            <>
              <Button variant="secondary" onClick={() => reopen.mutate({ id: order.id }, { onError: (err) => toast({ tone: 'error', message: errorMessage(err) }) })} loading={reopen.isPending}>
                {t('orders.reopen')}
              </Button>
              <Button variant="ghost" onClick={onCancelOrder}>{t('orders.cancelOrder')}</Button>
            </>
          )}
          {order?.status === 'draft' && canManage && (
            <Button variant="ghost" onClick={onCancelOrder}>{t('orders.cancelOrder')}</Button>
          )}
        </div>
      </div>

      <div className="flex flex-col gap-4">
        {order && order.status !== 'draft' && (
          <p className="flex items-center gap-2 rounded-lg bg-surface-2 px-3 py-2 text-sm text-muted">
            <Lock className="size-4" aria-hidden />
            {order.status === 'cancelled' ? t('orders.readOnlyCancelled') : t('orders.readOnly')}
          </p>
        )}

        <section className="@container rounded-[var(--radius-card)] border border-border bg-surface p-5">
          <div className="grid grid-cols-1 items-start gap-4 @min-[480px]:grid-cols-2 @min-[720px]:grid-cols-4">
            <PoFileField
              ref={chip}
              name={fileName}
              size={file?.size}
              isImage={isImage}
              thumbUrl={isImage ? fileUrl : null}
              pending={!!file}
              uploading={!!file && save.isPending}
              editable={editable}
              error={fileError}
              viewerOpen={viewer.open}
              viewerId={viewerId}
              onToggleViewer={() => viewer.setOpen(!viewer.open)}
              onFile={acceptFile}
              onRemove={removeFile}
            />
            <Field label={t('orders.customer')} className="@min-[480px]:col-span-2">
              {(id) => (
                <Select id={id} value={header.customer_id} onChange={(e) => pickCustomer(e.target.value)} disabled={!editable} required>
                  <option value="" disabled>{t('orders.selectCustomer')}</option>
                  {(customers.data ?? []).map((c) => <option key={c.id} value={c.id}>{c.name} ({c.code})</option>)}
                </Select>
              )}
            </Field>
            <Field label={t('orders.poNo')}>
              {(id) => <Input id={id} value={header.customer_po_no} onChange={(e) => set('customer_po_no', e.target.value)} disabled={!editable} required />}
            </Field>
            {/* The two dates stay side by side on narrow screens; at 4 columns they become plain grid cells. */}
            <div className="grid grid-cols-2 items-start gap-4 @min-[480px]:col-span-2 @min-[720px]:contents">
              <Field label={t('orders.poDate')}>
                {(id) => <Input id={id} type="date" value={header.po_date} onChange={(e) => set('po_date', e.target.value)} disabled={!editable} required />}
              </Field>
              <Field label={t('orders.dueDate')}>
                {(id) => <Input id={id} type="date" value={header.due_date ?? ''} onChange={(e) => set('due_date', e.target.value || null)} disabled={!editable} />}
              </Field>
            </div>
            <Field label={t('orders.deliveryAddress')} className="@min-[480px]:col-span-2">
              {(id) => (
                <Textarea id={id} rows={2} className="min-h-0" maxLength={ADDRESS_MAX} value={header.delivery_info.address ?? ''} disabled={!editable}
                  onChange={(e) => set('delivery_info', { ...header.delivery_info, address: e.target.value })} />
              )}
            </Field>
            <Field label={t('orders.note')} className="@min-[480px]:col-span-2 @min-[720px]:col-span-4">
              {(id) => <Input id={id} value={header.note ?? ''} onChange={(e) => set('note', e.target.value)} disabled={!editable} />}
            </Field>
          </div>
        </section>

        <OrderLines
          lines={lines}
          total={total}
          editable={editable}
          onChange={setLine}
          onSpec={setSpec}
          onRemove={(key) => setLines((ls) => ls.filter((x) => x.key !== key))}
          onAdd={addLine}
          focusKey={focusKey}
        />

        <OrderComments orderId={order?.id ?? null} />

        {error && <ErrorNote>{errorMessage(error)}</ErrorNote>}

        {editable && !(sheetOpen && viewer.expanded) && (
          <div
            className="sticky bottom-0 z-10 -mx-1 flex flex-wrap items-center justify-end gap-2 border-t border-border bg-bg/90 px-1 py-3 backdrop-blur"
            // Phones: ride above the 55vh sheet instead of under it.
            style={sheetOpen ? { bottom: '55vh' } : undefined}
          >
            <span className="tabular mr-auto text-sm text-muted">
              <span className="hidden sm:inline">{t('orders.lineCount', { count: filled.length })} · </span>
              {t('common.total')} <b className="text-fg">{formatMoney(total)}</b>
            </span>
            <Button variant="secondary" onClick={onSaveDraft} loading={save.isPending && !confirm.isPending} disabled={busy || !header.customer_id || !header.customer_po_no.trim()}>
              {t('orders.saveDraft')}
            </Button>
            <Button onClick={onConfirm} loading={confirm.isPending} disabled={busy || !header.customer_id || !header.customer_po_no.trim() || filled.length === 0}>
              {t('orders.confirm')}
            </Button>
          </div>
        )}
      </div>

      {fileName && (
        <PoFileViewer
          id={viewerId}
          viewer={viewer}
          name={fileName}
          url={fileUrl}
          isImage={isImage}
          loading={!file && remote.isLoading}
          error={!file && !!remote.error}
          onRetry={() => remote.refetch()}
          returnFocus={chip}
        />
      )}

      {dragging && (
        <div className="pointer-events-none fixed inset-0 z-20 grid place-items-center border-2 border-dashed border-brand bg-brand/5 print:hidden" aria-hidden>
          <span className="flex items-center gap-2 rounded-xl bg-surface px-4 py-3 text-base font-semibold text-brand shadow-lg">
            <FileUp className="size-5" />
            {t('orders.dropToAttach')}
          </span>
        </div>
      )}
    </div>
  )
}
