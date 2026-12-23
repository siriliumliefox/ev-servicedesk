"""Сценарии Notifications Service (Глава 15, ADR 0019).

Публикация — одна транзакция: уведомление, снимок аудитории (`notification_recipient`) и
исходящая очередь (`notification_delivery` на каждый активный токен получателя). После COMMIT
worker будится сигналом Redis (`Outbox.wake`); потерянный сигнал подхватит опрос очереди.
Аудитория и очередь заполняются `INSERT ... SELECT` — без выборки клиентов в память.
"""

from dataclasses import dataclass
from datetime import UTC, date, datetime

from sqlalchemy import (
    BigInteger,
    ColumnElement,
    Select,
    exists,
    func,
    insert,
    literal,
    or_,
    select,
    tuple_,
    update,
)
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, aliased

from app.core.db import constraint_name, get_by_id, is_db_id, is_db_text
from app.core.errors import ApiError, field_error
from app.core.time import today_in_business_tz
from app.domain.auth.tokens import lock_user
from app.domain.notifications.outbox import Outbox
from app.domain.vehicles import access
from app.domain.vehicles.service import VEHICLE_OUT
from app.models import (
    AppUser,
    FirmwareRelease,
    Notification,
    NotificationDelivery,
    NotificationRecipient,
    PdConsent,
    PushToken,
    ServiceVisit,
    Ticket,
    Vehicle,
    VehicleModel,
)
from app.models.enums import NotificationType, UserRole
from app.models.notifications import PUSH_TOKEN_MAX_LENGTH

PUBLISHED_TYPES = (NotificationType.FIRMWARE, NotificationType.NEWS, NotificationType.PROMO)


def _now() -> datetime:
    return datetime.now(UTC)


# ---------- Push-токены (ADR 0019 п. 8) ----------


def _lock_eligible_receiver(db: Session, user_id: int) -> None:
    """Блокирует пользователя (как отзыв согласия) и требует права на уведомления."""
    lock_user(db, user_id)
    if db.scalar(select(AppUser.id).where(AppUser.id == user_id, *eligible_client())) is None:
        db.rollback()
        raise ApiError(
            422,
            "PD_CONSENT_REQUIRED",
            "Уведомления недоступны без согласия на обработку персональных данных",
        )


def register_token(db: Session, user: AppUser, token: str) -> None:
    """POST /push-tokens: свой токен — обновить; чужой (сменили аккаунт) — перепривязать.

    Активная строка токена блокируется; в гонке двух регистраций одного токена вторая
    упирается в `uq_push_token_token_active` и повторяет попытку уже с найденной строкой.

    Токен регистрирует только клиент, которому положены уведомления (`eligible_client`):
    без действующего согласия ПД — 422 PD_CONSENT_REQUIRED (ревью главы 17, ADR 0021 п. 5).
    Проверка — под блокировкой пользователя, как отзыв согласия: параллельный отзыв не
    оставит активный токен.
    """
    for _ in range(2):
        _lock_eligible_receiver(db, user.id)
        current = db.scalars(
            select(PushToken)
            .where(PushToken.token == token, PushToken.revoked_at.is_(None))
            .with_for_update()
        ).one_or_none()
        if current is not None and current.user_id == user.id:
            current.updated_at = _now()  # отметка «устройство живо»; триггер выставит своё
            db.commit()
            return
        if current is not None:
            current.revoked_at = _now()
        db.add(PushToken(user_id=user.id, token=token))
        try:
            db.commit()
            return
        except IntegrityError as exc:
            db.rollback()
            if constraint_name(exc) != "uq_push_token_token_active":
                raise
    raise ApiError(409, "PUSH_TOKEN_CONFLICT", "Токен регистрируется одновременно — повторите")


def revoke_token(db: Session, user: AppUser, token: str) -> None:
    """DELETE /push-tokens/{token}: только свой активный токен, иначе 404.

    Токен, которого не может быть в столбце, — 404 без запроса к БД (ZAP-1, глава 25).
    """
    not_found = ApiError(404, "PUSH_TOKEN_NOT_FOUND", "Токен не найден")
    if not is_db_text(token, PUSH_TOKEN_MAX_LENGTH):
        raise not_found
    revoked = db.execute(
        update(PushToken)
        .where(
            PushToken.token == token,
            PushToken.user_id == user.id,
            PushToken.revoked_at.is_(None),
        )
        .values(revoked_at=func.now())
    ).rowcount
    if not revoked:
        raise not_found
    db.commit()


