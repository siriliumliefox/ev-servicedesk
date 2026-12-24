// Проверки главы 21 (MASTER_CHECKLIST, ADR 0025 п. 14) на стеке из образа-кандидата:
// 1) E2E: тикет в работу (перетаскиванием) → ответ из базы знаний → закрытие → у клиента в реальном времени;
// 2) конкурентный доступ: два инженера берут один тикет — один получает его, второй — уведомление о конфликте;
// 3) карточка авто из тикета (глава 23, ADR 0027 п. 15: E2E-07, требования E-04, N-09);
// XSS в чате — в сценарии 1 (глава 25, ADR 0029 п. 10).
import { expect, test } from '@playwright/test'
import {
  ClientSide,
  card,
  column,
  dragWithKeyboard,
  dragWithMouse,
  loadSeed,
  signIn,
} from './support.ts'
import { api, forBrowser, staffToken } from '@ev-servicedesk/web-shared/e2e'

const seed = loadSeed()

test('E2E: в работу → быстрый ответ → «Решено»; клиент получает всё вживую', async ({ page }) => {
  const client = new ClientSide(seed)
  const id = forBrowser(seed.e2e_sets, 'тикеты').flow
  await client.watch(id)

  await signIn(page, seed.engineers[0])
  const queued = card(column(page, 'Новые'), id)
  await expect(queued).toBeVisible()

  // Взять в работу перетаскиванием мышью: «Новые» → «В работе».
  let since = Date.now()
  await dragWithMouse(page, queued, column(page, 'В работе'))
  await expect(card(column(page, 'В работе'), id)).toBeVisible()
  await client.received((e) => e.type === 'ticket.updated' && e.data.status === 'in_progress', since)

  // Быстрый ответ из базы знаний — сразу клиенту.
  await card(page, id).click()
  const panel = page.getByRole('complementary', { name: `Карточка тикета #${id}` })
  await expect(panel.getByText('Обновляется вживую')).toBeVisible()
  await panel.getByRole('button', { name: 'Быстрые ответы' }).click()
  await panel.getByLabel('Поиск в базе знаний').fill('пробки')
  since = Date.now()
  await panel.getByRole('button', { name: `Отправить клиенту: ${seed.quick_reply_title}` }).click()
  const reply = await client.received(
    (e) => e.type === 'message.created' && (e.data.body ?? '').startsWith(seed.quick_reply_title),
    since,
  )
  await expect(panel.getByText(seed.quick_reply_title).first()).toBeVisible()

  // Ответ клиента приходит инженеру без перезагрузки.
  await client.api('POST', `/tickets/${id}/messages`, { body: 'Пробки появились, спасибо!' }, 201)
  await expect(panel.getByText('Пробки появились, спасибо!')).toBeVisible({ timeout: 2000 })

  // XSS в чате (глава 25, ADR 0029 п. 10): разметка клиента — текст, скрипт не выполняется.
  const xss = '<img src=x onerror="window.__xss=1"><script>window.__xss=2</script>'
  await client.api('POST', `/tickets/${id}/messages`, { body: xss }, 201)
  await expect(panel.getByText(xss)).toBeVisible({ timeout: 2000 })
  expect(await page.evaluate(() => (window as unknown as { __xss?: number }).__xss)).toBeUndefined()
  await expect(panel.locator('img[src="x"], script')).toHaveCount(0)

  // Закрытие — с клавиатуры: «В работе» → «Решено» (через «Ожидает вендора»), с подтверждением.
  await dragWithKeyboard(page, id, 2)
  const dialog = page.getByRole('dialog', { name: `Решить тикет #${id}?` })
  await expect(dialog).toBeVisible()
  since = Date.now()
  await dialog.getByRole('button', { name: 'Решено' }).click()
  await client.received((e) => e.type === 'ticket.updated' && e.data.status === 'resolved', since)
  await expect(card(column(page, 'Решено'), id)).toBeVisible()
  await expect(panel.getByText('Тикет решён — чтобы ответить, верните его в работу')).toBeVisible()

  const ticket = await client.api<{ status: string }>('GET', `/tickets/${id}`)
  expect(ticket.status).toBe('resolved')
  expect(reply.data.id).toBeGreaterThan(0)
  client.close()
})

