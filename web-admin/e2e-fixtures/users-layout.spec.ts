import { expect, test } from '@playwright/test'

for (const width of [320, 390, 768, 1920]) {
  test(`список и карточка пользователя при ${width} px`, async ({ page }) => {
    await page.setViewportSize({ width, height: 900 })
    await page.goto('/#/users')
    const engineers = page.getByRole('group', { name: 'Роль' }).getByRole('button', { name: 'Инженеры' })
    await expect(engineers).toBeVisible()
    await expect.soft(engineers).toBeInViewport({ ratio: 1 })
    await engineers.press('Enter')
    await expect(engineers).toHaveAttribute('aria-pressed', 'true')

    const first = page.getByRole('row').filter({ has: page.getByRole('cell', { name: 'Инженер', exact: true }) }).first()
    await expect(first).toBeVisible()
    await expect.soft.poll(() => page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)
    const list = page.getByRole('region', { name: 'Таблица пользователей', exact: true })
    await expect.soft(list).toHaveAttribute('tabindex', '0', { timeout: 1000 })
    await list.focus()
    await expect(list).toBeFocused()
    const user = first.getByRole('link')
    const path = await user.getAttribute('href')
    await user.press('Enter')
    await expect(page).toHaveURL(new RegExp(`${path}$`))
    await expect(page.getByRole('heading', { name: 'Нерешённые тикеты сотрудника' })).toBeVisible()
    const tickets = page.getByRole('region', { name: 'Таблица тикетов пользователя' })
    await expect(tickets.or(page.getByText('Нерешённых тикетов нет', { exact: true }))).toBeVisible()
    await expect.soft.poll(() => page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)
    await page.getByRole('button', { name: /К списку пользователей/ }).press('Enter')
    await expect(page.getByRole('searchbox', { name: 'Поиск по телефону' })).toBeVisible()
  })
}
