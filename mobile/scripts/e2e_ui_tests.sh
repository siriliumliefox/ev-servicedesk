#!/usr/bin/env bash
# Шаг UI E2E мобильного приложения внутри стека backend (команда после «--» scripts/integration_stack.sh):
# данные схемы агрегатов (глава 19), статьи поддержки (глава 20) и клиент центра уведомлений (глава 23), инженер
# на хосте в фоне (e2e_support.py answer) и integration_test на устройстве. Общий для iOS Simulator
# (mobile/scripts/e2e_ui.sh) и Android-эмулятора в CI (.github/workflows/mobile-ui-e2e.yml, ADR 0027 п. 4).
# Запуск: e2e_ui_tests.sh <устройство> [адрес хоста для устройства, по умолчанию 127.0.0.1; Android — 10.0.2.2]
# Окружение стека: API_BASE_URL, E2E_PHONE, E2E_SCHEME_PHONE, E2E_SUPPORT_PHONE, E2E_NOTIFY_PHONE, E2E_MEDIA_PHONE, E2E_CODE,
# E2E_JOB_RUNNER. Presigned URL MinIO для устройства — INTEGRATION_S3_PUBLIC при запуске стека.

set -euo pipefail

DEVICE="${1:?Укажите устройство flutter (-d)}"
HOST="${2:-127.0.0.1}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

(cd "$ROOT/backend" &&
  poetry run python scripts/seed_scheme_vehicles.py &&
  poetry run python scripts/e2e_support.py seed &&
  poetry run python scripts/e2e_support.py notify)
# Give the two commands independent process groups so cleanup also reaches
# their children. Use portable Bash job control (macOS ships Bash 3.2).
set -m
answer=
ui=
cleanup() {
  local pid attempt lingering
  for pid in "$answer" "$ui"; do
    if [[ -n "$pid" ]]; then kill -TERM -- "-$pid" 2>/dev/null || true; fi
  done
  # A child which ignores TERM must not keep this harness alive forever.
  for ((attempt=0; attempt<10; attempt++)); do
    lingering=false
    for pid in "$answer" "$ui"; do
      if [[ -n "$pid" ]] && kill -0 -- "-$pid" 2>/dev/null; then lingering=true; fi
    done
    "$lingering" || break
    sleep 0.1
  done
  for pid in "$answer" "$ui"; do
    if [[ -n "$pid" ]]; then kill -KILL -- "-$pid" 2>/dev/null || true; fi
  done
  for pid in "$answer" "$ui"; do
    if [[ -n "$pid" ]]; then wait "$pid" 2>/dev/null || true; fi
  done
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
(cd "$ROOT/backend" && exec poetry run python scripts/e2e_support.py answer) &
answer=$!

cd "$ROOT/mobile"
flutter test integration_test -d "$DEVICE" \
  --dart-define=API_BASE_URL="${API_BASE_URL/127.0.0.1/$HOST}" \
  --dart-define=E2E_PHONE="$E2E_PHONE" --dart-define=E2E_SCHEME_PHONE="$E2E_SCHEME_PHONE" \
  --dart-define=E2E_SUPPORT_PHONE="$E2E_SUPPORT_PHONE" --dart-define=E2E_NOTIFY_PHONE="$E2E_NOTIFY_PHONE" \
  --dart-define=E2E_MEDIA_PHONE="$E2E_MEDIA_PHONE" \
  --dart-define=E2E_CODE="$E2E_CODE" &
ui=$!

# Either failure stops the other command; both successes are required.
# 'wait -n' is not available on the Bash version shipped by macOS.
while [[ -n "$answer" || -n "$ui" ]]; do
  if [[ -n "$answer" ]] && ! kill -0 "$answer" 2>/dev/null; then
    wait "$answer"
    answer=
  fi
  if [[ -n "$ui" ]] && ! kill -0 "$ui" 2>/dev/null; then
    wait "$ui"
    ui=
  fi
  if [[ -n "$answer" || -n "$ui" ]]; then sleep 0.1; fi
done

# Run the additional Android acceptance only after the four original suites and the
# support responder have both succeeded. The existing job deadline still applies.
if [[ "$HOST" == 10.0.2.2 ]]; then
  bash "$ROOT/mobile/scripts/e2e_visit_acceptance.sh" "$DEVICE" &
  ui=$!
  wait "$ui"
  ui=
fi