test('конкурентный доступ: два инженера берут один тикет', async ({ browser }) => {
  const client = new ClientSide(seed)
  const tickets = forBrowser(seed.e2e_sets, 'тикеты')
  const first = { id: tickets.race_button }
  const second = { id: tickets.race_drag }

  const a = await (await browser.newContext()).newPage()
  const b = await (await browser.newContext()).newPage()
  await signIn(a, seed.engineers[0])
  await signIn(b, seed.engineers[1])

  // 1) Оба открыли тикет из очереди и одновременно нажали «Взять в работу».
  for (const page of [a, b]) {
    await card(column(page, 'Новые'), first.id).click()
    await expect(page.getByRole('button', { name: 'Взять в работу' })).toBeVisible()
  }
  // Клики почти одновременны, но не строго: если первый claim и закрытие WebSocket 4403 дошли до второго
  // инженера раньше его клика, кнопка у него уже исчезла (плашка «уже взял другой инженер») — это тоже исход гонки.
  await Promise.all(
    [a, b].map((page) =>
      page
        .getByRole('button', { name: 'Взять в работу' })
        .click({ timeout: 5000 })
        .catch(() => undefined),
    ),
  )
  const outcome = async (page: typeof a) => {
    const panel = page.getByRole('complementary', { name: `Карточка тикета #${first.id}` })
    const lost = panel.getByText('Тикет уже взял в работу другой инженер.')
    const won = panel.getByRole('button', { name: 'Решено' })
    await expect(lost.or(won)).toBeVisible()
    return (await won.isVisible()) ? 'won' : 'lost'
  }
  const results = [await outcome(a), await outcome(b)]
  expect([...results].sort()).toEqual(['lost', 'won'])
  const loser = results[0] === 'lost' ? a : b
  // Карточка проигравшего закрывается, тикет пропадает с его доски.
  await expect(loser.getByRole('complementary', { name: `Карточка тикета #${first.id}` })).toBeHidden({ timeout: 8000 })
  await expect(card(loser, first.id)).toHaveCount(0, { timeout: 20_000 })

  // 2) A взял тикет, B ещё видит его в очереди (опрос доски B заморожен — как между опросами) и
  //    перетаскивает — 409 TICKET_ALREADY_CLAIMED, уведомление, тикет пропадает с доски B.
  await expect(card(column(b, 'Новые'), second.id)).toBeVisible({ timeout: 20_000 })
  await expect(card(column(a, 'Новые'), second.id)).toBeVisible({ timeout: 20_000 })
  const boardPoll = /\/v1\/tickets\?/
  await b.route(boardPoll, (route) => route.abort())
  await dragWithMouse(a, card(column(a, 'Новые'), second.id), column(a, 'В работе'))
  await expect(card(column(a, 'В работе'), second.id)).toBeVisible()
  await dragWithMouse(b, card(column(b, 'Новые'), second.id), column(b, 'В работе'))
  const conflict = b.getByText(`Тикет #${second.id} уже взял в работу другой инженер.`, { exact: true })
  await expect(conflict).toBeVisible()
  const originalViewport = b.viewportSize()!
  await b.setViewportSize({ width: 320, height: 900 })
  const box = (await conflict.boundingBox())!
  expect(box.x).toBeGreaterThanOrEqual(0)
  expect(box.x + box.width).toBeLessThanOrEqual(320)
  expect(await conflict.evaluate((node) => node.scrollWidth)).toBeLessThanOrEqual(
    await conflict.evaluate((node) => node.clientWidth),
  )
  await b.setViewportSize(originalViewport)
  await expect(card(b, second.id)).toHaveCount(0)
  await b.unroute(boardPoll)

  const ticket = await client.api<{ assigned_engineer_id: number }>('GET', `/tickets/${second.id}`)
  expect(ticket.assigned_engineer_id).toBeGreaterThan(0)
})

