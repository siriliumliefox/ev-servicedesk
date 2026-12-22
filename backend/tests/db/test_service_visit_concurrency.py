"""Visit writes serialize on the same ticket across separate PostgreSQL sessions."""

from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from threading import Barrier

from sqlalchemy import delete, select, text
from sqlalchemy.orm import Session

from app.core.errors import ApiError
from app.domain.service_visits import service
from app.models import AppUser, ServiceVisit, ServiceVisitEvent, Ticket, Vehicle
from tests.db.factories import make_model, make_ticket, make_user, make_vehicle


def test_parallel_create_and_schedule(migrated_engine):
    with migrated_engine.begin() as conn:
        engineer_id = make_user(conn, "engineer")
        owner_id = make_user(conn)
        model_id = make_model(conn)
        vehicle_id = make_vehicle(conn, user_id=owner_id, model_id=model_id)
        ticket_id = make_ticket(
            conn, vehicle_id=vehicle_id, assigned_engineer_id=engineer_id, status="in_progress"
        )

    def parallel(call):
        start = Barrier(2)

        def worker(n):
            with Session(migrated_engine, expire_on_commit=False) as db:
                user = db.get(AppUser, engineer_id)
                start.wait(timeout=10)
                try:
                    return call(db, user, n)
                except ApiError as exc:
                    return exc.code

        with ThreadPoolExecutor(max_workers=2) as pool:
            return list(pool.map(worker, (1, 2)))

    try:
        assert parallel(lambda db, user, _: service.ensure(db, user, ticket_id).version) == [1, 1]

        def schedule(db, user, n):
            start = datetime.now(UTC) + timedelta(days=n)
            return service.update(
                db, user, ticket_id, 1, service.VisitAction.SCHEDULE, start
            ).version

        results = parallel(schedule)
        assert results.count(2) == results.count("VISIT_VERSION_STALE") == 1
        with Session(migrated_engine) as db:
            visit = db.scalar(select(ServiceVisit).where(ServiceVisit.ticket_id == ticket_id))
            events = db.scalars(
                select(ServiceVisitEvent)
                .where(ServiceVisitEvent.visit_id == visit.id)
                .order_by(ServiceVisitEvent.version)
            ).all()
            assert [(e.version, e.action) for e in events] == [(1, "create"), (2, "schedule")]
            assert events[-1].scheduled_start_at == visit.scheduled_start_at
    finally:
        with migrated_engine.begin() as conn:
            # Transactional DDL for synthetic fixture cleanup only (as in ticket concurrency).
            conn.execute(
                text(
                    "ALTER TABLE service_visit_event DISABLE TRIGGER "
                    "trg_service_visit_event_append_only"
                )
            )
            conn.execute(
                delete(ServiceVisitEvent).where(
                    ServiceVisitEvent.visit_id.in_(
                        select(ServiceVisit.id).where(ServiceVisit.ticket_id == ticket_id)
                    )
                )
            )
            conn.execute(
                text(
                    "ALTER TABLE service_visit_event ENABLE TRIGGER "
                    "trg_service_visit_event_append_only"
                )
            )
            conn.execute(delete(ServiceVisit).where(ServiceVisit.ticket_id == ticket_id))
            conn.execute(delete(Ticket).where(Ticket.id == ticket_id))
            conn.execute(delete(Vehicle).where(Vehicle.id == vehicle_id))
            conn.execute(text("DELETE FROM vehicle_model WHERE id = :id"), {"id": model_id})
            conn.execute(delete(AppUser).where(AppUser.id.in_([owner_id, engineer_id])))
