"""Visit writes serialize on the same ticket across separate PostgreSQL sessions."""

from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, date, datetime, timedelta
from threading import Barrier, Event

from sqlalchemy import delete, event, select, text
from sqlalchemy.orm import Session

from app.core.errors import ApiError
from app.domain.service_visits import service
from app.domain.vehicles import access as vehicle_access
from app.domain.vehicles import service as vehicle_service
from app.models import AppUser, MaintenanceRecord, ServiceVisit, ServiceVisitEvent, Ticket, Vehicle
from tests.db.factories import make_model, make_ticket, make_user, make_vehicle


def test_parallel_create_and_schedule(migrated_engine, monkeypatch):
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

        # Reproduce Vehicle NO KEY UPDATE held by the legacy work record while
        # the visit already holds Ticket and is about to request Vehicle SHARE.
        vehicle_locked = Event()
        visit_acquired_ticket = Event()
        actual_for_change = vehicle_access.for_change

        def pause_under_vehicle_lock(db, user, vehicle_id):
            basis = actual_for_change(db, user, vehicle_id)
            vehicle_locked.set()
            assert visit_acquired_ticket.wait(timeout=10)
            return basis

        def signal_visit_vehicle_query(conn, cursor, statement, params, context, executemany):
            if "FOR SHARE OF vehicle" in statement:
                visit_acquired_ticket.set()

        monkeypatch.setattr(vehicle_access, "for_change", pause_under_vehicle_lock)

        def create_work():
            with Session(migrated_engine, expire_on_commit=False) as db:
                user = db.get(AppUser, engineer_id)
                record = vehicle_service.create_maintenance_record(
                    db,
                    user,
                    vehicle_id,
                    aggregate_type_code=None,
                    performed_at=date(2026, 1, 1),
                    mileage_at_service=0,
                    description="Синтетическая запись ТО",
                )
                return record.ticket_id

        def reschedule_visit():
            assert vehicle_locked.wait(timeout=10)
            with migrated_engine.connect() as conn:
                event.listen(conn, "before_cursor_execute", signal_visit_vehicle_query)
                with Session(bind=conn, expire_on_commit=False) as db:
                    user = db.get(AppUser, engineer_id)
                    visit = service.update(
                        db,
                        user,
                        ticket_id,
                        2,
                        service.VisitAction.RESCHEDULE,
                        datetime.now(UTC) + timedelta(days=3),
                    )
                    return visit.version

        with ThreadPoolExecutor(max_workers=2) as pool:
            work = pool.submit(create_work)
            reschedule = pool.submit(reschedule_visit)
            assert work.result(timeout=15) == ticket_id
            assert reschedule.result(timeout=15) == 3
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
            conn.execute(delete(MaintenanceRecord).where(MaintenanceRecord.ticket_id == ticket_id))
            conn.execute(delete(Ticket).where(Ticket.id == ticket_id))
            conn.execute(delete(Vehicle).where(Vehicle.id == vehicle_id))
            conn.execute(text("DELETE FROM vehicle_model WHERE id = :id"), {"id": model_id})
            conn.execute(delete(AppUser).where(AppUser.id.in_([owner_id, engineer_id])))
