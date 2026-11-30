import { useState, type FormEvent } from 'react'
import { useTranslation } from 'react-i18next'
import { Plus } from 'lucide-react'
import { errorMessage } from '@/lib/errors'
import { cn } from '@/lib/utils'
import { Button } from '@/shared/ui/button'
import { Input, Select } from '@/shared/ui/input'
import { ErrorNote, ListSkeleton } from '@/shared/ui/page'
import { useToast } from '@/shared/ui/toast'
import { useJobTypes, useSaveJobType, type JobType, type Template } from './api'

const MAX_NAME = 100

const saveError = (t: (k: string) => string, e: unknown) =>
  (e as { code?: string } | null)?.code === '23505' ? t('jobTypes.duplicate') : errorMessage(e)

// Job types (D-29): chosen on a PO line, they decide which template a new job is offered.
export function JobTypesPanel({ templates, canEdit }: { templates: Template[]; canEdit: boolean }) {
  const { t } = useTranslation()
  const toast = useToast()
  const types = useJobTypes()
  const save = useSaveJobType()
  const [name, setName] = useState('')
  const [templateId, setTemplateId] = useState('')

  function add(e: FormEvent) {
    e.preventDefault()
    save.mutate(
      { name: name.trim(), template_id: templateId || null, is_active: true },
      {
        onSuccess: () => {
          setName('')
          setTemplateId('')
          toast({ tone: 'success', message: t('common.saved') })
        },
        onError: (er) => toast({ tone: 'error', message: saveError(t, er) }),
      },
    )
  }

  return (
    <section className="mt-6 rounded-[var(--radius-card)] border border-border bg-surface p-5">
      <h2 className="font-semibold">{t('jobTypes.title')}</h2>
      <p className="mb-4 text-sm text-muted">{t('jobTypes.hint')}</p>
      {types.isLoading ? (
        <ListSkeleton rows={2} />
      ) : types.error ? (
        <ErrorNote>{errorMessage(types.error)}</ErrorNote>
      ) : (
        <>
          {types.data!.length === 0 && <p className="mb-3 text-sm text-muted">{t('jobTypes.empty')}</p>}
          <ul className="flex flex-col gap-2">
            {types.data!.map((jt) => <TypeRow key={jt.id} type={jt} templates={templates} canEdit={canEdit} />)}
          </ul>
          {canEdit && (
            <form onSubmit={add} className="mt-4 flex flex-wrap items-center gap-2 border-t border-border pt-4">
              <Input aria-label={t('jobTypes.name')} placeholder={t('jobTypes.name')} className="min-w-40 flex-1" maxLength={MAX_NAME}
                value={name} onChange={(e) => setName(e.target.value)} />
              <TemplateSelect templates={templates} value={templateId} onChange={setTemplateId} />
              <Button type="submit" loading={save.isPending} disabled={!name.trim()}>
                <Plus className="size-4" aria-hidden />
                {t('jobTypes.add')}
              </Button>
            </form>
          )}
        </>
      )}
    </section>
  )
}

function TypeRow({ type, templates, canEdit }: { type: JobType; templates: Template[]; canEdit: boolean }) {
  const { t } = useTranslation()
  const toast = useToast()
  const save = useSaveJobType()
  const [draft, setDraft] = useState<string | null>(null)   // null = not being edited: follow the saved name

  const patch = (p: Partial<JobType>) =>
    save.mutate(
      { id: type.id, ...p },
      {
        onSuccess: () => toast({ tone: 'success', message: t('common.saved') }),
        onError: (er) => toast({ tone: 'error', message: saveError(t, er) }),
        onSettled: () => 'name' in p && setDraft(null),
      },
    )

  function rename() {
    const next = draft?.trim()
    if (!next || next === type.name) return setDraft(null)
    patch({ name: next })
  }

  return (
    <li className={cn('flex flex-wrap items-center gap-2', !type.is_active && 'opacity-60')}>
      <Input aria-label={t('jobTypes.name')} className="min-w-40 flex-1" maxLength={MAX_NAME} value={draft ?? type.name} disabled={!canEdit}
        onChange={(e) => setDraft(e.target.value)} onBlur={rename}
        onKeyDown={(e) => e.key === 'Enter' && e.currentTarget.blur()} />
      <TemplateSelect templates={templates} value={type.template_id ?? ''} disabled={!canEdit || save.isPending}
        onChange={(v) => patch({ template_id: v || null })} />
      {canEdit && (
        <Button variant="ghost" size="sm" loading={save.isPending} onClick={() => patch({ is_active: !type.is_active })}>
          {t(type.is_active ? 'jobTypes.retire' : 'jobTypes.restore')}
        </Button>
      )}
    </li>
  )
}

function TemplateSelect({ templates, value, onChange, disabled }: { templates: Template[]; value: string; onChange: (v: string) => void; disabled?: boolean }) {
  const { t } = useTranslation()
  return (
    <Select aria-label={t('plan.template')} className="w-full sm:w-64" value={value} disabled={disabled} onChange={(e) => onChange(e.target.value)}>
      <option value="">{t('jobTypes.noTemplate')}</option>
      {templates.filter((x) => x.is_active || x.id === value).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
    </Select>
  )
}
