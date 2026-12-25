"""Internal readiness probe: no data changes or dependency details in responses."""

from collections.abc import Callable
from threading import Lock

import anyio
from redis import Redis
from sqlalchemy import text

from app.core.config import SAFE_ENVIRONMENTS, Settings
from app.core.db import SessionScope
from app.core.storage import ObjectStorage


class Readiness:
    """At most one dependency probe per app, even if its waiting request is cancelled.

    A deadline bounds the HTTP response, not the underlying blocking driver call.
    The worker owns the lock until the call actually finishes; a later request
    cannot start another dependency check while that worker is still running.
    """

    def __init__(self) -> None:
        self._lock = Lock()

    def _run(
        self,
        settings: Settings,
        session_scope: Callable[[], SessionScope],
        redis: Callable[[], Redis],
        storage: Callable[[], ObjectStorage],
    ) -> bool:
        if not self._lock.acquire(blocking=False):
            return False
        try:
            with session_scope()() as db:
                if db.execute(text("SELECT 1")).scalar_one() != 1:
                    return False
            if redis().ping() is not True:
                return False
            # Match startup policy: local/test may be run without S3.
            if settings.environment not in SAFE_ENVIRONMENTS:
                storage().check_bucket()
            return True
        except Exception:
            # Dependency errors can contain credentials and connection details.
            return False
        finally:
            self._lock.release()

    async def check(
        self,
        settings: Settings,
        session_scope: Callable[[], SessionScope],
        redis: Callable[[], Redis],
        storage: Callable[[], ObjectStorage],
        *,
        timeout_seconds: float = 2.0,
    ) -> bool:
        if self._lock.locked():
            return False
        with anyio.move_on_after(timeout_seconds):
            return await anyio.to_thread.run_sync(
                self._run,
                settings,
                session_scope,
                redis,
                storage,
                abandon_on_cancel=True,
            )
        return False
