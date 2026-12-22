const minskClock = new Intl.DateTimeFormat('sv-SE', {
  timeZone: 'Europe/Minsk', year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
})
export const formatMinsk = (date: Date) => minskClock.format(date).replace(' ', 'T')

/** В Минске сейчас UTC+03:00. Проверяем обратное отображение в IANA-зоне, чтобы
 * при изменении правил зоны не сохранить ошибочно интерпретированное время. */
export function minskInstant(value: string): string | null {
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/.test(value)) return null
  const date = new Date(value + ':00+03:00')
  return Number.isFinite(date.getTime()) && formatMinsk(date) === value ? date.toISOString() : null
}

