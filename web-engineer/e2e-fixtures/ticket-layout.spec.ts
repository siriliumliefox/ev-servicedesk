import { expect, test } from '@playwright/test'

const route = '/#/tickets/1042'
const panelName = 'Карточка тикета #1042'
const boardName = 'Канбан-доска тикетов'

for (const width of [320, 390, 768, 1920]) {
  test(`заявка помещается и возвращает фокус при ${width} px`, async ({ page }) => {
    await page.setViewportSize({ width, height: 800 })
    await page.goto('/')
    const card = page.getByRole('button', { name: /^Тикет #1042,/ })
    const panel = page.getByRole('complementary', { name: panelName })
    const board = page.getByRole('region', { name: boardName })
    const close = panel.getByRole('button', { name: 'Закрыть карточку тикета' })

    await card.press('Enter')
    await expect(panel.getByRole('heading', { name: /^Тикет #1042/ })).toBeFocused()
    await expect(close).toBeInViewport({ ratio: 1 })
    if (width === 1920) await expect(board).toBeVisible()
    else await expect(board).toBeHidden()
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)

    const reply = panel.getByRole('textbox', { name: 'Ответ клиенту' })
    await reply.fill('Проверка ответа на узком экране')
    const send = panel.getByRole('button', { name: 'Отправить', exact: true })
    await send.scrollIntoViewIfNeeded()
    await expect(send).toBeInViewport({ ratio: 1 })
    await send.click()
    await expect(panel.getByText('Проверка ответа на узком экране')).toBeVisible()

    await page.keyboard.press('Escape')
    await expect(panel).toBeHidden()
    await expect(card).toBeFocused()

    await card.press('Enter')
    await close.click()
    await expect(card).toBeFocused()
  })
}

test('по прямой ссылке Escape возвращает фокус на доску', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 800 })
  await page.goto(route)
  const panel = page.getByRole('complementary', { name: panelName })
  await expect(panel.getByRole('heading', { name: /^Тикет #1042/ })).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(page.getByRole('region', { name: boardName })).toBeFocused()
})