def revoke_all_tokens(db: Session, user_id: int) -> None:
    """Отзыв согласия ПД: все токены пользователя (без COMMIT — в транзакции вызывающего)."""
    db.execute(
        update(PushToken)
        .where(PushToken.user_id == user_id, PushToken.revoked_at.is_(None))
        .values(revoked_at=func.now())
    )


def active_tokens(db: Session, user_id: int) -> list[PushToken]:
    return list(
        db.scalars(
            select(PushToken)
            .where(PushToken.user_id == user_id, PushToken.revoked_at.is_(None))
            .order_by(PushToken.id)
        )
    )


# ---------- Аудитория (ADR 0019 п. 3, 4, 18) ----------


def eligible_client() -> list[ColumnElement[bool]]:
    """Активный клиент с действующим согласием ПД — единственный, кто получает уведомления."""
    consent = exists(
        select(PdConsent.id).where(
            PdConsent.user_id == AppUser.id, PdConsent.withdrawn_at.is_(None)
        )
    )
    return [AppUser.role == UserRole.CLIENT, AppUser.is_available, consent]


def _owners(model_id: int, firmware: FirmwareRelease | None) -> Select:
    """Владельцы неудалённых авто модели; для прошивки — с более ранней или неизвестной."""
    stmt = select(Vehicle.user_id).where(Vehicle.vehicle_model_id == model_id, Vehicle.is_active)
    if firmware is not None:
        current = aliased(FirmwareRelease)
        stmt = stmt.outerjoin(current, current.id == Vehicle.current_firmware_release_id).where(
            or_(
                current.id.is_(None),
                tuple_(current.released_at, current.id)
                < tuple_(literal(firmware.released_at), literal(firmware.id, BigInteger)),
            )
        )
    return stmt


def audience_stmt(model_id: int | None, firmware: FirmwareRelease | None) -> Select:
    """id клиентов аудитории: все клиенты (model_id = None) или владельцы авто модели."""
    stmt = select(AppUser.id).where(*eligible_client())
    if model_id is not None:
        stmt = stmt.where(AppUser.id.in_(_owners(model_id, firmware)))
    return stmt


@dataclass(frozen=True)
class Target:
    """Проверенная цель публикации."""

    type: NotificationType
    model: VehicleModel | None
    firmware: FirmwareRelease | None


def resolve_target(
    db: Session,
    type_: NotificationType,
    target_vehicle_model_id: int | None,
    firmware_release_id: int | None,
    *,
    for_publish: bool = False,
) -> Target:
    """Проверки createNotification и previewNotificationAudience (ADR 0019 п. 4, 6).

    Релиз с уже опубликованным уведомлением — 409 (#105, №6): `createFirmwareRelease` уведомляет
    владельцев сам, ручная публикация прошивки — только для релиза без уведомления (заведённого
    не через API). `for_publish` — строка релиза под FOR UPDATE: две ручные публикации одного
    релиза идут по очереди, и вторая видит первую.
    """
    if type_ is NotificationType.SERVICE_VISIT_READY:
        raise field_error(
            "type", "NOTIFICATION_TYPE_RESERVED", "Уведомление о визите создаёт система"
        )
    if type_ is NotificationType.MAINTENANCE:
        raise field_error(
            "type",
            "NOTIFICATION_TYPE_RESERVED",
            "Напоминания о ТО создаёт система, публиковать их нельзя",
        )
    model = None
    if target_vehicle_model_id is not None:
        model = db.get(VehicleModel, target_vehicle_model_id)
        if model is None:
            raise field_error(
                "target_vehicle_model_id", "VEHICLE_MODEL_NOT_FOUND", "Модель не найдена"
            )
    if type_ is not NotificationType.FIRMWARE:
        if firmware_release_id is not None:
            raise field_error(
                "firmware_release_id",
                "FIRMWARE_RELEASE_NOT_ALLOWED",
                "Релиз прошивки указывается только для уведомления о прошивке",
            )
        return Target(type_, model, None)
    if firmware_release_id is None:
        raise field_error(
            "firmware_release_id", "FIRMWARE_RELEASE_REQUIRED", "Укажите релиз прошивки"
        )
    firmware = (
        db.get(FirmwareRelease, firmware_release_id, with_for_update=for_publish)
        if is_db_id(firmware_release_id)
        else None
    )
    if firmware is None:
        raise field_error(
            "firmware_release_id", "FIRMWARE_RELEASE_NOT_FOUND", "Релиз прошивки не найден"
        )
    if model is not None and model.id != firmware.vehicle_model_id:
        raise field_error(
            "firmware_release_id",
            "FIRMWARE_MODEL_MISMATCH",
            "Релиз относится к другой модели",
        )
    # Конфликт — после проверок запроса (422): сначала исправить запрос, потом — повтор.
    notified = select(Notification.id).where(Notification.firmware_release_id == firmware.id)
    if db.scalar(notified.limit(1)) is not None:
        raise ApiError(
            409,
            "FIRMWARE_ALREADY_NOTIFIED",
            "Об этом релизе прошивки уведомление уже опубликовано",
        )
    return Target(type_, db.get_one(VehicleModel, firmware.vehicle_model_id), firmware)


