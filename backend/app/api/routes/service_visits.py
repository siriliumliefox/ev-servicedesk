"""Additive visit routes; legacy tickets and booking payloads are unchanged."""

from fastapi import APIRouter

from app.api.deps import ALL_ROLES, CurrentUser, DbDep, rbac
from app.api.pagination import PageDep, paginate
from app.api.routes.tickets import TicketId
from app.api.schemas.service_visits import (
    ServiceVisitList,
    ServiceVisitOut,
    VisitUpdateRequest,
    visit_out,
)
from app.domain.service_visits import service
from app.models.enums import UserRole

router = APIRouter(tags=["Service Visits"])


@router.get("/service-visits", operation_id="listServiceVisits", **rbac(UserRole.CLIENT))
def list_visits(db: DbDep, user: CurrentUser, page: PageDep) -> ServiceVisitList:
    visits, meta = paginate(db, service.list_owner_visits(user), page)
    return ServiceVisitList(items=[visit_out(v) for v in visits], meta=meta)


@router.get("/tickets/{ticketId}/visit", operation_id="getServiceVisit", **rbac(*ALL_ROLES))
def get_visit(ticket_id: TicketId, db: DbDep, user: CurrentUser) -> ServiceVisitOut:
    return visit_out(service.get(db, user, ticket_id))


@router.put(
    "/tickets/{ticketId}/visit", operation_id="ensureServiceVisit", **rbac(UserRole.ENGINEER)
)
def ensure_visit(ticket_id: TicketId, db: DbDep, user: CurrentUser) -> ServiceVisitOut:
    return visit_out(service.ensure(db, user, ticket_id))


@router.patch(
    "/tickets/{ticketId}/visit", operation_id="updateServiceVisit", **rbac(UserRole.ENGINEER)
)
def update_visit(
    ticket_id: TicketId, body: VisitUpdateRequest, db: DbDep, user: CurrentUser
) -> ServiceVisitOut:
    return visit_out(
        service.update(db, user, ticket_id, body.version, body.action, body.scheduled_start_at)
    )
