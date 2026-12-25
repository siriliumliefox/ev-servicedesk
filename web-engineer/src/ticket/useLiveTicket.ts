// Тикет и переписка «вживую» (docs/asyncapi.yaml, ADR 0025 п. 6, 10): REST-загрузка + события WebSocket.
// После каждого `ready` — догрузка сообщений с `after_id` = наибольший id из REST и перечитывание тикета;
// сообщения упорядочены и без повторов по id. Тикет ушёл к другому инженеру — `ticket.updated` с чужим
// исполнителем, закрытие `4403`, `404` при чтении, `409 TICKET_ALREADY_CLAIMED` — один путь `lose()`:
// причина выводится из последнего своего исполнителя (очередь — взял другой, вы — переназначен).
import { useCallback, useEffect, useRef, useState } from 'react'
import {
  ApiError,
  type EngineerRepository,
  type Ticket,
  type TicketDetail,
  type TicketLiveState,
  type TicketMessage,
} from '@ev-servicedesk/web-shared'

/** Почему тикет больше не ваш: взял другой (из очереди), переназначен админом, недоступен (удалён и т. п.). */
export type LostReason = 'claimed_by_other' | 'reassigned' | 'unavailable'

export interface LiveTicket {
  ticket: TicketDetail | undefined
  error: unknown
  messages: TicketMessage[]
  messagesError: unknown
  live: TicketLiveState
  lost: LostReason | null
  /** Перечитать тикет и всю переписку (ошибка, истёкшие ссылки на вложения). */
  reload: () => void
  /** Ответ действия (claim, статус) — новые данные тикета. */
  apply: (ticket: TicketDetail) => void
  /** Своё отправленное сообщение — сразу в ленту (WebSocket пришлёт его же, повтор отбросится). */
  append: (message: TicketMessage) => void
  /** Тикет больше не ваш (например, проигран claim) — только чтение. */
  lose: () => void
}

const merge = (list: TicketMessage[], incoming: TicketMessage[]) => {
  const byId = new Map(list.map((m) => [m.id, m]))
  for (const m of incoming) byId.set(m.id, m)
  return [...byId.values()].sort((a, b) => a.id - b.id)
}

const gone = (e: unknown) => e instanceof ApiError && (e.status === 404 || e.status === 403)

