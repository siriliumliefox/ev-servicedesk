"""Internal readiness is not liveness, API contract or a full service acceptance test."""

import asyncio
from collections.abc import Iterator
from contextlib import contextmanager
from threading import Event
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app.core.config import Settings
from app.core.db import get_session_scope
from app.core.readiness import Readiness
from app.core.redis import get_redis
from app.core.storage import get_storage
from app.main import create_app


def _settings(environment: str = "test") -> Settings:
    # Synthetic staging settings satisfy existing environment validation; no real providers.
    return Settings(
        _env_file=None,
        environment=environment,
        jwt_secret="test-jwt-" * 4,
        sms_code_secret="test-sms-" * 4,
        s3_access_key="test-key",
        s3_secret_key="test-secret",
        sms_provider="fake",
        push_provider="fake",
    )


class Dependencies:
    def __init__(self) -> None:
        self.db = Mock()
        self.db.execute.return_value.scalar_one.return_value = 1
        self.redis = Mock()
        self.redis.ping.return_value = True
        self.storage = Mock()
        self.closed = 0

    @contextmanager
    def scope(self) -> Iterator[Mock]:
        try:
            yield self.db
        finally:
            self.closed += 1

    def session_scope(self):
        return self.scope

    def redis_client(self):
        return self.redis

    def storage_client(self):
        return self.storage

    def install(self, app) -> None:
        app.dependency_overrides.update(
            {
                get_session_scope: self.session_scope,
                get_redis: self.redis_client,
                get_storage: self.storage_client,
            }
        )


def test_staging_ready_uses_existing_dependencies_and_excludes_route_from_contract():
    deps = Dependencies()
    app = create_app(_settings("staging"))
    deps.install(app)
    with TestClient(app) as client:
        # Startup checks the bucket once; readiness checks it again.
        response = client.get("/ready")
        assert response.status_code == 200
        assert response.json() == {"status": "ready"}
        assert response.headers["cache-control"] == "no-store"
        assert "/ready" not in app.openapi()["paths"]
        deps.db.execute.assert_called_once()
        assert str(deps.db.execute.call_args.args[0]) == "SELECT 1"
        assert deps.closed == 1
        deps.redis.ping.assert_called_once_with()
        assert deps.storage.check_bucket.call_count == 2


@pytest.mark.parametrize("dependency", ["db", "redis", "storage"])
def test_failed_dependency_is_not_ready_but_process_remains_alive(dependency):
    deps = Dependencies()
    app = create_app(_settings("staging"))
    deps.install(app)
    with TestClient(app) as client:
        # Fail after successful startup (including the existing S3 startup check).
        if dependency == "db":
            deps.db.execute.side_effect = RuntimeError("sensitive connection details")
        elif dependency == "redis":
            deps.redis.ping.side_effect = RuntimeError("sensitive connection details")
        else:
            deps.storage.check_bucket.side_effect = RuntimeError("sensitive connection details")
        response = client.get("/ready")
        assert response.status_code == 503
        assert response.json() == {"status": "not_ready"}
        assert response.headers["cache-control"] == "no-store"
        health = client.get("/health")
        assert health.status_code == 200
        assert health.json() == {"status": "ok", "environment": "staging"}
        assert deps.closed == 1


@pytest.mark.parametrize("environment", ["local", "test"])
def test_optional_storage_in_development_does_not_change_startup_policy(environment):
    deps = Dependencies()
    deps.storage.check_bucket.side_effect = RuntimeError("unavailable")
    app = create_app(_settings(environment))
    deps.install(app)
    with TestClient(app) as client:
        assert client.get("/ready").json() == {"status": "ready"}
        deps.storage.check_bucket.assert_not_called()


def test_false_redis_reply_is_not_ready():
    deps = Dependencies()
    deps.redis.ping.return_value = False
    app = create_app(_settings())
    deps.install(app)
    with TestClient(app) as client:
        assert client.get("/ready").status_code == 503


@pytest.mark.parametrize("cancel_request", [False, True])
def test_probe_timeout_or_cancellation_does_not_release_worker_lock(cancel_request):
    async def scenario() -> None:
        deps = Dependencies()
        readiness = Readiness()
        entered = Event()
        release = Event()

        def held_query(*_):
            entered.set()
            assert release.wait(5), "test must release the probe"
            return deps.db.execute.return_value

        deps.db.execute.side_effect = held_query

        async def check(timeout_seconds: float) -> bool:
            return await readiness.check(
                _settings(),
                deps.session_scope,
                deps.redis_client,
                deps.storage_client,
                timeout_seconds=timeout_seconds,
            )

        pending = asyncio.create_task(check(2))
        try:
            assert await asyncio.to_thread(entered.wait, 1)
            if cancel_request:
                pending.cancel()
                with pytest.raises(asyncio.CancelledError):
                    await pending
            else:
                # The dependency is still held; the caller must finish independently.
                assert await asyncio.wait_for(pending, 3) is False
            assert not release.is_set()
            assert await check(1) is False
            assert deps.db.execute.call_count == 1
        finally:
            release.set()
            # Wait for the worker itself to release the lock, not the abandoned request.
            assert await asyncio.to_thread(readiness._lock.acquire, True, 2)
            readiness._lock.release()
        deps.db.execute.side_effect = None
        assert await check(2) is True
        assert deps.db.execute.call_count == 2

    asyncio.run(scenario())
