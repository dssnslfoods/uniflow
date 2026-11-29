import { appLocale as locale } from '@/shared/locale'

export const formatMoney = (n: number) =>
  new Intl.NumberFormat(locale(), { minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(n)

export const formatDate = (iso: string | null) =>
  iso ? new Intl.DateTimeFormat(locale(), { day: 'numeric', month: 'short', year: '2-digit' }).format(new Date(iso)) : '—'

// Whole days from today to a date (negative = overdue).
export const daysUntil = (iso: string) => {
  const today = new Date()
  today.setHours(0, 0, 0, 0)
  return Math.round((new Date(iso + 'T00:00:00').getTime() - today.getTime()) / 86_400_000)
}

// Full date and time, e.g. for a <time title>.
export const formatDateTime = (iso: string) =>
  new Intl.DateTimeFormat(locale(), { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(iso))

const formatTime = (d: Date) => new Intl.DateTimeFormat(locale(), { hour: '2-digit', minute: '2-digit' }).format(d)

const startOfDay = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime()

// "5 minutes ago" / "yesterday 16:05" up to a week back, then the date and time.
export function formatRelative(iso: string, now = new Date()) {
  const d = new Date(iso)
  const rtf = new Intl.RelativeTimeFormat(locale(), { numeric: 'auto' })
  const minutes = Math.floor((now.getTime() - d.getTime()) / 60_000)
  if (minutes < 1) return rtf.format(0, 'second')
  if (minutes < 60) return rtf.format(-minutes, 'minute')
  const days = Math.round((startOfDay(now) - startOfDay(d)) / 86_400_000)
  if (days <= 0) return rtf.format(-Math.floor(minutes / 60), 'hour')
  if (days === 1) return `${rtf.format(-1, 'day')} ${formatTime(d)}`
  if (days < 7) return rtf.format(-days, 'day')
  return `${formatDate(iso)} ${formatTime(d)}`
}