test('карточка авто из тикета: модель, прошивка на момент тикета, статусы агрегатов и история ТО', async ({ page }) => {
  const id = forBrowser(seed.e2e_sets, 'тикеты').flow
  const engineer = seed.engineers[0]
  // После сценария E2E тикет решён этим инженером; при отдельном запуске он ещё в очереди — история ТО авто
  // открыта только инженеру тикета (ADR 0014), поэтому тикет берётся по API.
  const token = await staffToken(engineer)
  const ticket = await api<{ assigned_engineer_id: number | null }>('GET', `/tickets/${id}`, token)
  if (ticket.assigned_engineer_id === null) await api('POST', `/tickets/${id}/claim`, token)

  await signIn(page, engineer)
  await card(page, id).click()
  const panel = page.getByRole('complementary', { name: `Карточка тикета #${id}` })
  await expect(panel.getByRole('heading', { name: new RegExp(`^${seed.client.model_label}`) })).toBeVisible()
  // Прошивка на момент тикета — снимок при создании (N-09), не только текущая.
  await expect(panel.getByText('На момент тикета').locator('xpath=following-sibling::dd[1]')).toHaveText(
    seed.client.firmware_version,
  )
  const aggregates = panel.getByRole('region', { name: 'Статусы агрегатов' })
  await expect(aggregates.getByRole('listitem').filter({ hasText: seed.client.aggregate_name })).toContainText('Заменено')
  const history = panel.getByRole('region', { name: 'История ТО' })
  await expect(history.getByRole('listitem').filter({ hasText: seed.client.aggregate_name }).first()).toBeVisible()
})

test('ссылка на тикет: на 320 px и широком экране копируется точный маршрут', async ({ page }) => {
  const id = forBrowser(seed.e2e_sets, 'тикеты').flow
  // Буфер обмена заменён локальной заглушкой, чтобы не читать и не изменять реальный буфер браузера.
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: {
        writeText: async (value: string) => {
          const state = window as Window & { copiedTicketLinks?: string[] }
          state.copiedTicketLinks = [...(state.copiedTicketLinks ?? []), value]
        },
      },
    })
  })
  await signIn(page, seed.engineers[0])

  const base = new URL(page.url())
  base.search = ''
  base.hash = `/tickets/${id}`
  const expected = base.href
  const withQuery = new URL(expected)
  withQuery.searchParams.set('test', 'not-part-of-link')

  for (const width of [320, 1920]) {
    await page.setViewportSize({ width, height: 900 })
    await page.goto(withQuery.href)
    const panel = page.getByRole('complementary', { name: `Карточка тикета #${id}` })
    const copy = panel.getByRole('button', { name: 'Копировать ссылку', exact: true })
    const close = panel.getByRole('button', { name: 'Закрыть карточку тикета' })

    await expect(copy).toBeInViewport({ ratio: 0.95 })
    await expect(close).toBeInViewport({ ratio: 0.95 })
    // NoticeProvider сохраняет каждое уведомление 6 секунд, в том числе после смены hash.
    // Дожидаемся исчезновения предыдущих и проверяем отдельно оба нажатия на каждом экране.
    const notices = page.locator('[role="status"][aria-live="polite"]').getByText('Ссылка на тикет скопирована', { exact: true })
    await expect(notices).toHaveCount(0)
    await page.evaluate(() => { (window as Window & { copiedTicketLinks?: string[] }).copiedTicketLinks = [] })
    for (const clicks of [1, 2]) {
      await copy.click()
      await expect.poll(() =>
        page.evaluate(() => (window as Window & { copiedTicketLinks?: string[] }).copiedTicketLinks),
      ).toEqual(Array(clicks).fill(expected))
      await expect(notices).toHaveCount(clicks)
      const notice = notices.nth(clicks - 1)
      await expect(notice).toBeVisible()
      const box = (await notice.boundingBox())!
      expect(box.x, `левая граница уведомления, ${width} px`).toBeGreaterThanOrEqual(0)
      expect(box.x + box.width, `правая граница уведомления, ${width} px`).toBeLessThanOrEqual(width)
      expect(await notice.evaluate((node) => node.scrollWidth)).toBeLessThanOrEqual(
        await notice.evaluate((node) => node.clientWidth),
      )
    }
    await close.click()
    await expect(panel).toBeHidden()
  }
})

