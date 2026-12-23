"""Structured service lifecycle. Ticket and vehicle permissions remain authoritative."""

from datetime import UTC, datetime
from enum import StrEnum

from sqlalchemy import Select, select
from sqlalchemy.orm import Session

from app.core.db import is_db_id
from app.core.errors import ApiError, field_error, forbidden
from app.core.time import BUSINESS_TZ
from app.domain.notifications.service import record_visit_ready
from app.domain.tickets import access as ticket_access
from app.models import AppUser, ServiceVisit, ServiceVisitEvent, Ticket, Vehicle
from app.models.enums import TicketStatus, UserRole
from app.models.service_visits import VisitState


class VisitAction(StrEnum):
    SCHEDULE = "schedule"
    RESCHEDULE = "reschedule"
    ARRIVE = "arrive"
    START_WORK = "start_work"
    READY_FOR_PICKUP = "ready_for_pickup"
    COMPLETE = "complete"
    CANCEL = "cancel"


TRANSITIONS = {
    (VisitState.PENDING, VisitAction.SCHEDULE): VisitState.SCHEDULED,
    (VisitState.SCHEDULED, VisitAction.RESCHEDULE): VisitState.SCHEDULED,
    (VisitState.SCHEDULED, VisitAction.ARRIVE): VisitState.ARRIVED,
    (VisitState.ARRIVED, VisitAction.START_WORK): VisitState.IN_SERVICE,
    (VisitState.IN_SERVICE, VisitAction.READY_FOR_PICKUP): VisitState.READY_FOR_PICKUP,
    (VisitState.READY_FOR_PICKUP, VisitAction.COMPLETE): VisitState.COMPLETED,
    (VisitState.PENDING, VisitAction.CANCEL): VisitState.CANCELLED,
    (VisitState.SCHEDULED, VisitAction.CANCEL): VisitState.CANCELLED,
}
SCHEDULE_ACTIONS = {VisitAction.SCHEDULE, VisitAction.RESCHEDULE}


def _not_found() -> ApiError:
    return ApiError(404, "NOT_FOUND", "Карточка визита не найдена")


def _visible_visits(user: AppUser) -> Select[tuple[ServiceVisit]]:
    stmt = (
        select(ServiceVisit)
        .join(Ticket, Ticket.id == ServiceVisit.ticket_id)
        .join(Vehicle, Vehicle.id == Ticket.vehicle_id)
        .where(ticket_access.visible(user))
    )
    if user.role is UserRole.ENGINEER:
        # The unassigned ticket queue never confers access to visit data.
        stmt = stmt.where(Ticket.assigned_engineer_id == user.id)
    if user.role is UserRole.CLIENT:
        stmt = stmt.where(Vehicle.owned_active(user.id))
    return stmt


def list_owner_visits(user: AppUser) -> Select[tuple[ServiceVisit]]:
    return _visible_visits(user).order_by(ServiceVisit.created_at.desc(), ServiceVisit.id.desc())


def get(db: Session, user: AppUser, ticket_id: int) -> ServiceVisit:
    if not is_db_id(ticket_id):
        raise _not_found()
    visit = db.scalar(_visible_visits(user).where(ServiceVisit.ticket_id == ticket_id))
    if visit is None:
        raise _not_found()
    return visit


def _lock_writable_ticket(db: Session, user: AppUser, ticket_id: int) -> Ticket:
    if user.role is not UserRole.ENGINEER:
        raise forbidden()
    if not is_db_id(ticket_id):
        raise _not_found()
    # NO KEY UPDATE serializes writers and reassign/resolve, but does not block the
    # KEY SHARE from a maintenance history FK insert already holding the vehicle lock.
    ticket = db.scalar(
        select(Ticket)
        .where(Ticket.id == ticket_id, Ticket.assigned_engineer_id == user.id)
        .with_for_update(of=Ticket, key_share=True)
        .execution_options(populate_existing=True)
    )
    if ticket is None:
        raise _not_found()
    # Match the vehicle deletion/transfer lock used by legacy ticket creation.
    active = db.scalar(
        select(Vehicle.id)
        .where(Vehicle.id == ticket.vehicle_id, Vehicle.is_active)
        .with_for_update(read=True, of=Vehicle)
    )
    if active is None:
        raise _not_found()
    if ticket.status is TicketStatus.RESOLVED:
        raise ticket_access.ticket_resolved()
    return ticket


