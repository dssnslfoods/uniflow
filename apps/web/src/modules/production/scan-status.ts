import type { JobStatus, StepStatus } from './api'

// What a scanned QR tells the operator (design §8: Shop Floor via job-ticket QR).
// Mirrors app.refresh_readiness: a step can start once every earlier seq is done or skipped
// and the job is in production. Parallel steps share a seq, so they never block each other.

export type ScanStep = {
  id: string
  seq: number
  process_id: string
  machine_id: string | null
  status: StepStatus
  actual_end: string | null
  good_qty: number
  waste_qty: number
}

export type ScanJob = { id: string; job_no: string; status: JobStatus; steps: ScanStep[] }

export type ScanState =
  | { kind: 'notFound' }
  | { kind: 'done'; step: ScanStep }
  | { kind: 'closed'; step: ScanStep }
  | { kind: 'hold'; step: ScanStep; jobStatus: JobStatus }
  | { kind: 'running'; step: ScanStep }
  | { kind: 'paused'; step: ScanStep }
  | { kind: 'waiting'; step: ScanStep; blockers: ScanStep[] }
  | { kind: 'down'; step: ScanStep }
  | { kind: 'busy'; step: ScanStep; busyStepId: string }
  | { kind: 'ready'; step: ScanStep }

export function scanState(
  job: ScanJob | null | undefined,
  stepId: string,
  machine: { busyStepId?: string | null; down?: boolean } = {},
): ScanState {
  const step = job?.steps.find((s) => s.id === stepId)
  if (!job || !step) return { kind: 'notFound' }
  if (step.status === 'done') return { kind: 'done', step }
  if (step.status === 'skipped' || step.status === 'failed') return { kind: 'closed', step }
  if (job.status !== 'in_production') return { kind: 'hold', step, jobStatus: job.status }
  if (step.status === 'in_progress') return { kind: 'running', step }
  if (step.status === 'paused') return { kind: 'paused', step }
  const blockers = job.steps
    .filter((s) => s.seq < step.seq && s.status !== 'done' && s.status !== 'skipped')
    .sort((a, b) => a.seq - b.seq)
  if (step.status === 'pending' || blockers.length > 0) return { kind: 'waiting', step, blockers }
  if (machine.down) return { kind: 'down', step }
  if (machine.busyStepId && machine.busyStepId !== step.id) return { kind: 'busy', step, busyStepId: machine.busyStepId }
  return { kind: 'ready', step }
}
