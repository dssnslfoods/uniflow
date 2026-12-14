import { useState, type FormEvent } from 'react'
import { useTranslation } from 'react-i18next'
import { Link } from '@tanstack/react-router'
import { errorMessage } from '@/lib/errors'
import { supabase } from '@/lib/supabase'
import { Button } from '@/shared/ui/button'
import { Field, Input } from '@/shared/ui/input'
import { ArrowRight, Eye, EyeOff, Globe2, LockKeyhole, Mail, UserRound } from 'lucide-react'
import { setLanguage } from '@/shared/i18n'
import printSheets from './print-sheets.svg'

const inputStyle = 'h-12 min-h-[2em] min-w-0 pointer-coarse:h-12 rounded-xl pl-11 border-muted/35 text-base'
const iconStyle = 'absolute left-4 top-1/2 -translate-y-1/2 size-[18px] text-muted pointer-events-none'

export function LoginPage() {
  const { t, i18n } = useTranslation()
  const [mode, setMode] = useState<'signin' | 'signup'>('signin')
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [fullName, setFullName] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)

  const [visible, setVisible] = useState(false)
  const signingIn = mode === 'signin'
  const thai = i18n.language === 'th'
  const autoFocus = window.matchMedia('(pointer: fine) and (min-height: 600px)').matches

  async function submit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    setNotice(null)
    if (mode === 'signin') {
      const { error } = await supabase.auth.signInWithPassword({ email, password })
      if (error) setError(errorMessage(error))
    } else {
      const { data, error } = await supabase.auth.signUp({
        email,
        password,
        options: { data: { full_name: fullName }, emailRedirectTo: window.location.origin },
      })
      if (error) setError(errorMessage(error))
      else if (!data.session) setNotice(t('auth.checkEmail'))
    }
    setBusy(false)
  }

  const languageButton = (
    <button
      type="button"
      onClick={() => setLanguage(thai ? 'en' : 'th')}
      className="flex min-h-11 items-center gap-2 rounded-xl px-3 text-indigo-50 hover:bg-white/10 lg:text-muted lg:hover:bg-surface-2 lg:hover:text-fg"
    >
      <Globe2 size={17} aria-hidden /> {thai ? 'English' : 'ภาษาไทย'}
    </button>
  )

  return (
    <main className="grid min-h-dvh grid-cols-1 grid-rows-[auto_1fr] bg-surface [overflow-wrap:anywhere] pl-[env(safe-area-inset-left)] pr-[env(safe-area-inset-right)] lg:grid-cols-2 lg:grid-rows-1 lg:p-4" lang={thai ? 'th' : 'en'}>
      <aside className="mx-2 mt-[max(0.5rem,env(safe-area-inset-top))] flex flex-wrap items-center justify-between gap-2 rounded-3xl px-4 pt-3 pb-5 text-white lg:m-0 lg:flex-col lg:flex-nowrap lg:items-stretch bg-[radial-gradient(ellipse_at_66%_38%,#544bd4,#292675_58%,#141339)] lg:p-[4vw] min-[480px]:max-lg:[@media(max-height:600px)]:py-2">
        <div className="flex w-fit items-center gap-3 text-2xl font-bold tracking-tight">
          <span className="grid min-h-11 min-w-11 shrink-0 place-items-center px-1 rounded-xl bg-white text-indigo-700">U</span>
          {t('app.name')}
        </div>
        <div className="ml-auto lg:hidden min-[480px]:max-lg:[@media(max-height:600px)]:order-1">{languageButton}</div>
        <img src={printSheets} alt="" className="mx-auto h-[clamp(6rem,19svh,15rem)] max-[480px]:[@media(max-height:600px)]:h-20 w-full object-contain min-[480px]:max-lg:[@media(max-height:600px)]:h-16 min-[480px]:max-lg:[@media(max-height:600px)]:w-20 lg:h-[min(51vh,38vw)]" />
        <div className="w-full text-center max-lg:[@media(max-height:700px)]:hidden lg:text-left">
          <h2 className="text-xl leading-snug lg:text-[clamp(2rem,2.8vw,3.5rem)] font-semibold tracking-tight">{t('auth.printHeadline')}</h2>
          <p className="mt-3 hidden text-base text-indigo-100 lg:block">{t('auth.printSummary')}</p>
        </div>
      </aside>
      <section className="flex min-w-0 flex-col px-5 pb-[max(1rem,env(safe-area-inset-bottom))] lg:px-10 lg:py-6">
        <div className="hidden self-end lg:block">{languageButton}</div>
        <div className="mx-auto my-auto w-full max-w-[400px] py-6 sm:py-10 [@media(max-height:600px)]:py-4">
          <h1 className="text-3xl leading-snug font-bold tracking-tight sm:text-4xl">{signingIn ? t('auth.title') : t('auth.signupTitle')}</h1>
          <p className="mt-2 text-base text-muted">{signingIn ? t('auth.loginHint') : t('auth.signupHint')}</p>
          <form onSubmit={submit} className="mt-5 flex flex-col gap-4 lg:mt-8 lg:gap-5 [@media(max-height:600px)]:mt-4 [@media(max-height:600px)]:gap-3 [&_label]:text-sm">
            {!signingIn && (
              <Field label={t('auth.fullName')}>
                {(id) => (
                  <div className="relative">
                    <UserRound className={iconStyle} aria-hidden />
                    <Input id={id} className={inputStyle} autoComplete="name" value={fullName} onChange={(e) => setFullName(e.target.value)} required autoFocus={autoFocus} />
                  </div>
                )}
              </Field>
            )}
            <Field label={t('auth.email')}>
              {(id) => (
                <div className="relative">
                  <Mail className={iconStyle} aria-hidden />
                  <Input id={id} className={inputStyle} type="email" autoComplete="email"
                    value={email} onChange={(e) => setEmail(e.target.value)} required autoFocus={signingIn && autoFocus} />
                </div>
              )}
            </Field>
            <Field label={t('auth.password')}>
              {(id) => (
                <>
                  <div className="relative">
                    <LockKeyhole className={iconStyle} aria-hidden />
                    <Input
                      id={id}
                      className={inputStyle + ' pr-12'}
                      type={visible ? 'text' : 'password'}
                      autoComplete={signingIn ? 'current-password' : 'new-password'}
                      minLength={signingIn ? undefined : 6}
                      value={password}
                      onChange={(e) => setPassword(e.target.value)}
                      required
                    />
                    <button type="button" aria-label={visible ? t('auth.hidePassword') : t('auth.showPassword')}
                      className="absolute inset-y-0 right-0 grid w-12 place-items-center rounded-xl text-muted hover:text-fg"
                      onClick={() => setVisible(!visible)}>
                      {visible ? <EyeOff size={18} /> : <Eye size={18} />}
                    </button>
                  </div>
                  {signingIn && (
                    <Link to="/forgot-password" className="flex min-h-11 items-center self-end py-1 font-medium text-brand hover:underline">{t('auth.forgot')}</Link>
                  )}
                </>
              )}
            </Field>
            {error && <p role="alert" className="rounded-lg bg-status-risk/10 px-3 py-2 text-sm text-status-risk">{error}</p>}
            {notice && <p role="status" className="rounded-lg bg-status-ready/10 px-3 py-2 text-sm text-status-ready">{notice}</p>}
            <Button type="submit" size="lg" loading={busy} className="h-auto min-h-12 py-2 whitespace-normal rounded-xl shadow-lg shadow-brand/15">
              {signingIn ? t('auth.signIn') : t('auth.signUp')}
              {!busy && <ArrowRight size={18} aria-hidden />}
            </Button>
            <button
              type="button"
              disabled={busy}
              className="self-center py-3 font-medium text-brand hover:underline"
              onClick={() => {
                setVisible(false)
                setError(null)
                setNotice(null)
                setMode(signingIn ? 'signup' : 'signin')
              }}
            >
              {signingIn ? t('auth.toSignUp') : t('auth.toSignIn')}
            </button>
          </form>
        </div>
      </section>
    </main>
  )
}
