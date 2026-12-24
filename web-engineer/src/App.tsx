// Кабинет инженера (Глава 8 — прототип, ADR 0012; глава 21 — реальный API, ADR 0025): канбан-доска слева,
// карточка тикета справа (ТЗ раздел 9). Выбранный тикет — в адресе: `#/tickets/1042` (ссылку можно
// переслать; после входа открывается она же). Тема по умолчанию тёмная (ТЗ раздел 6, ночные смены).
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  Button,
  DemoPanel,
  ErrorState,
  LoadingState,
  ThemeSelect,
  ChangePasswordButton,
  useAsync,
  useHashRoute,
  useTheme,
  type EngineerRepository,
  type PrototypeRepository,
} from '@ev-servicedesk/web-shared'
import { Board } from './board/Board.tsx'
import { EngineerContext, type EngineerEnv } from './repo.ts'
import { TicketPanel } from './ticket/TicketPanel.tsx'
import { NoticeProvider } from './ui/Notices.tsx'

const systemNow = () => new Date()

export default function App({
  repo,
  now = systemNow,
  demo,
  onLogout,
  onChangePassword,
}: {
  repo: EngineerRepository
  now?: () => Date
  /** Панель «Демо» — только для прототипа. */
  demo?: PrototypeRepository
  /** Выход — только на реальном API (в прототипе сессии нет). */
  onLogout?: () => void
  /** Смена своего пароля — только на реальном API (SessionGate, ADR 0029 п. 14). */
  onChangePassword?: (current: string, next: string) => Promise<void>
}) {
  const { theme, preference, setPreference, toggle } = useTheme('dark')
  const [path, navigate] = useHashRoute()
  // version — данные всего приложения (панель «Демо»); boardTick — доска после изменений тикета в карточке.
  // Карточка о переносах на доске узнаёт сама — из событий тикета (watchTicket).
  const [version, setVersion] = useState(0)
  const [boardTick, setBoardTick] = useState(0)
  const bump = useCallback(() => setVersion((v) => v + 1), [])
  const refreshBoard = useCallback(() => setBoardTick((v) => v + 1), [])
  const me = useAsync(() => repo.getCurrentUser(), [repo, version])
  const [, setTick] = useState(0)

  // SLA «осталось N мин» пересчитывается раз в минуту.
  useEffect(() => {
    const id = window.setInterval(() => setTick((n) => n + 1), 60_000)
    return () => window.clearInterval(id)
  }, [])

  const match = /^\/tickets\/(\d+)$/.exec(path)
  const selectedId = match ? Number(match[1]) : null
  const closeTicket = useCallback(() => navigate('/'), [navigate])
  const workspace = useRef<HTMLDivElement>(null)
  const openingCard = useRef<{ id: number; lookup: boolean } | null>(null)
  const hadTicket = useRef(false)

  useEffect(() => {
    if (selectedId !== null) {
      hadTicket.current = true
      if (openingCard.current?.id !== selectedId) openingCard.current = null
      return
    }
    if (!hadTicket.current) return
    hadTicket.current = false

    // Карточка могла переехать в другую колонку после ответа или исчезнуть из-за фильтра.
    const board = workspace.current?.querySelector<HTMLElement>('[data-ticket-board]')
    const opener = openingCard.current
    const trigger = opener?.lookup ? board?.querySelector<HTMLInputElement>('[data-ticket-lookup]') :
      opener ? board?.querySelector<HTMLButtonElement>(`[data-ticket-open="${opener.id}"]`) : null
    const target = trigger ?? board
    target?.focus()
    openingCard.current = null
  }, [selectedId])

  useEffect(() => {
    if (selectedId === null) return
    // Esc диалогов и просмотра фото до окна не доходит — они останавливают его сами.
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && !e.defaultPrevented && closeTicket()
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [selectedId, closeTicket])

  const env = useMemo<EngineerEnv | null>(
    () => (me.data ? { repo, now, meId: me.data.id } : null),
    [repo, now, me.data],
  )

  return (
    <NoticeProvider>
      <div className="flex h-dvh min-w-0 flex-col bg-canvas text-fg">
        <header className="flex flex-wrap items-center justify-between gap-3 border-b border-border bg-surface px-3 py-3 sm:px-6">
          <div className="flex items-center gap-3">
            <span aria-hidden="true" className="size-3 rounded-full bg-primary" />
            <h1 className="text-h2">EV-ServiceDesk · Кабинет инженера</h1>
          </div>
          <div className="flex min-w-0 flex-wrap items-center gap-3">
            {me.data && (
              <span className="text-body-sm text-fg-muted">
                Инженер {me.data.phone ?? `#${me.data.id}`}
              </span>
            )}
            {demo && <DemoPanel repo={demo} theme={theme} onToggleTheme={toggle} onChange={bump} />}
            <ThemeSelect value={preference} onChange={setPreference} />
            {onChangePassword && <ChangePasswordButton onChange={onChangePassword} />}
            {onLogout && (
              <Button variant="secondary" size="sm" onClick={onLogout}>
                Выйти
              </Button>
            )}
          </div>
        </header>

        {me.error ? (
          <div className="p-6">
            <ErrorState error={me.error} onRetry={me.reload} />
          </div>
        ) : !env ? (
          <LoadingState />
        ) : (
          <EngineerContext.Provider value={env}>
            <div ref={workspace} className="flex min-h-0 min-w-0 flex-1">
              <Board
                version={version + boardTick}
                selectedId={selectedId}
                onSelect={(id, fromLookup = false) => {
                  openingCard.current = { id, lookup: fromLookup }
                  navigate(`/tickets/${id}`)
                }}
              />
              {selectedId !== null && (
                <TicketPanel
                  key={selectedId}
                  ticketId={selectedId}
                  version={version}
                  onChanged={refreshBoard}
                  onClose={closeTicket}
                />
              )}
            </div>
          </EngineerContext.Provider>
        )}
      </div>
    </NoticeProvider>
  )
}