@dataclass(frozen=True)
class AudienceSize:
    recipients: int
    devices: int


def preview_audience(db: Session, target: Target) -> AudienceSize:
    """POST /notifications/audience-preview: ничего не пишет (ADR 0019 п. 12, U-45)."""
    users = audience_stmt(target.model.id if target.model else None, target.firmware).subquery()
    recipients = db.scalar(select(func.count()).select_from(users)) or 0
    devices = (
        db.scalar(
            select(func.count(PushToken.id)).where(
                PushToken.user_id.in_(select(users.c.id)), PushToken.revoked_at.is_(None)
            )
        )
        or 0
    )
    return AudienceSize(recipients, devices)


# ---------- Публикация ----------


def enqueue(db: Session, notification: Notification, users: Select) -> None:
    """Снимок аудитории и строки очереди на активные токены (без COMMIT)."""
    nid = literal(notification.id, BigInteger)
    db.execute(
        insert(NotificationRecipient).from_select(
            ["notification_id", "user_id"], select(nid, users.subquery().c.id)
        )
    )
    recipients = select(NotificationRecipient.user_id).where(
        NotificationRecipient.notification_id == notification.id
    )
    db.execute(
        insert(NotificationDelivery).from_select(
            ["notification_id", "push_token_id"],
            select(nid, PushToken.id).where(
                PushToken.user_id.in_(recipients), PushToken.revoked_at.is_(None)
            ),
        )
    )


def _publish(db: Session, outbox: Outbox, target: Target, message: str) -> Notification:
    notification = Notification(
        type=target.type,
        target_vehicle_model_id=target.model.id if target.model else None,
        firmware_release_id=target.firmware.id if target.firmware else None,
        message=message,
    )
    db.add(notification)
    db.flush()
    enqueue(db, notification, audience_stmt(notification.target_vehicle_model_id, target.firmware))
    db.commit()
    outbox.wake()
    return notification


def publish(db: Session, outbox: Outbox, target: Target, message: str) -> Notification:
    """POST /notifications (admin): публикация новости, акции или прошивки."""
    return _publish(db, outbox, target, message)


# ---------- Приватное уведомление о готовности визита ----------

READY_VISIT_MESSAGE = "Автомобиль готов к выдаче"


def record_visit_ready(db: Session, visit: ServiceVisit, vehicle_id: int) -> None:
    """Вызывается только внутри транзакции перехода: без commit, push или outbox."""
    # Не берём новую блокировку пользователя после тикета и авто:
    # анонимизация захватывает app_user -> ticket -> vehicle. Читаем допустимость SQL-снимком;
    # ранее созданная строка снова проверяется при чтении ленты и отметке о прочтении.
    owner_id = db.scalar(
        select(AppUser.id)
        .join(Vehicle, Vehicle.user_id == AppUser.id)
        .where(Vehicle.id == vehicle_id, Vehicle.is_active, *eligible_client())
    )
    if owner_id is None:
        return
    notification = Notification(
        type=NotificationType.SERVICE_VISIT_READY,
        service_visit_id=visit.id,
        message=READY_VISIT_MESSAGE,
    )
    db.add(notification)
    db.flush()
    db.add(NotificationRecipient(notification_id=notification.id, user_id=owner_id))