export function useLiveTicket(
  repo: EngineerRepository,
  ticketId: number,
  meId: number,
  version: number,
  onExternalChange: () => void,
): LiveTicket {
  const [ticket, setTicket] = useState<TicketDetail>()
  const [error, setError] = useState<unknown>(null)
  const [messages, setMessages] = useState<TicketMessage[]>([])
  const [messagesError, setMessagesError] = useState<unknown>(null)
  const [live, setLive] = useState<TicketLiveState>('connecting')
  const [lost, setLost] = useState<LostReason | null>(null)
  const [attempt, setAttempt] = useState(0)
  // Курсор догрузки — наибольший id из REST-истории, а не из кадров WebSocket (docs/asyncapi.yaml).
  const cursor = useRef(0)
  const history = useRef<TicketMessage[]>([])
  const messageScope = useRef<{ repo: EngineerRepository; ticketId: number; active: boolean } | null>(null)
  const messageRequest = useRef(0)
  const fullRead = useRef<{ before: Set<number>; received: Map<number, TicketMessage> } | null>(null)
  const accessLost = useRef(false)

  // Карточка монтируется с key=ticketId. Дополнительно инвалидируем чтения при
  // размонтировании/смене репозитория и не принимаем результаты прежней подписки.
  useEffect(() => {
    const scope = { repo, ticketId, active: true }
    messageScope.current = scope
    history.current = []
    fullRead.current = null
    accessLost.current = false
    // Отмена относится только к этому запуску эффекта (включая StrictMode).
    return () => { scope.active = false }
  }, [repo, ticketId])

  const canAcceptMessage = useCallback(
    () => {
      const scope = messageScope.current
      return scope !== null && scope.active && scope.repo === repo && scope.ticketId === ticketId && !accessLost.current
    },
    [repo, ticketId],
  )

  const recordMessage = useCallback((m: TicketMessage) => {
    if (!canAcceptMessage()) return
    // Повтор события не должен заменять свежие ссылки уже принятого сообщения.
    if (history.current.some((previous) => previous.id === m.id)) return
    const reading = fullRead.current
    // Полный снимок авторитетен для ранее известной истории. Только новые сообщения
    // из WebSocket/локальной отправки, поступившие после начала GET, дополнят его.
    if (reading && !reading.before.has(m.id)) reading.received.set(m.id, m)
    history.current = merge(history.current, [m])
    setMessages(history.current)
  }, [canAcceptMessage])
  const external = useRef(onExternalChange)
  useEffect(() => {
    external.current = onExternalChange
  }, [onExternalChange])

  // Последний исполнитель, при котором тикет был виден как свой или из очереди (undefined — ещё не читали).
  const assignee = useRef<number | null | undefined>(undefined)

  const lose = useCallback(() => {
    accessLost.current = true
    ++messageRequest.current
    fullRead.current = null
    const was = assignee.current
    setLost((current) => current ?? (was === null ? 'claimed_by_other' : was === meId ? 'reassigned' : 'unavailable'))
  }, [meId])

  /** Новые данные тикета: исполнитель сменился на чужого — тикет потерян; иначе запомнить исполнителя. */
  const track = useCallback(
    (next: Pick<Ticket, 'assigned_engineer_id'>) => {
      const after = next.assigned_engineer_id ?? null
      const foreign = after !== null && after !== meId && after !== assignee.current
      if (foreign && assignee.current !== undefined) lose()
      else assignee.current = after
    },
    [meId, lose],
  )

  const acceptTicket = useCallback(
    (t: TicketDetail) => {
      track(t)
      setTicket(t)
      setError(null)
    },
    [track],
  )
  const rejectTicket = useCallback(
    (e: unknown) => {
      if (gone(e) && assignee.current !== undefined) lose()
      else setError(e)
    },
    [lose],
  )
  const loadTicket = useCallback(
    () => {
      const scope = messageScope.current
      return repo.getTicket(ticketId).then(
        (detail) => { if (scope?.active && scope === messageScope.current) acceptTicket(detail) },
        (e: unknown) => { if (scope?.active && scope === messageScope.current) rejectTicket(e) },
      )
    },
    [repo, ticketId, acceptTicket, rejectTicket],
  )

  /** Вся история (`afterId` нет) или догрузка после `ready`. */
  const loadMessages = useCallback(
    (afterId?: number) => {
      if (!canAcceptMessage()) return
      const scope = messageScope.current
      const request = ++messageRequest.current
      const reading = afterId ? null : {
        before: new Set(history.current.map((m) => m.id)),
        received: new Map<number, TicketMessage>(),
      }
      fullRead.current = reading
      return repo.listTicketMessages(ticketId, afterId ? { after_id: afterId } : {}).then(
        (items) => {
          if (!scope?.active || !canAcceptMessage() || request !== messageRequest.current) return
          if (items.length) cursor.current = Math.max(cursor.current, ...items.map((m) => m.id))
          // REST имеет приоритет при совпадении id: свежие presigned-ссылки
          // из перечитывания не заменяем более ранними копиями события.
          history.current = merge(reading ? [...reading.received.values()] : history.current, items)
          fullRead.current = null
          setMessages(history.current)
          setMessagesError(null)
        },
        (e: unknown) => {
          if (!scope?.active || !canAcceptMessage() || request !== messageRequest.current) return
          fullRead.current = null
          if (!gone(e)) setMessagesError(e)
        },
      )
    },
    [repo, ticketId, canAcceptMessage],
  )

  useEffect(() => {
    cursor.current = 0
    void loadTicket()
    void loadMessages()
  }, [loadTicket, loadMessages, version, attempt])

  useEffect(() => {
    let subscribed = true
    const unsubscribe = repo.watchTicket(ticketId, {
      onReady: () => {
        if (!subscribed) return
        void loadMessages(cursor.current)
        void loadTicket()
      },
      onMessage: (m) => { if (subscribed) recordMessage(m) },
      onTicket: (t) => {
        if (!subscribed) return
        track(t)
        setTicket((current) => (current ? { ...current, ...t } : current))
        external.current()
      },
      onLost: () => {
        if (!subscribed) return
        lose()
        external.current()
      },
      onState: (state) => { if (subscribed) setLive(state) },
    })
    return () => { subscribed = false; unsubscribe() }
  }, [repo, ticketId, loadMessages, loadTicket, track, lose, recordMessage])

  return {
    ticket,
    error,
    messages,
    messagesError,
    live,
    lost,
    reload: useCallback(() => setAttempt((n) => n + 1), []),
    apply: useCallback(
      (t: TicketDetail) => {
        track(t)
        setTicket(t)
      },
      [track],
    ),
    append: recordMessage,
    lose,
  }
}
