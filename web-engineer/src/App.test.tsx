// Прототип кабинета инженера (Глава 8, ADR 0012): ключевые сценарии и подсчёт кликов для типовых операций
// (MASTER_CHECKLIST, «Подсчёт кликов для типовых операций инженера»). Клик = одно нажатие мыши; ввод
// текста кликом не считается. Таблица — docs/design/WEB_PROTOTYPE.md.
import { StrictMode } from 'react'
import { act, fireEvent, render, renderHook, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { describe, expect, it, vi } from 'vitest'
import { ApiError, PrototypeRepository, type TicketDetail, type TicketMessage } from '@ev-servicedesk/web-shared'
import App from './App.tsx'
import { useLiveTicket } from './ticket/useLiveTicket.ts'

const NOW = new Date('2026-10-10T12:00:00Z')
const now = () => NOW

function setup(configure?: (repo: PrototypeRepository) => void) {
  const repo = new PrototypeRepository({ role: 'engineer', now })
  configure?.(repo)
  const user = userEvent.setup()
  let clicks = 0
  const click = async (element: Element) => {
    clicks += 1
    await user.click(element)
  }
  render(<App repo={repo} now={now} demo={repo} />)
  return { repo, user, click, clicks: () => clicks }
}

const column = (name: string) => screen.getByRole('region', { name: new RegExp(`^${name}`) })
const card = (id: number) => screen.findByRole('button', { name: new RegExp(`^Тикет #${id},`) })
const cardIds = (name: string) =>
  within(column(name))
    .queryAllByRole('button', { name: /^Тикет #/ })
    .map((b) => Number(/#(\d+)/.exec(b.getAttribute('aria-label') ?? '')?.[1]))

describe('канбан-доска', () => {
  it('четыре колонки по статусам, тёмная тема по умолчанию', async () => {
    setup()
    await card(1042)
    expect(document.documentElement.dataset.theme).toBe('dark')
    expect(cardIds('Новые')).toEqual([1058, 1057, 1056, 1055])
    expect(cardIds('В работе')).toEqual([1042, 1050, 1049])
    expect(cardIds('Ожидает вендора')).toEqual([1038, 1044])
    expect(cardIds('Решено')).toEqual([1031, 1029])
  })

  it('в колонке — сначала самый ранний срок SLA; SLA подписан текстом', async () => {
    setup()
    const first = await card(1058)
    expect(first).toHaveTextContent('Просрочен на 1 ч')
    expect(await card(1057)).toHaveTextContent('Осталось 40 мин')
  })

  it('карточка — модель авто и начало описания (OpenAPI 1.4.0, ADR 0012 п. 5)', async () => {
    setup()
    const first = await card(1042)
    expect(first).toHaveTextContent('Li Auto L7')
    expect(first).toHaveTextContent('Яндекс Навигатор не показывает пробки')
  })

  it('фильтр по категории и «Без исполнителя»', async () => {
    const { user, click } = setup()
    await card(1042)
    await user.selectOptions(screen.getByLabelText('Категория'), 'Навигация')
    expect([...cardIds('Новые'), ...cardIds('В работе'), ...cardIds('Ожидает вендора')]).toEqual([1056, 1042, 1044])
    await user.selectOptions(screen.getByLabelText('Категория'), 'Все категории')
    await click(screen.getByRole('button', { name: 'Без исполнителя' }))
    expect(cardIds('В работе')).toEqual([])
    expect(cardIds('Новые')).toHaveLength(4)
  })

  it('открывает номер вне текущего фильтра и возвращает фокус в поле', async () => {
    const { user, repo } = setup()
    await card(1042)
    const get = vi.spyOn(repo, 'getTicket')
    await user.click(screen.getByRole('button', { name: 'Без исполнителя' }))
    const field = screen.getByLabelText('Номер тикета')
    await user.type(field, ' #1042 {Enter}')
    expect(window.location.hash).toBe('#/tickets/1042')
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1042' })
    expect(await within(panel).findByLabelText('Ответ клиенту')).toBeEnabled()
    expect(get).toHaveBeenCalledWith(1042)
    expect(within(panel).getByRole('heading', { name: /^Тикет #1042/ })).toHaveFocus()
    await user.keyboard('{Escape}')
    expect(field).toHaveFocus()
    expect(cardIds('В работе')).toEqual([])
    expect(field).toHaveValue(' #1042 ')
  })

  it('не переходит и не загружает тикет при неправильном номере', async () => {
    const { user, repo } = setup()
    await card(1042)
    const get = vi.spyOn(repo, 'getTicket')
    const field = screen.getByLabelText('Номер тикета')
    const hash = window.location.hash
    for (const invalid of ['', '#0', '-1', '1e2', '1.2', '# 12', '9007199254740992']) {
      await user.clear(field)
      await user.type(field, invalid || ' ')
      await user.keyboard('{Enter}')
      expect(field).toBeInvalid()
      expect(field).toHaveFocus()
      expect(window.location.hash).toBe(hash)
      expect(get).not.toHaveBeenCalled()
    }
  })

  it('свои права очереди остаются прежними, ошибка недоступного номера не раскрывает данные', async () => {
    const { user, repo } = setup()
    await card(1042)
    const get = vi.spyOn(repo, 'getTicket')
    const field = screen.getByLabelText('Номер тикета')
    await user.type(field, '1056{Enter}')
    expect(await screen.findByRole('button', { name: 'Взять в работу' })).toBeEnabled()
    expect(screen.getByLabelText('Ответ клиенту')).toBeDisabled()
    await user.keyboard('{Escape}')
    get.mockRejectedValue(new ApiError('NOT_FOUND', 'Тикет не найден', 404))
    await user.clear(field)
    await user.type(field, '1050{Enter}')
    expect(await screen.findByText(/Объект не найден/)).toBeInTheDocument()
    expect(screen.queryByLabelText('Ответ клиенту')).toBeNull()
    expect(screen.queryByRole('button', { name: 'Копировать ссылку' })).toBeNull()
    await user.keyboard('{Escape}')
    expect(field).toHaveFocus()
  })

  it('нет совпадений по фильтрам: сброс всех фильтров без потери номера и фокуса', async () => {
    const { user, repo } = setup()
    await card(1042)
    const board = screen.getByRole('region', { name: 'Канбан-доска тикетов' })
    const sla = within(screen.getByRole('group', { name: 'Фильтр по SLA' }))
    const assignee = within(screen.getByRole('group', { name: 'Фильтр по исполнителю' }))
    const field = screen.getByLabelText('Номер тикета')
    await user.type(field, '#1042')
    const get = vi.spyOn(repo, 'getTicket')
    const list = vi.spyOn(repo, 'listTickets')
    await user.selectOptions(screen.getByLabelText('Категория'), 'navigation')
    await user.click(assignee.getByRole('button', { name: 'Без исполнителя' }))
    await user.click(sla.getByRole('button', { name: /^Просрочен/ }))
    expect(within(board).queryAllByRole('button', { name: /^Тикет #/ })).toHaveLength(0)
    expect(within(board).getByRole('status', { name: 'Результат фильтрации' })).toHaveTextContent('По выбранным фильтрам ничего не найдено')
    expect(screen.queryByText('Обращений пока нет')).toBeNull()
    const reset = screen.getByRole('button', { name: 'Сбросить фильтры' })
    reset.focus()
    await user.keyboard('{Enter}')
    expect(sla.getByRole('button', { name: /^Все/ })).toHaveFocus()
    expect(sla.getByRole('button', { name: /^Все/ })).toHaveAttribute('aria-pressed', 'true')
    expect(assignee.getByRole('button', { name: 'Все' })).toHaveAttribute('aria-pressed', 'true')
    expect(screen.getByLabelText('Категория')).toHaveValue('all')
    expect(field).toHaveValue('#1042')
    expect(screen.queryByText('По выбранным фильтрам ничего не найдено')).toBeNull()
    expect(within(board).queryAllByRole('button', { name: /^Тикет #/ })).toHaveLength(11)
    expect(list).not.toHaveBeenCalled()
    expect(get).not.toHaveBeenCalled()
    const restored = await card(1042)
    restored.focus()
    await user.keyboard('{Enter}')
    expect(await screen.findByRole('heading', { name: /^Тикет #1042/ })).toHaveFocus()
  })

  it('при пустом результате фильтра не скрывает ошибку обновления и восстанавливает кэш', async () => {
    const { user, repo } = setup()
    await card(1042)
    await user.selectOptions(screen.getByLabelText('Категория'), 'navigation')
    await user.click(screen.getByRole('button', { name: 'Без исполнителя' }))
    await user.click(screen.getByRole('button', { name: /^Просрочен/ }))
    const list = vi.spyOn(repo, 'listTickets').mockRejectedValue(new ApiError('NETWORK', 'Нет соединения', 0))
    fireEvent(document, new Event('visibilitychange'))
    expect(await screen.findByText(/Доска не обновилась/)).toHaveTextContent('Показаны данные последней загрузки.')
    expect(screen.getByRole('status', { name: 'Результат фильтрации' })).toBeVisible()
    await user.click(screen.getByRole('button', { name: 'Сбросить фильтры' }))
    expect(await card(1042)).toBeInTheDocument()
    expect(screen.getByText(/Доска не обновилась/)).toBeVisible()
    list.mockRestore()
    fireEvent(document, new Event('visibilitychange'))
    await waitFor(() => expect(screen.queryByText(/Доска не обновилась/)).toBeNull())
    expect(await card(1042)).toBeInTheDocument()
  })

  it('пустая система — пустое состояние', async () => {
    setup((repo) => repo.setScenario('empty'))
    expect(await screen.findByText('Обращений пока нет')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Сбросить фильтры' })).toBeNull()
  })

  it('нет сети — ошибка с «Повторить», после восстановления доска загружается', async () => {
    const { repo, click } = setup((r) => r.setOffline(true))
    expect(await screen.findByRole('alert')).toHaveTextContent('Нет соединения')
    repo.setOffline(false)
    await click(screen.getByRole('button', { name: 'Повторить' }))
    expect(await card(1042)).toBeInTheDocument()
  })
})

describe('карточка тикета', () => {
  it('чужой тикет — действий нет, ответ недоступен', async () => {
    const { click } = setup()
    await click(await card(1050))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1050' })
    expect(await within(panel).findByText(/Действия доступны назначенному инженеру/)).toHaveTextContent('Тикет ведёт Инженер #8.')
    expect(within(panel).queryByRole('button', { name: 'Взять в работу' })).toBeNull()
    expect(within(panel).getByLabelText('Ответ клиенту')).toBeDisabled()
  })

  // U-02 (юзабилити-тест R1): подсказка под ответом не зовёт «Взять в работу», когда такой кнопки нет.
  it('чужой тикет — подсказка называет исполнителя, а не «Возьмите в работу»', async () => {
    const { click } = setup()
    await click(await card(1050))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1050' })
    const reply = await within(panel).findByLabelText('Ответ клиенту')
    expect(reply).toHaveAccessibleDescription('Тикет ведёт Инженер #8 — ответить может только он')
    expect(within(panel).queryByText(/Возьмите тикет в работу/)).toBeNull()
  })

  it('неназначенный тикет — подсказка «Возьмите в работу» и кнопка рядом; после claim подсказки нет', async () => {
    const { click } = setup()
    await click(await card(1056))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1056' })
    const reply = await within(panel).findByLabelText('Ответ клиенту')
    expect(reply).toBeDisabled()
    expect(reply).toHaveAccessibleDescription('Возьмите тикет в работу, чтобы ответить клиенту')
    await click(within(panel).getByRole('button', { name: 'Взять в работу' }))
    await within(panel).findByRole('button', { name: 'Решено' })
    expect(within(panel).getByLabelText('Ответ клиенту')).toBeEnabled()
    expect(within(panel).getByLabelText('Ответ клиенту')).not.toHaveAccessibleDescription()
  })

  it('решённый тикет — «Тикет решён — ответ недоступен»', async () => {
    const { click } = setup()
    await click(await card(1029))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1029' })
    const reply = await within(panel).findByLabelText('Ответ клиенту')
    expect(reply).toBeDisabled()
    expect(reply).toHaveAccessibleDescription('Тикет решён — ответ недоступен')
  })

  // #104 (ADR 0032): инженер видит клиента и что тот заблокирован; ответ при этом не запрещён.
  it('клиент в карточке; заблокированный — пометка и подсказка, ответ сохраняется', async () => {
    const { repo, user, click } = setup()
    await click(await card(1042))
    let panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1042' })
    const { client } = await repo.getTicket(1042)
    expect(await within(panel).findByText(`· Клиент: ${client.phone}`)).toBeInTheDocument()
    expect(within(panel).queryByText('Заблокирован')).toBeNull()

    await repo.updateUser(client.id, { is_active: false })
    await user.keyboard('{Escape}')
    await click(await card(1042))
    panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1042' })
    expect(await within(panel).findByText('Заблокирован')).toBeInTheDocument()
    expect(within(panel).getByRole('status')).toHaveTextContent(/Клиент заблокирован администратором/)
    const reply = within(panel).getByLabelText('Ответ клиенту')
    expect(reply).toBeEnabled()
    expect(reply).toHaveAccessibleDescription('Клиент заблокирован — ответ он увидит после разблокировки')
    await user.type(reply, 'Ждём вас в сервисе')
    await click(within(panel).getByRole('button', { name: 'Отправить' }))
    const chat = within(panel).getByRole('region', { name: 'Переписка' })
    expect(await within(chat).findByText('Ждём вас в сервисе')).toBeInTheDocument()
  })

  // #111 (ADR 0031): сервер записал сообщение, а ответ потерян — повтор не создаёт дубль.
  it('повтор отправки после сбоя сети — тот же ключ, сообщение одно', async () => {
    const { repo, user, click } = setup()
    const keys: (string | undefined)[] = []
    const createTicketMessage = repo.createTicketMessage.bind(repo)
    let loseResponse = true
    repo.createTicketMessage = async (ticketId, body, key) => {
      keys.push(key)
      const message = await createTicketMessage(ticketId, body, key)
      if (!loseResponse) return message
      loseResponse = false
      throw new ApiError('NETWORK', 'Нет соединения с сервером', 0)
    }
    await click(await card(1042))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1042' })
    const chat = within(panel).getByRole('region', { name: 'Переписка' })
    await user.type(within(panel).getByLabelText('Ответ клиенту'), 'Перезагрузите ГУ')
    await click(within(panel).getByRole('button', { name: 'Отправить' }))
    expect(await within(panel).findByText(/Нет соединения с сервером/)).toBeInTheDocument()
    expect(within(panel).getByLabelText('Ответ клиенту')).toHaveValue('Перезагрузите ГУ')

    await click(within(panel).getByRole('button', { name: 'Отправить' }))
    await waitFor(() => expect(within(panel).getByLabelText('Ответ клиенту')).toHaveValue(''))
    expect(within(chat).getAllByText('Перезагрузите ГУ')).toHaveLength(1)
    expect((await repo.listTicketMessages(1042)).filter((m) => m.body === 'Перезагрузите ГУ')).toHaveLength(1)
    expect(keys[0]).toMatch(/^[0-9a-f-]{36}$/)
    expect(keys[1]).toBe(keys[0])

    // Следующее сообщение — новый черновик и новый ключ, даже с тем же текстом.
    await user.type(within(panel).getByLabelText('Ответ клиенту'), 'Перезагрузите ГУ')
    await click(within(panel).getByRole('button', { name: 'Отправить' }))
    await waitFor(() => expect(within(chat).getAllByText('Перезагрузите ГУ')).toHaveLength(2))
    expect(keys[2]).not.toBe(keys[0])
  })

  it('быстрый ответ отправляется сразу, не стирая отдельный черновик', async () => {
    const { user, repo, click } = setup()
    await click(await card(1042))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1042' })
    const reply = await within(panel).findByLabelText('Ответ клиенту')
    await user.type(reply, 'Отдельный черновик')
    await click(within(panel).getByRole('button', { name: 'Быстрые ответы' }))
    const send = await within(panel).findByRole('button', { name: 'Отправить клиенту: Li Auto L7: Яндекс Навигатор на штатном экране' })
    await click(send)
    const chat = within(panel).getByRole('region', { name: 'Переписка' })
    expect(await within(chat).findByText(/Навигатор установлен при русификации/)).toBeInTheDocument()
    expect(reply).toHaveValue('Отдельный черновик')
    expect((await repo.listTicketMessages(1042)).some((m) => m.body === 'Отдельный черновик')).toBe(false)
  })

  it('редактирование во время отправки сохраняет новый черновик и не дублирует старый', async () => {
    const { user, repo, click } = setup()
    const original = repo.createTicketMessage.bind(repo)
    let release!: () => void
    const gate = new Promise<void>((resolve) => { release = resolve })
    const send = vi.spyOn(repo, 'createTicketMessage').mockImplementationOnce(async (...args) => {
      await gate
      return original(...args)
    })
    await click(await card(1042))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1042' })
    const reply = await within(panel).findByLabelText('Ответ клиенту')
    await user.type(reply, 'Сообщение 1')
    const button = within(panel).getByRole('button', { name: 'Отправить' })
    await click(button)
    expect(button).toBeDisabled()
    fireEvent.submit(button.closest('form')!)
    await user.clear(reply)
    await user.type(reply, 'Сообщение 2')
    expect(send).toHaveBeenCalledTimes(1)
    release()
    const chat = within(panel).getByRole('region', { name: 'Переписка' })
    expect(await within(chat).findByText('Сообщение 1')).toBeInTheDocument()
    expect(reply).toHaveValue('Сообщение 2')
    await click(button)
    expect(await within(chat).findByText('Сообщение 2')).toBeInTheDocument()
    expect(send.mock.calls.map(([id, body]) => [id, body])).toEqual([[1042, 'Сообщение 1'], [1042, 'Сообщение 2']])
    expect(reply).toHaveValue('')
  })

  it('после потерянного ответа быстрый ответ не уничтожает ключ повтора черновика', async () => {
    const { user, repo, click } = setup()
    const original = repo.createTicketMessage.bind(repo)
    const send = vi.spyOn(repo, 'createTicketMessage').mockImplementationOnce(async (...args) => {
      await original(...args)
      throw new ApiError('NETWORK', 'Нет соединения с сервером', 0)
    })
    await click(await card(1042))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1042' })
    const reply = await within(panel).findByLabelText('Ответ клиенту')
    await user.type(reply, 'Черновик с потерянным ответом')
    await click(within(panel).getByRole('button', { name: 'Отправить' }))
    expect(await within(panel).findByText(/Нет соединения с сервером/)).toBeInTheDocument()
    expect(reply).toHaveValue('Черновик с потерянным ответом')
    await click(within(panel).getByRole('button', { name: 'Быстрые ответы' }))
    await click(await within(panel).findByRole('button', { name: 'Отправить клиенту: Li Auto L7: Яндекс Навигатор на штатном экране' }))
    const chat = within(panel).getByRole('region', { name: 'Переписка' })
    expect(await within(chat).findByText(/Навигатор установлен при русификации/)).toBeInTheDocument()
    expect(reply).toHaveValue('Черновик с потерянным ответом')
    await click(within(panel).getByRole('button', { name: 'Отправить' }))
    await waitFor(() => expect(reply).toHaveValue(''))
    expect(send.mock.calls[0][2]).toBe(send.mock.calls[2][2])
    expect(send.mock.calls[1][2]).not.toBe(send.mock.calls[0][2])
    expect((await repo.listTicketMessages(1042)).filter((m) => m.body === 'Черновик с потерянным ответом')).toHaveLength(1)
  })

  it('завершение отправки старого тикета не меняет черновик и ключ нового тикета', async () => {
    const { user, repo, click } = setup()
    const original = repo.createTicketMessage.bind(repo)
    let release!: () => void
    const gate = new Promise<void>((resolve) => { release = resolve })
    const send = vi.spyOn(repo, 'createTicketMessage').mockImplementationOnce(async (...args) => {
      await gate
      return original(...args)
    })
    await click(await card(1042))
    await user.type(await screen.findByLabelText('Ответ клиенту'), 'Одинаковый текст')
    await click(screen.getByRole('button', { name: 'Отправить' }))
    await user.keyboard('{Escape}')
    await click(await card(1049))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1049' })
    const reply = await within(panel).findByLabelText('Ответ клиенту')
    expect(reply).toHaveValue('')
    await user.type(reply, 'Одинаковый текст')
    await click(within(panel).getByRole('button', { name: 'Отправить' }))
    await waitFor(() => expect(reply).toHaveValue(''))
    await user.type(reply, 'Черновик другого тикета')
    release()
    await waitFor(async () => expect((await repo.listTicketMessages(1042)).some((m) => m.body === 'Одинаковый текст')).toBe(true))
    expect(reply).toHaveValue('Черновик другого тикета')
    expect(send.mock.calls.map(([id]) => id)).toEqual([1042, 1049])
    expect(send.mock.calls[0][2]).not.toBe(send.mock.calls[1][2])
  })

  it('выбранный тикет — в адресе; Escape закрывает карточку и возвращает фокус', async () => {
    const { user, click } = setup()
    await click(await card(1042))
    expect(window.location.hash).toBe('#/tickets/1042')
    expect(await screen.findByRole('heading', { name: /^Тикет #1042/ })).toHaveFocus()
    await user.keyboard('{Escape}')
    expect(screen.queryByRole('complementary', { name: /Карточка тикета/ })).toBeNull()
    expect(await card(1042)).toHaveFocus()
  })
})

describe('подсчёт кликов: типовые операции инженера', () => {
  it('найти просроченные тикеты — 1 клик', async () => {
    const { click, clicks } = setup()
    await card(1042)
    await click(screen.getByRole('button', { name: /^Просрочен/ }))
    expect([...cardIds('Новые'), ...cardIds('В работе'), ...cardIds('Ожидает вендора'), ...cardIds('Решено')]).toEqual([
      1058, 1042, 1038,
    ])
    expect(clicks()).toBe(1)
  })

  it('взять новый тикет в работу — 2 клика', async () => {
    const { click, clicks } = setup()
    await click(await card(1056))
    await click(await screen.findByRole('button', { name: 'Взять в работу' }))
    await screen.findByRole('button', { name: 'Решено' })
    expect(cardIds('В работе')).toContain(1056)
    expect(await card(1056)).toHaveTextContent('Вы')
    expect(clicks()).toBe(2)
  })

  it('отправить клиенту инструкцию из базы знаний — 3 клика', async () => {
    const { click, clicks } = setup()
    await click(await card(1042))
    await click(await screen.findByRole('button', { name: 'Быстрые ответы' }))
    await click(await screen.findByRole('button', { name: 'Отправить клиенту: Li Auto L7: Яндекс Навигатор на штатном экране' }))
    const chat = screen.getByRole('region', { name: 'Переписка' })
    expect(await within(chat).findByText(/Навигатор установлен при русификации/)).toBeInTheDocument()
    expect(clicks()).toBe(3)
  })

  it('ответ с поиском по базе знаний: вставить и дописать — 4 клика', async () => {
    const { user, click, clicks } = setup()
    await click(await card(1057))
    await click(await screen.findByRole('button', { name: 'Взять в работу' }))
    await click(await screen.findByRole('button', { name: 'Быстрые ответы' }))
    await user.keyboard('APN')
    await click(await screen.findByRole('button', { name: 'Вставить в ответ: Настройка APN для SIM-карты автомобиля' }))
    expect((screen.getByLabelText('Ответ клиенту') as HTMLTextAreaElement).value).toContain('APN — internet')
    await user.type(screen.getByLabelText('Ответ клиенту'), ' Напишите, если не поможет.')
    await click(screen.getByRole('button', { name: 'Отправить' }))
    expect(await screen.findByText(/Напишите, если не поможет/)).toBeInTheDocument()
    expect(clicks()).toBe(5) // с «Взять в работу»; сам ответ — 4: тикет, «Быстрые ответы», «Вставить», «Отправить»
  })

  it('сменить статус на «Ожидает вендора» — 2 клика', async () => {
    const { click, clicks } = setup()
    await click(await card(1042))
    await click(await screen.findByRole('button', { name: 'Ожидает вендора' }))
    await screen.findByRole('button', { name: 'Вернуть в работу' })
    expect(cardIds('Ожидает вендора')).toContain(1042)
    expect(clicks()).toBe(2)
  })

  it('закрыть тикет («Решено») — 2 клика', async () => {
    const { click, clicks } = setup()
    await click(await card(1049))
    await click(await screen.findByRole('button', { name: 'Решено' }))
    await screen.findByRole('button', { name: 'Вернуть в работу' })
    expect(cardIds('Решено')).toContain(1049)
    expect(clicks()).toBe(2)
  })

  it('статусы агрегатов и история ТО авто клиента — 1 клик', async () => {
    const { click, clicks } = setup()
    await click(await card(1042))
    const panel = await screen.findByRole('complementary', { name: 'Карточка тикета #1042' })
    const aggregates = await within(panel).findByRole('region', { name: 'Статусы агрегатов' })
    expect(within(aggregates).getByText('Масло двигателя').closest('li')).toHaveTextContent('Требуется замена')
    expect(within(panel).getByText('LLXAB3CF7SA067890')).toBeInTheDocument()
    expect(await within(panel).findByText(/Плановое ТО-2/)).toBeInTheDocument()
    expect(clicks()).toBe(1)
  })
})

describe('ссылка на тикет', () => {
  it('копирует прямую ссылку без параметров и сообщает об успехе', async () => {
    const current = window.location.href
    try {
      window.history.replaceState(null, '', '?example=omit#/tickets/1042')
      const { user } = setup()
      const write = vi.spyOn(navigator.clipboard, 'writeText').mockResolvedValue(undefined)
      expect(await screen.findByRole('heading', { name: /^Тикет #1042/ })).toHaveFocus()
      await user.click(await screen.findByRole('button', { name: 'Копировать ссылку' }))
      expect(write).toHaveBeenCalledWith(
        `${window.location.origin}${window.location.pathname}#/tickets/1042`,
      )
      expect(await screen.findByText('Ссылка на тикет скопирована')).toBeVisible()
    } finally {
      vi.restoreAllMocks()
      window.history.replaceState(null, '', current)
    }
  })

  it('не сообщает об успехе при отказе буфера обмена', async () => {
    const { user, click } = setup()
    const write = vi.spyOn(navigator.clipboard, 'writeText').mockRejectedValue(new Error('unavailable'))
    try {
      await click(await card(1042))
      await user.click(await screen.findByRole('button', { name: 'Копировать ссылку' }))
      expect(await screen.findByText('Не удалось скопировать ссылку')).toBeVisible()
      expect(screen.queryByText('Ссылка на тикет скопирована')).not.toBeInTheDocument()
    } finally {
      write.mockRestore()
    }
  })
})


describe('история переписки и живые сообщения', () => {
  function pendingHistory() {
    let finish!: (messages: TicketMessage[]) => void
    let fail!: (error: unknown) => void
    const promise = new Promise<TicketMessage[]>((resolve, reject) => {
      finish = resolve
      fail = reject
    })
    return { promise, finish, fail }
  }

  async function liveSetup() {
    const repo = new PrototypeRepository({ role: 'engineer', now })
    const author = await repo.getCurrentUser()
    const detail = await repo.getTicket(1042)
    const message = (id: number, url?: string): TicketMessage => ({
      id, author, body: `Сообщение ${id}`, created_at: NOW.toISOString(),
      ...(url ? { attachments: [{ file_type: 'photo', file_url: url }] } : {}),
    })
    const initial = pendingHistory()
    const list = vi.spyOn(repo, 'listTicketMessages').mockReturnValueOnce(initial.promise)
    let watch!: Parameters<PrototypeRepository['watchTicket']>[1]
    vi.spyOn(repo, 'watchTicket').mockImplementation((_id, callbacks) => {
      watch = callbacks
      return () => undefined
    })
    const view = renderHook(() => useLiveTicket(repo, 1042, author.id, 0, () => undefined))
    await waitFor(() => expect(view.result.current.ticket?.id).toBe(detail.id))
    return { repo, message, initial, list, watch, ...view }
  }

  it('поздняя полная история не теряет WebSocket и отправленный ответ; ссылки REST приоритетнее', async () => {
    const { initial, message, list, watch, result } = await liveSetup()
    const ready = pendingHistory()
    list.mockReturnValueOnce(ready.promise)
    act(() => watch.onReady?.()) // Курсор ещё 0: второй запрос полной истории.
    expect(list.mock.calls.map(([, query]) => query)).toEqual([{}, {}])
    const fresh = 'https://example.test/renewed'
    act(() => {
      watch.onMessage?.(message(3, 'https://example.test/event'))
      result.current.append(message(4))
      watch.onMessage?.(message(4))
    })
    await act(async () => ready.finish([message(3, fresh), message(1)]))
    expect(result.current.messages.map((m) => m.id)).toEqual([1, 3, 4])
    expect(result.current.messages.find((m) => m.id === 3)?.attachments?.[0].file_url).toBe(fresh)
    act(() => {
      watch.onMessage?.(message(3, 'https://example.test/stale-event'))
      result.current.append(message(3, 'https://example.test/stale-response'))
    })
    expect(result.current.messages.find((m) => m.id === 3)?.attachments?.[0].file_url).toBe(fresh)

    // Первый запрос вернулся последним — не заменяет новое содержимое и не сдвигает REST-курсор.
    await act(async () => initial.finish([message(1), message(2), message(999)]))
    expect(result.current.messages.map((m) => m.id)).toEqual([1, 3, 4])
    const incremental = pendingHistory()
    list.mockReturnValueOnce(incremental.promise)
    act(() => watch.onReady?.())
    expect(list).toHaveBeenLastCalledWith(1042, { after_id: 3 })
    await act(async () => incremental.finish([message(4), message(5)]))
    expect(result.current.messages.map((m) => m.id)).toEqual([1, 3, 4, 5])
  })

  it('при перечитывании полная история авторитетна для старых сообщений и сохраняет новые события', async () => {
    const { initial, message, list, watch, result } = await liveSetup()
    await act(async () => initial.finish([message(1, 'https://example.test/old'), message(2)]))
    const refresh = pendingHistory()
    list.mockReturnValueOnce(refresh.promise)
    act(() => result.current.reload())
    expect(list).toHaveBeenLastCalledWith(1042, {})
    act(() => {
      watch.onMessage?.(message(2)) // Повтор старого события не возвращает удалённое из снимка.
      watch.onMessage?.(message(3))
      result.current.append(message(4))
    })
    const fresh = 'https://example.test/fresh'
    await act(async () => refresh.finish([message(1, fresh)]))
    expect(result.current.messages.map((m) => m.id)).toEqual([1, 3, 4])
    expect(result.current.messages[0].attachments?.[0].file_url).toBe(fresh)
  })

  it('ошибка устаревшей загрузки не скрывает историю; потерянный тикет не принимает поздние данные', async () => {
    const { initial, message, list, watch, result } = await liveSetup()
    const latest = pendingHistory()
    list.mockReturnValueOnce(latest.promise)
    act(() => watch.onReady?.())
    await act(async () => latest.finish([message(1)]))
    await act(async () => initial.fail(new ApiError('NETWORK', 'Нет соединения', 0)))
    expect(result.current.messagesError).toBeNull()
    const late = pendingHistory()
    list.mockReturnValueOnce(late.promise)
    act(() => result.current.reload())
    act(() => watch.onLost?.())
    await act(async () => late.finish([message(2)]))
    act(() => {
      watch.onMessage?.(message(3))
      result.current.append(message(4))
    })
    expect(result.current.lost).not.toBeNull()
    expect(result.current.messages.map((m) => m.id)).toEqual([1])
  })

  it('StrictMode: поздняя ошибка чтения предыдущего запуска эффекта не закрывает текущую карточку', async () => {
    const repo = new PrototypeRepository({ role: 'engineer', now })
    const author = await repo.getCurrentUser()
    let rejectOld!: (reason: unknown) => void
    const old = new Promise<TicketDetail>((_resolve, reject) => { rejectOld = reject })
    const get = vi.spyOn(repo, 'getTicket').mockReturnValueOnce(old)
    vi.spyOn(repo, 'watchTicket').mockImplementation(() => () => undefined)
    const { result } = renderHook(() => useLiveTicket(repo, 1042, author.id, 0, () => undefined), { wrapper: StrictMode })
    await waitFor(() => {
      expect(get).toHaveBeenCalledTimes(2)
      expect(result.current.ticket?.id).toBe(1042)
    })
    await act(async () => rejectOld(new ApiError('NOT_FOUND', 'Тикет не найден', 404)))
    expect(result.current.lost).toBeNull()
    expect(result.current.error).toBeNull()
  })

})