# ---------- Лента клиента ----------


def _visible_visit_ticket(user_id: int) -> Select:
    # Correlate only with the outer notification; joins use a separate query scope.
    return (
        select(Ticket.id)
        .select_from(ServiceVisit)
        .join(Ticket, Ticket.id == ServiceVisit.ticket_id)
        .join(Vehicle, Vehicle.id == Ticket.vehicle_id)
        .join(AppUser, AppUser.id == Vehicle.user_id)
        .where(
            ServiceVisit.id == Notification.service_visit_id,
            Vehicle.owned_active(user_id),
            *eligible_client(),
        )
        .correlate(Notification)
    )


def feed_stmt(user: AppUser, *, include_service_visit_ready: bool = False) -> Select:
    ready = Notification.type == NotificationType.SERVICE_VISIT_READY
    if include_service_visit_ready:
        visible_ticket = _visible_visit_ticket(user.id)
        ticket_id = visible_ticket.scalar_subquery()
        visibility = or_(~ready, visible_ticket.exists())
    else:
        ticket_id = literal(None, type_=BigInteger)
        visibility = ~ready
    return (
        select(Notification, NotificationRecipient.read_at, ticket_id)
        .join(NotificationRecipient, NotificationRecipient.notification_id == Notification.id)
        .where(NotificationRecipient.user_id == user.id, visibility)
        .order_by(NotificationRecipient.created_at.desc(), Notification.id.desc())
    )


def _recipient(
    db: Session, user: AppUser, notification_id: int, *, for_opened: bool = False
) -> NotificationRecipient:
    not_found = ApiError(404, "NOTIFICATION_NOT_FOUND", "Уведомление не найдено")
    if not is_db_id(notification_id):
        raise not_found
    ready = Notification.type == NotificationType.SERVICE_VISIT_READY
    visibility = ~ready if for_opened else or_(~ready, _visible_visit_ticket(user.id).exists())
    row = db.scalars(
        select(NotificationRecipient)
        .join(Notification, Notification.id == NotificationRecipient.notification_id)
        .where(
            NotificationRecipient.notification_id == notification_id,
            NotificationRecipient.user_id == user.id,
            visibility,
        )
        .with_for_update(of=NotificationRecipient)
    ).one_or_none()
    if row is None:
        raise not_found
    return row


def mark_read(db: Session, user: AppUser, notification_id: int) -> None:
    """PATCH /notifications/{id}/read: первое прочтение сохраняется."""
    row = _recipient(db, user, notification_id)
    if row.read_at is None:
        row.read_at = _now()
    db.commit()


def mark_opened(db: Session, user: AppUser, notification_id: int, token: str) -> None:
    """POST /notifications/{id}/opened: opened_at доставки на это устройство и read_at."""
    row = _recipient(db, user, notification_id, for_opened=True)
    now = _now()
    if row.read_at is None:
        row.read_at = now
    db.execute(
        update(NotificationDelivery)
        .where(
            NotificationDelivery.notification_id == notification_id,
            NotificationDelivery.opened_at.is_(None),
            NotificationDelivery.push_token_id.in_(
                select(PushToken.id).where(PushToken.user_id == user.id, PushToken.token == token)
            ),
        )
        .values(opened_at=now)
    )
    db.commit()


# ---------- Лента публикаций (admin) ----------


@dataclass(frozen=True)
class DeliveryStats:
    recipients: int
    delivered: int
    failed: int
    opened: int
    read: int


def published_stmt(type_: NotificationType | None, target_vehicle_model_id: int | None) -> Select:
    stmt = (
        select(Notification)
        .where(Notification.type.in_(PUBLISHED_TYPES))
        .order_by(Notification.created_at.desc(), Notification.id.desc())
    )
    if type_ is not None:
        stmt = stmt.where(Notification.type == type_)
    if target_vehicle_model_id is not None:
        stmt = stmt.where(Notification.target_vehicle_model_id == target_vehicle_model_id)
    return stmt


