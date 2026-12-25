# EV-ServiceDesk

Service Desk система с модулем «Цифровой паспорт автомобиля» для владельцев
электромобилей (Zeekr, BYD, Li Auto). Заказчик — ООО «ЕТСавтоГомель».

Разработка ведётся по [мастер-чек-листу](docs/MASTER_CHECKLIST.md) (28 глав, 5 блоков).
Подтверждённое состояние и история — [PROJECT_STATUS.md](docs/PROJECT_STATUS.md).

## Структура репозитория

| Папка | Технологии | Назначение |
|---|---|---|
| `backend/` | Python 3.12, FastAPI, PostgreSQL, Redis, SQLAlchemy, Alembic, S3 | API, Auth, автомобили и ТО, заявки и чат, визиты, база знаний, уведомления, аналитика |
| `web-engineer/` | React 19, TypeScript, Vite, Tailwind | Очередь обращений, карточка автомобиля и заявки, переписка, быстрые ответы, этапы визита |
| `web-admin/` | React 19, TypeScript, Vite, Tailwind | Пользователи, база знаний, регламенты ТО, публикации, аналитика |
| `web-shared/` | npm workspace | Общие компоненты, API-клиент, дизайн-система |
| `mobile/` | Flutter | Гараж и цифровой паспорт, история ТО, обучение, поддержка, вложения, визиты, уведомления |
| `system-e2e/` | Playwright | Сквозные межролевые проверки |
| `deploy/` | Docker Compose, nginx, PostgreSQL, pgBackRest, мониторинг | Стек развёртывания, отката и восстановления |
| `docs/` | OpenAPI, ERD, DDL, ADR, отчёты | Требования, контракты, инструкции и доказательства проверок |

## Платформы и готовность

iPhone (iOS) — основная платформа; Android собирается и тестируется на эмуляторе в CI,
macOS — среда разработки (не входит в DoD, см. [mobile/README.md](mobile/README.md)).
Сборка iOS без подписи в CI не является проверкой установленного приложения на физическом iPhone.

Срез на 25.12.2026 (develop `c1b7496`): код, CI и регрессионные прогоны подтверждены;
удалённый staging-сервер не подтверждён, production-релиз не выполнен.
Глава 26 (инфраструктура) остаётся частично завершённой, главы 27 (бета-пилот)
и 28 (релиз) не начаты. См. подробности и ссылки на прогоны в PROJECT_STATUS.md.

## Настройка рабочей среды

[docs/MACOS_SETUP.md](docs/MACOS_SETUP.md) — первоначальная настройка MacBook Pro
(Apple Silicon), инструментов и репозитория. Для существующего клона не нужно заново
создавать репозиторий или окружения. Версии инструментов и команды проверок — также в `AGENTS.md`.

## Быстрый старт (локально)

### Backend

Из корня репозитория (только для локальной разработки с тестовыми данными):

```bash
test -f .env || cp .env.example .env
docker compose up -d
cd backend
poetry install
poetry run alembic upgrade head
poetry run uvicorn app.main:app --reload
```

В отдельном терминале, из `backend/`: `poetry run pytest`.
Для полного сценария с worker'ами и тестовыми данными см. интеграционный стек
`scripts/integration_stack.sh` и инструкции в [mobile/README.md](mobile/README.md).

### Web (инженер/админ)

Из корня; команды запуска — в отдельных терминалах:

```bash
npm ci
npm run dev -w web-engineer
npm run dev -w web-admin
```

Без `VITE_API_BASE_URL` работают прототипы на фикстурах. Для подключения живого локального API:

```bash
VITE_API_BASE_URL=/v1 EV_API_PROXY=http://127.0.0.1:8000 npm run dev -w web-engineer
VITE_API_BASE_URL=/v1 EV_API_PROXY=http://127.0.0.1:8000 npm run dev -w web-admin
```

### Mobile

```bash
cd mobile
flutter pub get
flutter analyze
flutter test
flutter run
```

Без `API_BASE_URL` приложение показывает прототип. Для реального API передайте
`--dart-define=API_BASE_URL=<адрес backend без /v1>`.
На физическом iPhone адрес MacBook в локальной сети требует доступного MacBook и API;
локальный тестовый стенд не является круглосуточным сервером.
Инструкции для iOS, Android, push и проверок — в [mobile/README.md](mobile/README.md).

## Контракт API

`docs/openapi.yaml` — источник истины (OpenAPI 3.0.3, версия API **1.19.0** на указанном срезе).
`docs/EV_ServiceDesk_SwaggerUI.html` — интерактивная документация (работает офлайн).

Версия 1.0.0 — замороженная исходная точка; последующие изменения v1 должны
сохранять совместимость по ADR 0007.

```bash
npm run mock        # mock-сервер Prism: http://localhost:4010 (любой Bearer-токен)
npm run lint:api    # Spectral (.spectral.yaml)
npm run test:mock   # smoke-тест mock-сервера клиентом web-shared
npm run gen:api     # типы web-shared/src/api/schema.ts из openapi.yaml
```

Клиент для веб-панелей: `createApiClient` из `@ev-servicedesk/web-shared`.

## Окружения и секреты

[docs/ENVIRONMENTS.md](docs/ENVIRONMENTS.md) — модель local → staging → production (ADR 0008),
разделение секретов, настройка GitHub Environments с явным одобрением перед production.
Зелёный CI или cd-staging не означает, что удалённый сервер настроен или приложение доступно клиентам.

## Ветвление и код-ревью

[CONTRIBUTING.md](CONTRIBUTING.md) — git-flow, процесс PR, текущая политика ревью.