test('визит: согласованное время и этапы не меняют статус обращения, экраны 320/1920 px', async ({ page }) => {
  const id = forBrowser(seed.e2e_sets, 'тикеты').flow
  const engineer = seed.engineers[0]
  const token = await staffToken(engineer)
  const ticket = await api<{ status: string; assigned_engineer_id: number | null }>('GET', `/tickets/${id}`, token)
  // После первого сценария этот синтетический тикет решён. При отдельном запуске он ещё в очереди.
  await signIn(page, engineer)
  await card(page, id).click()
  const panel = page.getByRole('complementary', { name: `Карточка тикета #${id}` })
  if (ticket.assigned_engineer_id === null) await panel.getByRole('button', { name: 'Взять в работу' }).click()
  else if (ticket.status === 'resolved' || ticket.status === 'waiting_vendor') {
    await panel.getByRole('button', { name: 'Вернуть в работу' }).click()
  }

  await page.setViewportSize({ width: 320, height: 900 })
  await panel.getByText('Визит в сервис — не создан', { exact: true }).click()
  const visit = panel.getByRole('region', { name: 'Карточка визита' })
  await visit.getByRole('button', { name: 'Создать карточку визита' }).click()
  const date = new Intl.DateTimeFormat('sv-SE', {
    timeZone: 'Europe/Minsk', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).format(new Date(Date.now() + 72 * 3600_000)).replace(' ', 'T')
  await visit.getByLabel('Согласованное время (Europe/Minsk)').fill(date)
  const confirm = visit.getByRole('button', { name: 'Подтвердить согласованное время' })
  await expect(confirm).toBeDisabled()
  await visit.getByLabel('Дата и время согласованы с клиентом').check()
  await confirm.click()
  await expect(visit.getByText(`Согласованное время: ${date.replace('T', ' ')} (Europe/Minsk)`)).toBeVisible()

  for (const width of [320, 1920]) {
    await page.setViewportSize({ width, height: 900 })
    for (const control of [
      visit.getByRole('button', { name: 'Автомобиль принят' }),
      visit.getByRole('button', { name: 'Отменить визит' }),
      panel.getByRole('button', { name: 'Закрыть карточку тикета' }),
      panel.getByLabel('Ответ клиенту'),
    ]) {
      await control.scrollIntoViewIfNeeded()
      await expect(control).toBeInViewport({ ratio: 0.9 })
      const box = (await control.boundingBox())!
      expect(box.x).toBeGreaterThanOrEqual(0)
      expect(box.x + box.width).toBeLessThanOrEqual(width)
    }
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)
  }

  for (const [label, state] of [
    ['Автомобиль принят', 'arrived'], ['Начать работы', 'in_service'],
    ['Готов к выдаче', 'ready_for_pickup'], ['Завершить визит', 'completed'],
  ]) {
    await visit.getByRole('button', { name: label, exact: true }).click()
    await expect.poll(async () =>
      (await api<{ state: string }>('GET', `/tickets/${id}/visit`, seed.client.access_token)).state,
    ).toBe(state)
  }
  await expect(visit.getByRole('status')).toHaveText('Визит завершён')
  expect((await api<{ status: string }>('GET', `/tickets/${id}`, token)).status).toBe('in_progress')
})