def delivery_stats(db: Session, ids: list[int]) -> dict[int, DeliveryStats]:
    """Счётчики страницы публикаций — два агрегирующих запроса на всю страницу."""
    if not ids:
        return {}
    recipients = {
        nid: (total, read)
        for nid, total, read in db.execute(
            select(
                NotificationRecipient.notification_id,
                func.count(),
                func.count(NotificationRecipient.read_at),
            )
            .where(NotificationRecipient.notification_id.in_(ids))
            .group_by(NotificationRecipient.notification_id)
        )
    }
    deliveries = {
        nid: (delivered, failed, opened)
        for nid, delivered, failed, opened in db.execute(
            select(
                NotificationDelivery.notification_id,
                func.count(NotificationDelivery.delivered_at),
                func.count(NotificationDelivery.failed_at),
                func.count(NotificationDelivery.opened_at),
            )
            .where(NotificationDelivery.notification_id.in_(ids))
            .group_by(NotificationDelivery.notification_id)
        )
    }
    stats = {}
    for nid in ids:
        total, read = recipients.get(nid, (0, 0))
        delivered, failed, opened = deliveries.get(nid, (0, 0, 0))
        stats[nid] = DeliveryStats(total, delivered, failed, opened, read)
    return stats


# ---------- Прошивки (ADR 0019 п. 4) ----------


def list_firmware_stmt(vehicle_model_id: int | None) -> Select:
    stmt = select(FirmwareRelease).order_by(
        FirmwareRelease.released_at.desc(), FirmwareRelease.id.desc()
    )
    if vehicle_model_id is not None:
        stmt = stmt.where(FirmwareRelease.vehicle_model_id == vehicle_model_id)
    return stmt


FIRMWARE_CALL_TO_ACTION = "Запишитесь на обновление в сервисном центре."


def firmware_message(model: VehicleModel, version: str) -> str:
    """Текст уведомления о прошивке (#113, ADR 0033): тема и призыв записаться — две строки, как у
    новостей. Шаблон — в описании createFirmwareRelease контракта; по нему же строит предпросмотр
    админ-панель (web-shared `firmwareMessage`), так что клиент видит то, что видел администратор.
    """
    return f"Доступна прошивка {version} для {model.brand} {model.model}\n{FIRMWARE_CALL_TO_ACTION}"


def create_firmware_release(
    db: Session,
    outbox: Outbox,
    vehicle_model_id: int,
    version: str,
    released_at: date,
    today: date | None = None,
) -> FirmwareRelease:
    """POST /firmware-releases (admin): релиз и уведомление владельцам — одной транзакцией."""
    today = today or today_in_business_tz()
    model = db.get(VehicleModel, vehicle_model_id) if is_db_id(vehicle_model_id) else None
    if model is None:
        raise field_error("vehicle_model_id", "VEHICLE_MODEL_NOT_FOUND", "Модель не найдена")
    if released_at > today:
        raise field_error("released_at", "RELEASED_AT_IN_FUTURE", "Дата выпуска в будущем")
    release = FirmwareRelease(vehicle_model_id=model.id, version=version, released_at=released_at)
    db.add(release)
    try:
        db.flush()
    except IntegrityError as exc:
        db.rollback()
        if constraint_name(exc) != "uq_firmware_release_vehicle_model_id_version":
            raise
        raise field_error(
            "version", "FIRMWARE_VERSION_EXISTS", "Такая версия прошивки модели уже есть"
        ) from exc
    _publish(
        db,
        outbox,
        Target(NotificationType.FIRMWARE, model, release),
        firmware_message(model, version),
    )
    return release


def set_vehicle_firmware(
    db: Session, user: AppUser, vehicle_id: int, firmware_release_id: int
) -> Vehicle:
    """PATCH /vehicles/{id}/firmware (engineer/admin): доступ — как у записи работ (ADR 0014).

    Уведомлений не создаёт; ответ — авто с моделью и версией прошивки после COMMIT.
    """
    vehicle = access.for_change(db, user, vehicle_id).vehicle
    release = get_by_id(db, FirmwareRelease, firmware_release_id)
    if release is None or release.vehicle_model_id != vehicle.vehicle_model_id:
        raise field_error(
            "firmware_release_id",
            "FIRMWARE_RELEASE_NOT_FOUND",
            "Релиз прошивки этой модели не найден",
        )
    vehicle.current_firmware_release_id = release.id
    db.commit()
    return db.get_one(Vehicle, vehicle.id, options=VEHICLE_OUT, populate_existing=True)
