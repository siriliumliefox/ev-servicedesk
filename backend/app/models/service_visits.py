"""Operational visit state; appointments are not inferred from tickets."""

from datetime import datetime
from enum import StrEnum

from sqlalchemy import BigInteger, CheckConstraint, DateTime, ForeignKey, Integer, String, func
from sqlalchemy.orm import Mapped, mapped_column

from app.models.base import Base, IdMixin


class VisitState(StrEnum):
    PENDING = "pending"
    SCHEDULED = "scheduled"
    ARRIVED = "arrived"
    IN_SERVICE = "in_service"
    READY_FOR_PICKUP = "ready_for_pickup"
    COMPLETED = "completed"
    CANCELLED = "cancelled"


class ServiceVisit(IdMixin, Base):
    __tablename__ = "service_visit"
    __table_args__ = (
        CheckConstraint(
            "state IN ('pending', 'scheduled', 'arrived', 'in_service', "
            "'ready_for_pickup', 'completed', 'cancelled')",
            name="state",
        ),
        CheckConstraint("version >= 1", name="version"),
        CheckConstraint(
            "(state IN ('pending', 'cancelled') AND scheduled_start_at IS NULL)"
            " OR (state NOT IN ('pending', 'cancelled') AND scheduled_start_at IS NOT NULL)",
            name="schedule",
        ),
    )
    ticket_id: Mapped[int] = mapped_column(
        BigInteger, ForeignKey("ticket.id", ondelete="RESTRICT"), nullable=False, unique=True
    )
    state: Mapped[str] = mapped_column(String(20), nullable=False)
    version: Mapped[int] = mapped_column(Integer, nullable=False)
    scheduled_start_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, server_default=func.clock_timestamp()
    )

    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, server_default=func.clock_timestamp()
    )


class ServiceVisitEvent(Base):
    """Internal immutable-by-API audit; no message text or customer contact data."""

    __tablename__ = "service_visit_event"
    visit_id: Mapped[int] = mapped_column(
        BigInteger, ForeignKey("service_visit.id", ondelete="RESTRICT"), primary_key=True
    )
    version: Mapped[int] = mapped_column(Integer, primary_key=True)
    actor_id: Mapped[int] = mapped_column(
        BigInteger, ForeignKey("app_user.id", ondelete="RESTRICT"), nullable=False, index=True
    )
    action: Mapped[str] = mapped_column(String(20), nullable=False)
    state: Mapped[str] = mapped_column(String(20), nullable=False)
    scheduled_start_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, server_default=func.clock_timestamp()
    )
