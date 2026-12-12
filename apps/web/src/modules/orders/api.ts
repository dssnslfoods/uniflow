import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { db, rpc, supabase } from '@/lib/supabase'
import { useAuth } from '@/app/auth'
import { useTenantKey } from '@/shared/data'

export type SoStatus = 'draft' | 'confirmed' | 'in_progress' | 'delivered' | 'closed' | 'cancelled'

export type ItemSpec = { size?: string; paper?: string; colors?: string; finishing?: string }

export type OrderItem = {
  id?: string
  line_no: number
  description: string
  spec: ItemSpec
  qty: number
  uom: string
  unit_price: number
  due_date: string | null
  note: string | null
  job_type_id: string | null
}

export type OrderHeader = {
  customer_id: string
  customer_po_no: string
  po_date: string
  due_date: string | null
  delivery_info: { address?: string }
  note: string | null
}

export type Order = OrderHeader & {
  id: string
  doc_no: string
  status: SoStatus
  po_file_path: string | null
  /** Original name of the uploaded file; null on POs saved before it was stored. */
  po_file_name: string | null
  confirmed_at: string | null
  items: OrderItem[]
}

export type OrderRow = {
  id: string
  doc_no: string
  customer_po_no: string
  po_date: string
  due_date: string | null
  status: SoStatus
  customer: { name: string } | null
  items: { qty: number; unit_price: number }[]
}

type ItemPrice = { id: string; sales_order_id: string; qty: number; unit_price: number }

const PO_BUCKET = 'po-files'

export function useOrders() {
  const key = useTenantKey('sales_orders')
  return useQuery({
    queryKey: key,
    queryFn: async () => {
      const { data, error } = await db()
        .from('sales_orders')
        .select('id, doc_no, customer_po_no, po_date, due_date, status, customer:customers(name)')
        .order('created_at', { ascending: false })
      if (error) throw error
      const { data: prices, error: priceError } = await db().from('sales_order_item_prices_v').select('sales_order_id, qty, unit_price')
      if (priceError) throw priceError
      const byOrder = new Map<string, OrderRow['items']>()
      ;(prices as ItemPrice[]).forEach((p) => byOrder.set(p.sales_order_id, [...(byOrder.get(p.sales_order_id) ?? []), p]))
      return (data as unknown as Omit<OrderRow, 'items'>[]).map((o) => ({ ...o, items: byOrder.get(o.id) ?? [] }))
    },
  })
}

export function useOrder(id: string | null) {
  const key = useTenantKey('sales_orders', id)
  return useQuery({
    queryKey: key,
    enabled: !!id,
    queryFn: async () => {
      const { data, error } = await db()
        .from('sales_orders')
        .select(
          'id, doc_no, status, customer_id, customer_po_no, po_date, due_date, delivery_info, note, confirmed_at, ' +
            'items:sales_order_items(id, line_no, description, spec, qty, uom, due_date, note, job_type_id)',
        )
        .eq('id', id!)
        .order('line_no', { referencedTable: 'sales_order_items' })
        .single()
      if (error) throw error
      const { data: prices, error: priceError } = await db().from('sales_order_item_prices_v').select('id, unit_price').eq('sales_order_id', id!)
      if (priceError) throw priceError
      // Like prices, the PO file is not for Staff (D-25): the view returns no row for them.
      const { data: poFile, error: fileError } = await db().from('sales_order_files_v').select('po_file_path, po_file_name').eq('id', id!).maybeSingle()
      if (fileError) throw fileError
      const priceOf = new Map((prices as Pick<ItemPrice, 'id' | 'unit_price'>[]).map((p) => [p.id, p.unit_price]))
      const order = data as unknown as Omit<Order, 'po_file_path' | 'po_file_name'>
      const { po_file_path = null, po_file_name = null } = (poFile ?? {}) as Partial<Pick<Order, 'po_file_path' | 'po_file_name'>>
      return { ...order, po_file_path, po_file_name, items: order.items.map((i) => ({ ...i, unit_price: priceOf.get(i.id!) ?? 0 })) }
    },
  })
}

export function usePoFileUrl(path: string | null | undefined) {
  return useQuery({
    queryKey: ['po-file-url', path],
    enabled: !!path,
    staleTime: 50 * 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.storage.from(PO_BUCKET).createSignedUrl(path!, 60 * 60)
      if (error) throw error
      return data.signedUrl
    },
  })
}

type SaveInput = {
  id?: string
  header: OrderHeader
  items: OrderItem[]
  file: File | null
  /** Clear the saved PO file (drafts only); ignored when a new file is given. */
  removeFile?: boolean
  onCreated?: (id: string) => void
}

const MIME_EXT: Record<string, string> = { 'application/pdf': 'pdf', 'image/png': 'png', 'image/jpeg': 'jpg', 'image/webp': 'webp' }