test('открытие по номеру: 320/1920 px, фильтр и фокус сохранены, чужой тикет недоступен', async ({ page, browser }) => {
  const id = forBrowser(seed.e2e_sets, 'тикеты').flow
  const token = await staffToken(seed.engineers[0])
  const ticket = await api<{ assigned_engineer_id: number | null }>('GET', `/tickets/${id}`, token)
  // При отдельном запуске fixture ещё не назначен. В общем прогоне это уже свой тикет.
  if (ticket.assigned_engineer_id === null) await api('POST', `/tickets/${id}/claim`, token)
  await signIn(page, seed.engineers[0])
  const field = page.getByLabel('Номер тикета')
  const submit = page.getByRole('button', { name: 'Открыть по номеру' })
  const unassigned = page.getByRole('button', { name: 'Без исполнителя' })
  await unassigned.click()
  for (const width of [320, 1920]) {
    await page.setViewportSize({ width, height: 900 })
    for (const control of [field, submit]) {
      await expect(control).toBeInViewport({ ratio: 0.95 })
      const box = (await control.boundingBox())!
      expect(box.x).toBeGreaterThanOrEqual(0)
      expect(box.x + box.width).toBeLessThanOrEqual(width)
    }
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)
    const boardUrl = page.url()
    await field.fill('1e2')
    await field.press('Enter')
    await expect(field).toHaveAttribute('aria-invalid', 'true')
    await expect(field).toBeFocused()
    expect(page.url()).toBe(boardUrl)
    await field.fill(width === 320 ? `#${id}` : String(id))
    const result = page.waitForResponse((response) =>
      response.request().method() === 'GET' && new URL(response.url()).pathname === `/v1/tickets/${id}`,
    )
    if (width === 320) await submit.click()
    else await field.press('Enter')
    expect((await result).status()).toBe(200)
    const panel = page.getByRole('complementary', { name: `Карточка тикета #${id}` })
    await expect(panel.getByRole('heading', { name: new RegExp(`^Тикет #${id}`) })).toBeFocused()
    await expect(panel.getByRole('button', { name: 'Копировать ссылку' })).toBeVisible()
    await expect(page).toHaveURL(new RegExp(`#/tickets/${id}$`))
    if (width === 320) await panel.getByRole('button', { name: 'Закрыть карточку тикета' }).click()
    else await page.keyboard.press('Escape')
    await expect(field).toBeFocused()
    await expect(unassigned).toHaveAttribute('aria-pressed', 'true')
    await expect(card(page, id)).toHaveCount(0)
  }

  const other = await (await browser.newContext()).newPage()
  await signIn(other, seed.engineers[1])
  for (const deniedId of [id, 2147483647]) {
    const reply = other.waitForResponse((response) =>
      response.request().method() === 'GET' && new URL(response.url()).pathname === `/v1/tickets/${deniedId}`,
    )
    await other.getByLabel('Номер тикета').fill(String(deniedId))
    await other.getByRole('button', { name: 'Открыть по номеру' }).click()
    expect((await reply).status()).toBe(404)
    const panel = other.getByRole('complementary', { name: `Карточка тикета #${deniedId}` })
    await expect(panel.getByText('Объект не найден — возможно, его удалили или он больше вам не доступен.')).toBeVisible()
    await expect(panel.getByRole('button', { name: 'Копировать ссылку' })).toHaveCount(0)
    await expect(panel.getByLabel('Ответ клиенту')).toHaveCount(0)
    await panel.getByRole('button', { name: 'Закрыть карточку тикета' }).click()
    await expect(other.getByLabel('Номер тикета')).toBeFocused()
  }
})

