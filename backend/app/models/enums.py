"""Стабильные наборы значений — нативные PostgreSQL ENUM (ADR 0003).

Значения совпадают с enum в docs/openapi.yaml; расширяемые справочники
(aggregate_type) — отдельные таблицы, а не ENUM.
"""

import enum

from sqlalchemy import Enum


class UserRole(enum.StrEnum):
    CLIENT = "client"
    ENGINEER = "engineer"
    ADMIN = "admin"


# Сотрудники (вход по паролю, работа с тикетами) — единое множество ролей персонала.
STAFF_ROLES = frozenset({UserRole.ENGINEER, UserRole.ADMIN})


class TicketCategory(enum.StrEnum):
    NAVIGATION = "navigation"
    AUDIO = "audio"
    SIM = "sim"
    APP_CRASH = "app_crash"
    MAINTENANCE = "maintenance"


class TicketStatus(enum.StrEnum):
    NEW = "new"
    IN_PROGRESS = "in_progress"
    WAITING_VENDOR = "waiting_vendor"
    RESOLVED = "resolved"


class AttachmentType(enum.StrEnum):
    PHOTO = "photo"
    VIDEO = "video"


class KbArticleType(enum.StrEnum):
    GUIDE = "guide"
    TROUBLESHOOTING = "troubleshooting"


class NotificationType(enum.StrEnum):
    FIRMWARE = "firmware"
    MAINTENANCE = "maintenance"
    NEWS = "news"
    PROMO = "promo"
    SERVICE_VISIT_READY = "service_visit_ready"


class MaintenanceReminderKind(enum.StrEnum):
    """Вид напоминания о ТО (ADR 0019 п. 6): остаток ≤ N — «скоро», красный — «просрочено»."""

    DUE_SOON = "due_soon"
    OVERDUE = "overdue"


class MaintenanceRecordKind(enum.StrEnum):
    """Вид записи истории ТО (ADR 0023 п. 2): замена агрегата сбрасывает выработку, работа — нет."""

    REPLACEMENT = "replacement"
    WORK = "work"


def pg_enum(enum_cls: type[enum.StrEnum], name: str) -> Enum:
    """ENUM, хранящий value ("in_progress"), а не имя члена ("IN_PROGRESS")."""
    return Enum(
        enum_cls,
        name=name,
        values_callable=lambda members: [m.value for m in members],
        validate_strings=True,
    )


PG_ENUMS: dict[str, type[enum.StrEnum]] = {
    "user_role": UserRole,
    "ticket_category": TicketCategory,
    "ticket_status": TicketStatus,
    "attachment_type": AttachmentType,
    "kb_article_type": KbArticleType,
    "notification_type": NotificationType,
    "maintenance_reminder_kind": MaintenanceReminderKind,
    "maintenance_record_kind": MaintenanceRecordKind,
}
