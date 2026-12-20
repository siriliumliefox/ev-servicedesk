import { expect, test } from '@playwright/test'

for (const width of [320, 390, 768, 1920]) {
  test(`дашборд и навигация с клавиатуры при ${width} px`, async ({ page }) => {
    await page.setViewportSize({ width, height: 900 })
    await page.goto('/')
    await expect(page.getByRole('heading', { name: 'Тикеты', exact: true })).toBeVisible()

    const custom = page.getByRole('button', { name: 'Свой период' })
    await expect(custom).toBeInViewport({ ratio: 1 })
    await custom.press('Enter')
    await expect(page.getByLabel('С', { exact: true })).toBeInViewport({ ratio: 1 })
    await expect(page.getByRole('heading', { name: 'Тикеты', exact: true })).toBeVisible()
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width)

    const nav = page.getByRole('navigation', { name: 'Разделы админ-панели' })
    const rules = nav.getByRole('link', { name: 'Регламенты ТО' })
    await rules.press('Enter')
    await expect(rules).toHaveAttribute('aria-current', 'page')
    await expect(page.getByRole('heading', { name: 'Админ-панель · Регламенты ТО' })).toBeFocused()

    await nav.getByRole('link', { name: 'Дашборд' }).press('Enter')
    await expect(page.getByRole('heading', { name: 'Админ-панель · Дашборд' })).toBeFocused()
  })
}