test('пустой результат фильтра: сброс клавиатурой возвращает карточки на 320/1920 px', async ({ page }) => {
  const id = forBrowser(seed.e2e_sets, 'тикеты').flow
  await signIn(page, seed.engineers[0])
  const board = page.getByRole('region', { name: 'Канбан-доска тикетов' })
  const field = board.getByLabel('Номер тикета')
  const category = board.getByLabel('Категория')
  const sla = board.getByRole('group', { name: 'Фильтр по SLA' })
  const assignee = board.getByRole('group', { name: 'Фильтр по исполнителю' })
  const slaAll = sla.getByRole('button', { name: /^Все/ })
  const assigneeAll = assignee.getByRole('button', { name: 'Все' })
  const matches = board.getByRole('status', { name: 'Результат фильтрации' })
  const reset = board.getByRole('button', { name: 'Сбросить фильтры' })
  const cards = board.locator('[data-ticket-open]')
  await expect(card(page, id)).toBeVisible()
  const originalCount = await cards.count()
  expect(originalCount).toBeGreaterThan(0)
  const originalSla = await slaAll.textContent()
  const noMatches = async () => {
    // Синтетические тикеты engineer seed имеют category=navigation; backend seed — maintenance.
    await category.selectOption('audio')
    await assignee.getByRole('button', { name: 'Мои' }).click()
    await sla.getByRole('button', { name: /^Просрочен/ }).click()
    await expect(cards).toHaveCount(0)
    await expect(matches).toContainText('Среди загруженных тикетов нет совпадений')
    await expect(board.getByText('Обращений пока нет')).toHaveCount(0)
  }
  const restore = async () => {
    await reset.focus()
    await page.keyboard.press('Enter')
    await expect(slaAll).toBeFocused()
    await expect(slaAll).toHaveAttribute('aria-pressed', 'true')
    await expect(assigneeAll).toHaveAttribute('aria-pressed', 'true')
    await expect(category).toHaveValue('all')
    await expect(slaAll).toHaveText(originalSla!)
    await expect(cards).toHaveCount(originalCount)
    await expect(matches).toHaveCount(0)
    await expect(field).toHaveValue(`#${id}`)
  }
  await field.fill(`#${id}`)
  for (const width of [320, 1920]) {
    await page.setViewportSize({ width, height: 900 })
    await noMatches()
    for (const control of [matches, reset]) {
      await expect(control).toBeInViewport({ ratio: 0.9 })
      const box = (await control.boundingBox())!
      expect(box.x).toBeGreaterThanOrEqual(0)
      expect(box.x + box.width).toBeLessThanOrEqual(width)
    }
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)
    await restore()
    await card(page, id).focus()
    await page.keyboard.press('Enter')
    const panel = page.getByRole('complementary', { name: `Карточка тикета #${id}` })
    await expect(panel.getByRole('heading', { name: new RegExp(`^Тикет #${id}`) })).toBeFocused()
    const ticketUrl = page.url()
    if (width === 1920) {
      // На широком экране доска остаётся рядом с открытым тикетом.
      await noMatches()
      await restore()
      await expect(panel).toBeVisible()
      expect(page.url()).toBe(ticketUrl)
    }
    await panel.getByRole('button', { name: 'Закрыть карточку тикета' }).click()
    await expect(card(page, id)).toBeFocused()
  }
})

