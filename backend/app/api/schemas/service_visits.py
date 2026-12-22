"""Structured visit API; no customer contact or internal audit data."""

from datetime import UTC
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, field_validator

from app.api.pagination import PaginationMeta
from app.core.time import BUSINESS_TZ
from app.domain.service_visits.service import VisitAction
from app.models import ServiceVisit
from app.models.service_visits import VisitState


class VisitUpdateRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    version: Annotated[int, Field(ge=1, le=2_147_483_647, strict=True)]
    action: VisitAction
    scheduled_start_at: AwareDatetime | None = None

    @field_validator("scheduled_start_at", mode="before")
    @classmethod
    def require_date_time_string(cls, value: object) -> object:
        if value is not None and (not isinstance(value, str) or "T" not in value):
            raise ValueError("Укажите дату и время по RFC 3339 со смещением")
        return value


class ServiceVisitOut(BaseModel):
    ticket_id: int
    state: VisitState
    version: int
    scheduled_start_at: AwareDatetime | None
    service_timezone: Literal["Europe/Minsk"]
    created_at: AwareDatetime
    updated_at: AwareDatetime


class ServiceVisitList(BaseModel):
    items: list[ServiceVisitOut]
    meta: PaginationMeta


def visit_out(visit: ServiceVisit) -> ServiceVisitOut:
    return ServiceVisitOut(
        ticket_id=visit.ticket_id,
        state=VisitState(visit.state),
        version=visit.version,
        scheduled_start_at=(
            visit.scheduled_start_at.astimezone(UTC) if visit.scheduled_start_at else None
        ),
        service_timezone=BUSINESS_TZ.key,
        created_at=visit.created_at.astimezone(UTC),
        updated_at=visit.updated_at.astimezone(UTC),
    )