// Storage keys must be ASCII: take the extension from the MIME type, then from an ASCII file suffix.
function fileExtension(file: File): string {
  const suffix = file.name.includes('.') ? file.name.split('.').pop()!.toLowerCase() : ''
  return MIME_EXT[file.type] ?? (/^[a-z0-9]{1,8}$/.test(suffix) ? suffix : 'pdf')
}

// Draft save: header → optional PO file → items (replaced; drafts have no downstream links yet).
export function useSaveOrder() {
  const listKey = useTenantKey('sales_orders')
  const qc = useQueryClient()
  const { claims } = useAuth()
  return useMutation({
    mutationFn: async ({ id, header, items, file, removeFile, onCreated }: SaveInput) => {
      const values = removeFile && !file ? { ...header, po_file_path: null, po_file_name: null } : header
      const { data, error } = await (id
        ? db().from('sales_orders').update(values).eq('id', id).select('id').single()
        : db().from('sales_orders').insert(header).select('id').single())
      if (error) throw error
      const orderId = (data as { id: string }).id
      // The header now exists: a retry after any later failure must update it, not insert a duplicate.
      if (!id) onCreated?.(orderId)

      if (file) {
        const ext = fileExtension(file)
        // Storage keys must be ASCII; the tenant folder is enforced by storage RLS.
        const path = `${claims?.tenant_id}/${orderId}/po-${Date.now()}.${ext}`
        const { error: upError } = await supabase.storage.from(PO_BUCKET).upload(path, file, { contentType: file.type })
        if (upError) throw upError
        const { error: pathError } = await db().from('sales_orders').update({ po_file_path: path, po_file_name: file.name.slice(0, 255) }).eq('id', orderId)
        if (pathError) throw pathError
      }

      // One transaction: a refused line no longer leaves the PO with no lines (line_no follows array order).
      const { error: itemsError } = await rpc().rpc('replace_order_items', {
        p_order: orderId,
        p_items: items.map(({ id: _id, line_no: _no, ...item }) => item),
      })
      if (itemsError) throw itemsError
      return orderId
    },
    // Returned so mutateAsync resolves after the order is refetched: the saved file replaces the local one without a gap.
    onSettled: (orderId) =>
      Promise.all([
        qc.invalidateQueries({ queryKey: listKey }),
        orderId ? qc.invalidateQueries({ queryKey: [...listKey, orderId] }) : null,
      ]),
  })
}

function useOrderCommand(fn: 'confirm_sales_order' | 'reopen_sales_order' | 'cancel_sales_order') {
  const listKey = useTenantKey('sales_orders')
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async ({ id, reason }: { id: string; reason?: string }) => {
      const args = fn === 'cancel_sales_order' ? { p_order: id, p_reason: reason ?? '' } : { p_order: id }
      const { error } = await rpc().rpc(fn, args)
      if (error) throw error
    },
    onSettled: () => qc.invalidateQueries({ queryKey: listKey }),
  })
}

export const useConfirmOrder = () => useOrderCommand('confirm_sales_order')
export const useReopenOrder = () => useOrderCommand('reopen_sales_order')
export const useCancelOrder = () => useOrderCommand('cancel_sales_order')

export const orderTotal = (items: { qty: number; unit_price: number }[]) =>
  items.reduce((sum, i) => sum + Number(i.qty) * Number(i.unit_price), 0)

// ---- PO comment thread (design: docs/design/po-comments-design.md §5) ----

export type OrderComment = {
  id: string
  body: string | null // null = deleted
  author_id: string | null
  author_name: string | null // null = the author's account was removed
  created_at: string
  deleted_at: string | null
  can_delete: boolean
}

export const COMMENT_MAX = 2000

// Oldest first. No realtime in v1: refetch on window focus and every 30 s while the PO is open.
export function useOrderComments(orderId: string | null) {
  const key = useTenantKey('order-comments', orderId)
  return useQuery({
    queryKey: key,
    enabled: !!orderId,
    refetchOnWindowFocus: true,
    refetchInterval: 30_000,
    queryFn: async () => {
      const { data, error } = await rpc().rpc('list_order_comments', { p_order: orderId! })
      if (error) throw error
      return (data ?? []) as OrderComment[]
    },
  })
}

export function useAddOrderComment() {
  const qc = useQueryClient()
  const base = useTenantKey('order-comments')
  return useMutation({
    mutationFn: async ({ orderId, body }: { orderId: string; body: string }) => {
      const { data, error } = await rpc().rpc('add_order_comment', { p_order: orderId, p_body: body })
      if (error) throw error
      return data as string
    },
    onSettled: (_id, _err, { orderId }) => qc.invalidateQueries({ queryKey: [...base, orderId] }),
  })
}

export function useDeleteOrderComment() {
  const qc = useQueryClient()
  const base = useTenantKey('order-comments')
  return useMutation({
    mutationFn: async ({ commentId }: { orderId: string; commentId: string }) => {
      const { error } = await rpc().rpc('delete_order_comment', { p_comment: commentId })
      if (error) throw error
    },
    onSettled: (_v, _err, { orderId }) => qc.invalidateQueries({ queryKey: [...base, orderId] }),
  })
}