test('ответ инженера: отдельный черновик, медленная отправка и повтор после потери ответа на 320/1920 px', async ({ page }) => {
  const id = forBrowser(seed.e2e_sets, 'тикеты').flow
  const token = await staffToken(seed.engineers[0])
  const ticket = await api<{ status: string; assigned_engineer_id: number | null }>('GET', `/tickets/${id}`, token)
  // При отдельном запуске fixture ещё не назначен; общий прогон оставляет его в работе.
  if (ticket.assigned_engineer_id === null) await api('POST', `/tickets/${id}/claim`, token)
  else if (ticket.status === 'resolved' || ticket.status === 'waiting_vendor') {
    await api('PATCH', `/tickets/${id}/status`, token, { status: 'in_progress' })
  }
  // CDP может не предоставить postData для событий перехваченных запросов.
  // Снимаем только body и ключ с исходного Request приложения перед настоящим fetch,
  // не изменяя запрос, ответ и авторизацию. Ответ первой попытки теряется ниже через route.abort.
  await page.addInitScript((ticketId) => {
    const path = `/v1/tickets/${ticketId}/messages`
    const original = window.fetch.bind(window)
    const requests: { body: string; client_request_id: string }[] = []
    const state = window as Window & { draftRequests?: typeof requests }
    state.draftRequests = requests
    window.fetch = async (input, init) => {
      if (input instanceof Request && input.method === 'POST' && new URL(input.url).pathname === path) {
        const { body, client_request_id } = await input.clone().json()
        requests.push({ body, client_request_id })
      }
      return original(input, init)
    }
  }, id)
  await signIn(page, seed.engineers[0])
  await card(page, id).click()
  const panel = page.getByRole('complementary', { name: `Карточка тикета #${id}` })
  const field = panel.getByLabel('Ответ клиенту')
  const send = panel.getByRole('button', { name: 'Отправить', exact: true })
  const chat = panel.getByRole('region', { name: 'Переписка' })
  const url = new RegExp(`/v1/tickets/${id}/messages$`)
  const pressSend = async () => {
    await send.focus()
    await page.keyboard.press('Enter')
  }
  const quickSend = async () => {
    await panel.getByRole('button', { name: 'Быстрые ответы' }).click()
    await panel.getByLabel('Поиск в базе знаний').fill('пробки')
    const quick = panel.getByRole('button', { name: `Отправить клиенту: ${seed.quick_reply_title}` })
    await quick.focus()
    const result = page.waitForResponse((response) =>
      response.request().method() === 'POST' && url.test(response.url()),
    )
    await page.keyboard.press('Enter')
    expect((await result).status()).toBe(201)
    await expect(quick).toHaveCount(0)
  }
  const checkBounds = async (width: number) => {
    for (const control of [field, send]) {
      await control.scrollIntoViewIfNeeded()
      await expect(control).toBeInViewport({ ratio: 0.9 })
      const box = (await control.boundingBox())!
      expect(box.x).toBeGreaterThanOrEqual(0)
      expect(box.x + box.width).toBeLessThanOrEqual(width)
    }
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)
  }

  await page.setViewportSize({ width: 320, height: 900 })
  const first = 'E2E: черновик до быстрого ответа'
  const second = 'E2E: новый черновик во время отправки'
  await field.fill(first)
  await checkBounds(320)
  await quickSend()
  await expect(field).toHaveValue(first)

  let release!: () => void
  const gate = new Promise<void>((resolve) => { release = resolve })
  await page.route(url, async (route) => {
    if (route.request().method() === 'POST') await gate
    await route.continue()
  })
  try {
    const started = page.waitForRequest((request) => request.method() === 'POST' && url.test(request.url()))
    await pressSend()
    await started
    await expect(send).toBeDisabled()
    await field.fill(second)
    await expect(field).toBeFocused()
    release()
    await expect(chat.getByText(first, { exact: true })).toBeVisible()
    await expect(send).toBeEnabled()
    await expect(field).toHaveValue(second)
  } finally {
    release()
    await page.unroute(url)
  }
  await pressSend()
  await expect(chat.getByText(second, { exact: true })).toBeVisible()
  await expect(field).toHaveValue('')

  await page.setViewportSize({ width: 1920, height: 900 })
  const retryBody = 'E2E: ответ сервера потерян, повтор без дубля'
  await field.fill(retryBody)
  await checkBounds(1920)
  // Сервер получает реальную запись; только ответ браузеру намеренно теряется.
  await page.route(url, async (route) => {
    if (route.request().method() !== 'POST') return route.continue()
    try {
      expect((await route.fetch()).status()).toBe(201)
    } finally {
      await route.abort()
    }
  })
  try {
    await pressSend()
    await expect(panel.getByText(/Нет соединения с сервером/)).toBeVisible()
    await expect(field).toHaveValue(retryBody)
  } finally {
    await page.unroute(url)
  }
  await quickSend()
  await expect(field).toHaveValue(retryBody)
  await pressSend()
  await expect(field).toHaveValue('')
  await expect(chat.getByText(retryBody, { exact: true })).toHaveCount(1)
  const requests = await page.evaluate(() =>
    (window as Window & { draftRequests?: { body: string; client_request_id: string }[] }).draftRequests ?? [],
  )
  expect(requests).toHaveLength(6)
  const retries = requests.filter((request) => request.body === retryBody)
  expect(retries).toHaveLength(2)
  expect(retries[0].client_request_id).toMatch(/^[0-9a-f-]{36}$/)
  expect(retries[0].client_request_id).toBe(retries[1].client_request_id)
  const messages = await api<{ items: { body: string }[] }>('GET', `/tickets/${id}/messages`, seed.client.access_token)
  for (const body of [first, second, retryBody]) {
    expect(messages.items.filter((message) => message.body === body)).toHaveLength(1)
  }
})