def _find(db: Session, ticket_id: int) -> ServiceVisit | None:
    return db.scalar(
        select(ServiceVisit)
        .where(ServiceVisit.ticket_id == ticket_id)
        .execution_options(populate_existing=True)
    )


def _save(
    db: Session,
    user: AppUser,
    visit: ServiceVisit,
    action: str,
    *,
    notify_vehicle_id: int | None = None,
) -> ServiceVisit:
    # Refresh the timestamp assigned by the database while both locks are held.
    # Version remains the authoritative ordering, independent of clock adjustments.
    db.flush()
    db.refresh(visit)
    db.add(
        ServiceVisitEvent(
            visit_id=visit.id,
            version=visit.version,
            actor_id=user.id,
            created_at=visit.updated_at,
            action=action,
            state=visit.state,
            scheduled_start_at=visit.scheduled_start_at,
        )
    )
    if notify_vehicle_id is not None:
        record_visit_ready(db, visit, notify_vehicle_id)
    db.commit()
    return visit


def ensure(db: Session, user: AppUser, ticket_id: int) -> ServiceVisit:
    _lock_writable_ticket(db, user, ticket_id)
    existing = _find(db, ticket_id)
    if existing is not None:
        return existing
    visit = ServiceVisit(ticket_id=ticket_id, state=VisitState.PENDING, version=1)
    db.add(visit)
    return _save(db, user, visit, "create")


def update(
    db: Session,
    user: AppUser,
    ticket_id: int,
    version: int,
    action: VisitAction,
    scheduled_start_at: datetime | None,
) -> ServiceVisit:
    ticket = _lock_writable_ticket(db, user, ticket_id)
    visit = _find(db, ticket_id)
    if visit is None:
        raise _not_found()
    if visit.version != version:
        raise ApiError(
            409,
            "VISIT_VERSION_STALE",
            "Карточка визита изменилась — обновите её",
            details={"current_version": visit.version},
        )
    target = TRANSITIONS.get((VisitState(visit.state), action))
    if target is None:
        raise ApiError(409, "VISIT_INVALID_TRANSITION", "Этот переход для этапа визита недоступен")
    if action in SCHEDULE_ACTIONS:
        if scheduled_start_at is None:
            raise field_error("scheduled_start_at", "VALIDATION_ERROR", "Укажите время в будущем")
        try:
            utc_start = scheduled_start_at.astimezone(UTC)
            utc_start.astimezone(BUSINESS_TZ)
        except (OverflowError, ValueError):
            raise field_error(
                "scheduled_start_at", "VALIDATION_ERROR", "Дата выходит за допустимые пределы"
            ) from None
        if utc_start <= datetime.now(UTC):
            raise field_error("scheduled_start_at", "VALIDATION_ERROR", "Укажите время в будущем")
        visit.scheduled_start_at = utc_start
    elif scheduled_start_at is not None:
        raise field_error(
            "scheduled_start_at", "VALIDATION_ERROR", "Время допустимо только при записи"
        )
    if action is VisitAction.CANCEL:
        # Prior confirmed date remains in the previous version of the internal audit only.
        visit.scheduled_start_at = None
    visit.state = target
    visit.version += 1
    notify_vehicle_id = ticket.vehicle_id if action is VisitAction.READY_FOR_PICKUP else None
    return _save(db, user, visit, action.value, notify_vehicle_id=notify_vehicle_id)
