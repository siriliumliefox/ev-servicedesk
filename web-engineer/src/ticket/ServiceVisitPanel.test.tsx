import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { describe, expect, it, vi } from 'vitest'
import { PrototypeRepository } from '@ev-servicedesk/web-shared'
import App from '../App.tsx'
import { minskInstant } from './visitTime.ts'

const now = () => new Date('2026-10-10T12:00:00Z')

function setup() {
  const repo = new PrototypeRepository({ role: 'engineer', now })
  const user = userEvent.setup()
  render(<App repo={repo} now={now} />)
  const open = async (id: number) => {
    await user.click(await screen.findByRole('button', { name: new RegExp(`^Тикет #${id},`) }))
    return within(await screen.findByRole('complementary', { name: `Карточка тикета #${id}` }))
  }
  return { repo, user, open }
}

describe('карточка визита', () => {
  it('сначала явное создание, затем только согласованное время и последовательные этапы', async () => {
    const { repo, user, open } = setup()
    const panel = await open(1042)
    await user.click(await panel.findByText(/Визит в сервис — не создан/))
    const visit = within(panel.getByRole('region', { name: 'Карточка визита' }))
    const ensure = vi.spyOn(repo, 'ensureServiceVisit')
    expect(ensure).not.toHaveBeenCalled()
    await user.click(visit.getByRole('button', { name: 'Создать карточку визита' }))
    const time = await visit.findByLabelText('Согласованное время (Europe/Minsk)')
    expect(ensure).toHaveBeenCalledTimes(1)
    fireEvent.change(time, { target: { value: '2026-10-12T10:00' } })
    const agree = visit.getByRole('button', { name: 'Подтвердить согласованное время' })
    expect(agree).toBeDisabled()
    await user.click(visit.getByLabelText('Дата и время согласованы с клиентом'))
    await user.click(agree)
    expect(await visit.findByText(/Согласованное время: 2026-10-12 10:00/)).toBeInTheDocument()
    expect((await repo.getServiceVisit(1042)).scheduled_start_at).toBe('2026-10-12T07:00:00.000Z')
    for (const [label, state] of [
      ['Автомобиль принят', 'arrived'], ['Начать работы', 'in_service'],
      ['Готов к выдаче', 'ready_for_pickup'], ['Завершить визит', 'completed'],
    ]) {
      await user.click(await visit.findByRole('button', { name: label }))
      await waitFor(async () => expect((await repo.getServiceVisit(1042)).state).toBe(state))
    }
    expect(await visit.findByRole('status')).toHaveTextContent('Визит завершён')
    expect((await repo.getTicket(1042)).status).toBe('in_progress')
    expect(panel.getByLabelText('Ответ клиенту')).toBeEnabled()
  })

  it('конфликт версии перечитывает карточку, оставляя несохранённую дату', async () => {
    const { repo, user, open } = setup()
    const initial = await repo.ensureServiceVisit(1042)
    const scheduled = await repo.updateServiceVisit(1042, { version: initial.version, action: 'schedule', scheduled_start_at: '2026-10-12T07:00:00Z' })
    const panel = await open(1042)
    await user.click(await panel.findByText(/Визит в сервис — Время согласовано/))
    const visit = within(panel.getByRole('region', { name: 'Карточка визита' }))
    const time = visit.getByLabelText('Новое согласованное время (Europe/Minsk)')
    fireEvent.change(time, { target: { value: '2026-10-14T11:00' } })
    await user.click(visit.getByLabelText('Дата и время согласованы с клиентом'))
    await repo.updateServiceVisit(1042, { version: scheduled.version, action: 'reschedule', scheduled_start_at: '2026-10-13T07:00:00Z' })
    await user.click(visit.getByRole('button', { name: 'Сохранить согласованный перенос' }))
    expect(await visit.findByText(/Согласованное время: 2026-10-13 10:00/)).toBeInTheDocument()
    expect(visit.getByRole('alert')).toHaveTextContent('Карточка визита изменилась')
    expect(time).toHaveValue('2026-10-14T11:00')
    expect(visit.getByLabelText('Дата и время согласованы с клиентом')).not.toBeChecked()
    expect((await repo.getServiceVisit(1042)).version).toBe(3)
  })

  it.each(['agreement', 'cancel'] as const)('опрос новой версии требует повторного подтверждения: %s', async (approval) => {
    const { repo, user, open } = setup()
    const initial = await repo.ensureServiceVisit(1042)
    const scheduled = await repo.updateServiceVisit(1042, { version: initial.version, action: 'schedule', scheduled_start_at: '2026-10-12T07:00:00Z' })
    const interval = vi.spyOn(window, 'setInterval')
    try {
      const panel = await open(1042)
      await user.click(await panel.findByText(/Визит в сервис — Время согласовано/))
      const visit = within(panel.getByRole('region', { name: 'Карточка визита' }))
      const time = visit.getByLabelText('Новое согласованное время (Europe/Minsk)')
      fireEvent.change(time, { target: { value: '2026-10-14T11:00' } })
      if (approval === 'agreement') {
        await user.click(visit.getByLabelText('Дата и время согласованы с клиентом'))
        expect(visit.getByRole('button', { name: 'Сохранить согласованный перенос' })).toBeEnabled()
      } else {
        await user.click(visit.getByRole('button', { name: 'Отменить визит' }))
        expect(screen.getByRole('dialog', { name: 'Отменить визит?' })).toBeInTheDocument()
      }
      const updated = await repo.updateServiceVisit(1042, { version: scheduled.version, action: 'reschedule', scheduled_start_at: '2026-10-13T07:00:00Z' })
      const write = vi.spyOn(repo, 'updateServiceVisit')
      const tick = interval.mock.calls.find(([, delay]) => delay === 30_000)?.[0]
      expect(typeof tick).toBe('function')
      await act(async () => { (tick as () => void)() })
      expect(await visit.findByText(/Согласованное время: 2026-10-13 10:00/)).toBeInTheDocument()
      expect(visit.getByText(/Карточка визита обновилась/)).toBeInTheDocument()
      expect(time).toHaveValue('2026-10-14T11:00')
      expect(visit.getByLabelText('Дата и время согласованы с клиентом')).not.toBeChecked()
      expect(screen.queryByRole('dialog', { name: 'Отменить визит?' })).toBeNull()
      await user.click(visit.getByRole('button', { name: 'Сохранить согласованный перенос' }))
      expect(write).not.toHaveBeenCalled()
      if (approval === 'agreement') {
        await user.click(visit.getByLabelText('Дата и время согласованы с клиентом'))
        await user.click(visit.getByRole('button', { name: 'Сохранить согласованный перенос' }))
        expect(write).toHaveBeenCalledExactlyOnceWith(1042, { version: updated.version, action: 'reschedule', scheduled_start_at: '2026-10-14T08:00:00.000Z' })
      } else {
        await user.click(visit.getByRole('button', { name: 'Отменить визит' }))
        const dialog = within(screen.getByRole('dialog', { name: 'Отменить визит?' }))
        expect(write).not.toHaveBeenCalled()
        await user.click(dialog.getByRole('button', { name: 'Отменить визит' }))
        expect(write).toHaveBeenCalledExactlyOnceWith(1042, { version: updated.version, action: 'cancel' })
      }
    } finally {
      interval.mockRestore()
    }
  })

  it('в очереди и чужом тикете не запрашивает карточку, после claim появляется действие', async () => {
    const { repo, user, open } = setup()
    const get = vi.spyOn(repo, 'getServiceVisit')
    const foreign = await open(1050)
    await foreign.findByLabelText('Ответ клиенту')
    expect(get).not.toHaveBeenCalled()
    await user.click(foreign.getByRole('button', { name: 'Закрыть карточку тикета' }))
    const queued = await open(1056)
    await queued.findByLabelText('Ответ клиенту')
    expect(get).not.toHaveBeenCalled()
    await user.click(queued.getByRole('button', { name: 'Взять в работу' }))
    await queued.findByText(/Визит в сервис — не создан/)
    expect(get).toHaveBeenCalledWith(1056)
  })

  it('явная отмена очищает время; решённый тикет не позволяет изменять визит', async () => {
    const { repo, user, open } = setup()
    const initial = await repo.ensureServiceVisit(1042)
    await repo.updateServiceVisit(1042, { version: initial.version, action: 'schedule', scheduled_start_at: '2026-10-12T07:00:00Z' })
    const panel = await open(1042)
    await user.click(await panel.findByText(/Визит в сервис — Время согласовано/))
    const visit = within(panel.getByRole('region', { name: 'Карточка визита' }))
    await user.click(visit.getByRole('button', { name: 'Отменить визит' }))
    const dialog = within(screen.getByRole('dialog', { name: 'Отменить визит?' }))
    await user.click(dialog.getByRole('button', { name: 'Отменить визит' }))
    expect(await visit.findByRole('status')).toHaveTextContent('Визит отменён')
    expect(await repo.getServiceVisit(1042)).toMatchObject({ state: 'cancelled', scheduled_start_at: null })
    await user.click(panel.getByRole('button', { name: 'Решено' }))
    expect(await visit.findByText(/Визит доступен для чтения/)).toBeInTheDocument()
    expect(visit.queryByRole('button', { name: 'Создать карточку визита' })).toBeNull()
  })

  it('преобразует местное время Минска, не принимая невозможную дату', () => {
    expect(minskInstant('2026-12-25T13:40')).toBe('2026-12-25T10:40:00.000Z')
    expect(minskInstant('2026-02-31T12:00')).toBeNull()
    expect(minskInstant('')).toBeNull()
  })
})
