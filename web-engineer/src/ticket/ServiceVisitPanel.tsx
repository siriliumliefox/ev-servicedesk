// Карточка визита независима от переписки и статуса тикета. Дата — только согласованная,
// а не пожелание из старого описания; время вводится в Europe/Minsk.
import { useCallback, useEffect, useRef, useState } from 'react'
import {
  ApiError, Badge, Button, ConfirmDialog, InlineError, TextField,
  type EngineerRepository, type ServiceVisit, type VisitAction,
} from '@ev-servicedesk/web-shared'
import { formatMinsk, minskInstant } from './visitTime.ts'

const STATE_LABELS: Record<ServiceVisit['state'], string> = {
  pending: 'Дата не согласована',
  scheduled: 'Время согласовано',
  arrived: 'Автомобиль принят',
  in_service: 'Работы выполняются',
  ready_for_pickup: 'Готов к выдаче',
  completed: 'Визит завершён',
  cancelled: 'Визит отменён',
}
const STEPS = ['scheduled', 'arrived', 'in_service', 'ready_for_pickup', 'completed'] as const
const NEXT: Partial<Record<ServiceVisit['state'], { action: VisitAction; label: string }>> = {
  scheduled: { action: 'arrive', label: 'Автомобиль принят' },
  arrived: { action: 'start_work', label: 'Начать работы' },
  in_service: { action: 'ready_for_pickup', label: 'Готов к выдаче' },
  ready_for_pickup: { action: 'complete', label: 'Завершить визит' },
}
export function ServiceVisitPanel({
  repo, ticketId, editable, refreshKey, blocked,
}: {
  repo: EngineerRepository
  ticketId: number
  editable: boolean
  refreshKey: number
  blocked: boolean
}) {
  const [visit, setVisit] = useState<ServiceVisit | null | undefined>()
  const [error, setError] = useState<unknown>(null)
  const [refreshError, setRefreshError] = useState<unknown>(null)
  const [busy, setBusy] = useState(false)
  const [draft, setDraft] = useState('')
  const [agreedVersion, setAgreedVersion] = useState<number | null>(null)
  const [cancelVersion, setCancelVersion] = useState<number | null>(null)
  const [changed, setChanged] = useState(false)
  const currentVersion = useRef<number | null>(null)
  const sequence = useRef(0)
  const writing = useRef(false)
  const hasVisit = useRef(false)

  const load = useCallback(async () => {
    if (writing.current) return
    const id = ++sequence.current
    try {
      const current = await repo.getServiceVisit(ticketId)
      if (sequence.current !== id) return
      hasVisit.current = true
      // Подтверждение относится к той версии, которую видел инженер.
      if (currentVersion.current !== null && currentVersion.current !== current.version) {
        setAgreedVersion(null)
        setCancelVersion(null)
        setChanged(true)
      }
      currentVersion.current = current.version
      setVisit(current)
      setRefreshError(null)
    } catch (e) {
      if (sequence.current !== id) return
      if (e instanceof ApiError && e.status === 404 && !hasVisit.current) {
        setVisit(null)
        setRefreshError(null)
      } else {
        setAgreedVersion(null)
        setCancelVersion(null)
        if (e instanceof ApiError && (e.status === 403 || e.status === 404)) setVisit(undefined)
        setRefreshError(e)
      }
    }
  }, [repo, ticketId])

  const invalidate = useCallback(() => { ++sequence.current }, [])
  useEffect(() => {
    let active = true
    void Promise.resolve().then(() => { if (active) return load() })
    const timer = window.setInterval(() => void load(), 30_000)
    return () => {
      active = false
      invalidate()
      window.clearInterval(timer)
    }
  }, [load, refreshKey, invalidate])

  const run = async (action: VisitAction | 'ensure', agreedTime?: string) => {
    if (!editable || writing.current || refreshError) return
    if (action !== 'ensure' && (!visit || visit.version !== currentVersion.current)) return
    if ((action === 'schedule' || action === 'reschedule') && agreedVersion !== visit?.version) return
    if (action === 'cancel' && cancelVersion !== visit?.version) return
    writing.current = true
    ++sequence.current
    setBusy(true)
    setError(null)
    setChanged(false)
    let refresh = false
    try {
      const next = action === 'ensure'
        ? await repo.ensureServiceVisit(ticketId)
        : await repo.updateServiceVisit(ticketId, {
            version: visit!.version, action,
            ...(agreedTime ? { scheduled_start_at: agreedTime } : {}),
          })
      hasVisit.current = true
      currentVersion.current = next.version
      setVisit(next)
      if (agreedTime) setDraft('')
      setAgreedVersion(null)
      setCancelVersion(null)
    } catch (e) {
      setError(e)
      setCancelVersion(null)
      // Не отправляем старую версию повторно автоматически. Введённую дату сохраняем.
      setAgreedVersion(null)
      refresh = e instanceof ApiError && (e.status === 409 || e.status === 403 || e.status === 404)
      if (refresh) setRefreshError(e)
      if (e instanceof ApiError && (e.status === 403 || e.status === 404)) {
        hasVisit.current = true
      }
    } finally {
      writing.current = false
      setBusy(false)
      if (refresh) void load()
    }
  }

  const scheduledInput = minskInstant(draft)
  const agreed = visit != null && agreedVersion === visit.version
  const cancel = visit != null && cancelVersion === visit.version
  const scheduling = visit?.state === 'pending' || visit?.state === 'scheduled'
  const next = visit && NEXT[visit.state]
  const disabled = !editable || busy || refreshError != null
  const position = visit ? STEPS.indexOf(visit.state as typeof STEPS[number]) : -1

  return (
    <details className="min-w-0 border-b border-border px-3 py-3 sm:px-6">
      <summary className="cursor-pointer wrap-anywhere text-label">
        Визит в сервис — {visit ? STATE_LABELS[visit.state] : visit === null ? 'не создан' : 'данные о визите'}
      </summary>
      <section aria-label="Карточка визита" className="mt-3 grid min-w-0 gap-3">
        <p className="text-body-sm text-fg-muted">Этапы визита не меняют статус обращения и переписку.</p>
        <div className="flex flex-wrap gap-2">
          <Button variant="secondary" size="sm" disabled={busy} onClick={() => void load()}>Обновить визит</Button>
          {visit === null && editable && (
            <Button size="sm" disabled={disabled} onClick={() => void run('ensure')}>Создать карточку визита</Button>
          )}
        </div>
        {refreshError != null && <p className="text-body-sm text-fg-muted">Данные визита не актуальны. Обновите карточку.</p>}
        {changed && <p aria-live="polite" className="text-body-sm text-fg-muted">Карточка визита обновилась. Проверьте новые данные и подтвердите действие заново; введённое время сохранено.</p>}
        <InlineError error={refreshError !== error ? refreshError : null} />
        <InlineError error={error} />
        {visit === undefined && !refreshError && <p role="status">Загрузка визита…</p>}
        {visit === null && <p>Карточки пока нет. Пожелание клиента в переписке не означает запись на визит.</p>}
        {visit && (
          <>
            <div className="flex flex-wrap items-center gap-2">
              <span role="status"><Badge tone={visit.state === 'pending' || visit.state === 'cancelled' ? 'neutral' : 'success'}>{STATE_LABELS[visit.state]}</Badge></span>
              {visit.scheduled_start_at && (
                <span>Согласованное время: {formatMinsk(new Date(visit.scheduled_start_at)).replace('T', ' ')} (Europe/Minsk)</span>
              )}
            </div>
            {visit.state !== 'cancelled' && (
              <ol aria-label="Этапы визита" className="flex min-w-0 flex-wrap gap-2 text-body-sm">
                {STEPS.map((state, index) => (
                  <li key={state} aria-current={position === index ? 'step' : undefined}
                    className={index <= position ? 'text-fg' : 'text-fg-muted'}>
                    {index < position ? '✓ ' : index === position ? '● ' : ''}{STATE_LABELS[state]}
                  </li>
                ))}
              </ol>
            )}
            {!editable && <p className="text-body-sm text-fg-muted">Визит доступен для чтения. Для изменения верните обращение в работу.</p>}
            {editable && scheduling && (
              <div className="grid min-w-0 gap-2 sm:max-w-sm">
                {blocked && <p>Клиент заблокирован и не увидит карточку до разблокировки. Подтверждайте только фактически согласованное время.</p>}
                <TextField label={visit.state === 'scheduled' ? 'Новое согласованное время (Europe/Minsk)' : 'Согласованное время (Europe/Minsk)'}
                  type="datetime-local" value={draft} disabled={disabled}
                  onChange={(e) => { setDraft(e.target.value); setAgreedVersion(null) }} />
                <label className="flex min-w-0 items-start gap-2 text-body-sm">
                  <input type="checkbox" checked={agreed} disabled={disabled}
                    onChange={(e) => { setAgreedVersion(e.target.checked ? visit.version : null); if (e.target.checked) setChanged(false) }} />
                  Дата и время согласованы с клиентом
                </label>
                <Button disabled={disabled || !scheduledInput || !agreed}
                  onClick={() => { if (scheduledInput && agreed) void run(visit.state === 'scheduled' ? 'reschedule' : 'schedule', scheduledInput) }}>
                  {visit.state === 'scheduled' ? 'Сохранить согласованный перенос' : 'Подтвердить согласованное время'}
                </Button>
              </div>
            )}
            {editable && (
              <div className="flex flex-wrap gap-2">
                {next && <Button disabled={disabled} onClick={() => void run(next.action)}>{next.label}</Button>}
                {scheduling && <Button variant="secondary" disabled={disabled} onClick={() => { setCancelVersion(visit.version); setChanged(false) }}>Отменить визит</Button>}
              </div>
            )}
          </>
        )}
        {cancel && editable && (
          <ConfirmDialog title="Отменить визит?" confirmLabel="Отменить визит" confirmVariant="danger"
            busy={busy} onCancel={() => { if (!busy) setCancelVersion(null) }} onConfirm={() => void run('cancel')}>
            <p>Этап станет «Визит отменён». Возобновить отменённый визит нельзя; обращение и чат сохранятся.</p>
          </ConfirmDialog>
        )}
      </section>
    </details>
  )
}
