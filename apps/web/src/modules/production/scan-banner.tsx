import type { ReactNode } from 'react'
import { useQuery } from '@tanstack/react-query'
import { useTranslation } from 'react-i18next'
import { CheckCircle2, CircleSlash, Clock, Hand, OctagonAlert, Pause, Play, X } from 'lucide-react'
import { db } from '@/lib/supabase'
import { appLocale } from '@/shared/locale'
import { cn } from '@/lib/utils'
import { useTenantKey } from '@/shared/data'
import { formatDate } from '../orders/format'
import { useProfileNames } from './api'
import { scanState, type ScanJob, type ScanStep } from './scan-status'

// The scanned step with its job's other steps, plus who recorded it as done.
function useScannedStep(stepId: string) {
  const key = useTenantKey('scan', stepId)
  return useQuery({
    queryKey: key,
    refetchInterval: 30_000,
    queryFn: async () => {
      const ref = await db().from('job_steps').select('job_id').eq('id', stepId).maybeSingle()
      if (ref.error || !ref.data) return { job: null, doneBy: null }
      const jobId = (ref.data as { job_id: string }).job_id
      const [job, log] = await Promise.all([
        db()
          .from('jobs')
          .select('id, job_no, status, steps:job_steps(id, seq, process_id, machine_id, status, actual_end, good_qty, waste_qty)')
          .eq('id', jobId)
          .single(),
        db()
          .from('job_activity_logs')
          .select('actor_id')
          .eq('job_id', jobId)
          .eq('action', 'step_complete')
          .eq('detail->>step_id', stepId)
          .order('created_at', { ascending: false })
          .limit(1)
          .maybeSingle(),
      ])
      if (job.error) throw job.error
      return { job: job.data as unknown as ScanJob, doneBy: (log.data as { actor_id: string | null } | null)?.actor_id ?? null }
    },
  })
}

const tones = {
  go: 'border-status-done bg-status-done/10 text-status-done',
  wait: 'border-status-paused bg-status-paused/10 text-status-paused',
  stop: 'border-status-risk bg-status-risk/10 text-status-risk',
  info: 'border-border bg-surface-2 text-muted',
  run: 'border-status-progress bg-status-progress/10 text-status-progress',
} as const

function timeOf(iso: string | null) {
  if (!iso) return '—'
  const d = new Date(iso)
  return `${formatDate(iso)} ${d.toLocaleTimeString(appLocale(), { hour: '2-digit', minute: '2-digit' })}`
}

// Shown at the top of the shop floor after scanning a job-ticket QR: can I do this step now, and if not, why.
export function ScanBanner({
  stepId,
  busyStepId,
  down,
  processName,
  machineName,
  onDismiss,
}: {
  stepId: string
  busyStepId?: string | null
  down?: boolean
  processName: Map<string, string>
  machineName: Map<string, string>
  onDismiss: () => void
}) {
  const { t } = useTranslation()
  const q = useScannedStep(stepId)
  const names = useProfileNames(q.data?.doneBy ? [q.data.doneBy] : [])
  if (q.isLoading) return null

  const state = scanState(q.data?.job, stepId, { busyStepId, down })
  const label = (s: ScanStep) =>
    `${t('board.stage', { n: s.seq })} ${processName.get(s.process_id) ?? ''}${s.machine_id ? ` (${machineName.get(s.machine_id) ?? ''})` : ''}`
  const statusText = (s: ScanStep) => t(`floor.scan.status.${s.status}`, { defaultValue: s.status })

  let tone: keyof typeof tones
  let Icon = Play
  let title: string
  let detail: ReactNode = null

  switch (state.kind) {
    case 'notFound':
      tone = 'stop'; Icon = CircleSlash; title = t('floor.scan.notFound'); detail = t('floor.scan.notFoundHint')
      break
    case 'ready':
      tone = 'go'; title = t('floor.scan.ready'); detail = t('floor.scan.readyHint')
      break
    case 'running':
      tone = 'run'; title = t('floor.scan.running'); detail = t('floor.scan.runningHint')
      break
    case 'paused':
      tone = 'wait'; Icon = Pause; title = t('floor.scan.paused'); detail = t('floor.scan.pausedHint')
      break
    case 'waiting':
      tone = 'wait'; Icon = Hand; title = t('floor.scan.waiting')
      detail = state.blockers.length > 0 ? (
        <ul className="mt-1 space-y-0.5">
          {state.blockers.map((b) => (
            <li key={b.id}>• {label(b)} — <b>{statusText(b)}</b></li>
          ))}
        </ul>
      ) : t('floor.scan.waitingNoBlocker')
      break
    case 'busy':
      tone = 'wait'; Icon = Clock; title = t('floor.scan.busy'); detail = t('floor.scan.busyHint')
      break
    case 'down':
      tone = 'stop'; Icon = OctagonAlert; title = t('floor.scan.down'); detail = t('floor.scan.downHint')
      break
    case 'hold':
      tone = 'stop'; Icon = OctagonAlert; title = t('floor.scan.hold')
      detail = t('floor.scan.holdHint', { status: t(`floor.scan.job.${state.jobStatus}`, { defaultValue: state.jobStatus }) })
      break
    case 'closed':
      tone = 'info'; Icon = CircleSlash; title = t('floor.scan.closed'); detail = t('floor.scan.closedHint')
      break
    case 'done':
      tone = 'info'; Icon = CheckCircle2; title = t('floor.scan.done')
      detail = t('floor.scan.doneHint', {
        at: timeOf(state.step.actual_end),
        by: (q.data?.doneBy && names.data?.get(q.data.doneBy)) || '—',
        good: Number(state.step.good_qty).toLocaleString(),
        waste: Number(state.step.waste_qty).toLocaleString(),
      })
      break
  }

  const step = 'step' in state ? state.step : null
  return (
    <section role="status" aria-live="polite" className={cn('relative rounded-2xl border-2 p-4 pr-12', tones[tone])}>
      <button onClick={onDismiss} aria-label={t('floor.scan.dismiss')} className="absolute right-3 top-3 rounded p-1 hover:bg-black/5">
        <X className="size-5" aria-hidden />
      </button>
      <p className="text-xs font-semibold uppercase tracking-wide">{t('floor.scan.scanned')}</p>
      {step && q.data?.job && (
        <p className="mt-0.5 text-sm text-fg">{q.data.job.job_no} · {label(step)}</p>
      )}
      <p className="mt-2 flex items-center gap-2 text-xl font-bold">
        <Icon className="size-6 shrink-0" aria-hidden />
        {title}
      </p>
      {detail && <div className="mt-1 text-sm text-fg">{detail}</div>}
    </section>
  )
}
