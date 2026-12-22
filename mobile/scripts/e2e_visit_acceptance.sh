#!/usr/bin/env bash
# Explicit opt-in; from repository root with a local backend image and a booted Android emulator:
# scripts/integration_stack.sh backend:integration -- bash mobile/scripts/e2e_visit_acceptance.sh emulator-5554
# Does not start the support responder or join the four existing automatically discovered tests.
set -euo pipefail

DEVICE="${1:?Укажите Android-эмулятор flutter (-d)}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
(cd "$ROOT/backend" && poetry run python scripts/e2e_visit_seed.py)
cd "$ROOT/mobile"
exec flutter test integration_test/service_visit_acceptance.dart -d "$DEVICE" \
  --dart-define=API_BASE_URL="${API_BASE_URL/127.0.0.1/10.0.2.2}" \
  --dart-define=E2E_VISIT_PHONE="$E2E_VISIT_PHONE" \
  --dart-define=E2E_CODE="$E2E_CODE"
