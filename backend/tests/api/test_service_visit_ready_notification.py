"""Private in-app visit notifications on an authenticated PostgreSQL-backed API."""

from datetime import UTC, datetime, timedelta

import pytest
from sqlalchemy import select

from app.domain.notifications import service as notifications
from app.domain.notifications.outbox import Outbox
from app.domain.service_visits import service as visits
from app.models import (
    AppUser,
    Notification,
    NotificationDelivery,
    NotificationRecipient,
    ServiceVisitEvent,
)
from app.models.enums import NotificationType, UserRole
from tests.api.conftest import API, add_vehicle, error_code
from tests.api.ticket_support import claim, create


@pytest.fixture
def ready_world(client, as_client, as_staff):
    owner = as_client("+375294840001")
    other = as_client("+375294840002")
    staff, _ = as_staff("+375294840003")
    admin, _ = as_staff("+375294840004", UserRole.ADMIN)
    vehicle = add_vehicle(client, owner)
    ticket = create(client, owner, vehicle["id"], description="Визит на сервис")
    tid = ticket["id"]
    claim(client, staff, tid)
    path = f"{API}/tickets/{tid}/visit"
    assert client.put(path, headers=staff).status_code == 200
    start = datetime.now(UTC) + timedelta(days=1)
    for version, action, extra in [
        (1, "schedule", {"scheduled_start_at": start.isoformat()}),
        (2, "arrive", {}),
        (3, "start_work", {}),
    ]:
        response = client.patch(
            path, headers=staff, json={"version": version, "action": action} | extra
        )
        assert response.status_code == 200, response.text
    return owner, other, staff, admin, vehicle, tid, path


def ready_count(db):
    return len(
        db.scalars(
            select(Notification.id).where(Notification.type == NotificationType.SERVICE_VISIT_READY)
        ).all()
    )


def test_visit_only_on_transition_opt_in_and_no_push(client, ready_world, db, monkeypatch):
    owner, other, staff, admin, vehicle, tid, path = ready_world
    token = "synthetic-ready-test-device"
    assert (
        client.post(f"{API}/push-tokens", headers=owner, json={"token": token}).status_code == 201
    )
    assert ready_count(db) == 0
    news = client.post(
        f"{API}/notifications", headers=admin, json={"type": "news", "message": "Старая лента"}
    )
    assert news.status_code == 201
    legacy = client.get(f"{API}/notifications?page_size=1", headers=owner).json()
    staff_before = client.get(f"{API}/notifications/published", headers=admin).json()
    assert legacy["meta"]["total_items"] == 1
    assert "ticket_id" not in legacy["items"][0]

    def unexpected_push(*_args):
        pytest.fail("The in-app visit event must not signal the push outbox")

    monkeypatch.setattr(Outbox, "wake", unexpected_push)
    body = {"version": 4, "action": "ready_for_pickup"}
    reply = client.patch(path, headers=staff, json=body)
    assert reply.status_code == 200 and reply.json()["state"] == "ready_for_pickup"
    assert error_code(client.patch(path, headers=staff, json=body)) == "VISIT_VERSION_STALE"
    assert (
        error_code(client.patch(path, headers=staff, json=body | {"version": 5}))
        == "VISIT_INVALID_TRANSITION"
    )
    assert ready_count(db) == 1

    assert client.get(f"{API}/notifications?page_size=1", headers=owner).json() == legacy
    assert (
        client.get(
            f"{API}/notifications?include_service_visit_ready=false&page_size=1", headers=owner
        ).json()
        == legacy
    )
    opt_in = f"{API}/notifications?include_service_visit_ready=true"
    page = client.get(f"{opt_in}&page_size=1", headers=owner).json()
    assert page["meta"]["total_items"] == page["meta"]["total_pages"] == 2
    assert (
        client.get(f"{opt_in}&page_size=1&page=2", headers=owner).json()["items"] == legacy["items"]
    )
    item = page["items"][0]
    assert item["type"] == "service_visit_ready" and item["ticket_id"] == tid
    assert item["message"] == "Автомобиль готов к выдаче" and item["read_at"] is None
    assert not db.scalars(
        select(NotificationDelivery).where(NotificationDelivery.notification_id == item["id"])
    ).all()
    assert client.get(f"{API}/notifications/published", headers=admin).json() == staff_before
    assert (
        client.get(
            f"{API}/notifications/published?type=service_visit_ready", headers=admin
        ).status_code
        == 422
    )
    for route in ["notifications", "notifications/audience-preview"]:
        denied = client.post(
            f"{API}/{route}",
            headers=admin,
            json={"type": "service_visit_ready", "message": "Нельзя отправить вручную"},
        )
        assert denied.status_code == 422
    read = f"{API}/notifications/{item['id']}/read"
    opened = f"{API}/notifications/{item['id']}/opened"
    missing = f"{API}/notifications/9223372036854775808/read"
    stranger_error = client.patch(read, headers=other)
    assert stranger_error.status_code == 404
    assert stranger_error.json() == client.patch(missing, headers=other).json()
    assert client.post(opened, headers=owner, json={"token": token}).status_code == 404
    recipient = db.scalar(
        select(NotificationRecipient).where(NotificationRecipient.notification_id == item["id"])
    )
    db.refresh(recipient)
    assert recipient.read_at is None
    assert client.patch(read, headers=owner).status_code == 204
    assert client.get(opt_in, headers=owner).json()["items"][0]["read_at"] is not None

    assert client.delete(f"{API}/vehicles/{vehicle['id']}", headers=owner).status_code == 204
    add_vehicle(client, other, vin=vehicle["vin"])
    for headers in [owner, other]:
        assert client.get(opt_in, headers=headers).json()["meta"]["total_items"] == 1
        assert (
            client.patch(read, headers=headers).json()
            == client.patch(missing, headers=headers).json()
        )
    assert ready_count(db) == 1


@pytest.mark.parametrize("reason", ["blocked", "withdrawn"])
def test_ineligible_owner_does_not_block_workshop_transition(client, ready_world, db, reason):
    owner, _, staff, admin, _, _, path = ready_world
    if reason == "blocked":
        owner_id = client.get(f"{API}/me", headers=owner).json()["id"]
        assert (
            client.patch(
                f"{API}/users/{owner_id}", headers=admin, json={"is_active": False}
            ).status_code
            == 200
        )
    else:
        assert client.delete(f"{API}/auth/pd-consent", headers=owner).status_code == 202
    response = client.patch(path, headers=staff, json={"version": 4, "action": "ready_for_pickup"})
    assert response.status_code == 200 and response.json()["state"] == "ready_for_pickup"
    assert ready_count(db) == 0
    event = db.scalar(
        select(ServiceVisitEvent).where(ServiceVisitEvent.action == "ready_for_pickup")
    )
    assert event is not None and event.version == 5


def test_eligibility_rechecked_in_storage_after_block(client, ready_world, db):
    owner, _, staff, admin, _, _, path = ready_world
    owner_id = client.get(f"{API}/me", headers=owner).json()["id"]
    assert (
        client.patch(
            path, headers=staff, json={"version": 4, "action": "ready_for_pickup"}
        ).status_code
        == 200
    )
    assert (
        client.patch(
            f"{API}/users/{owner_id}", headers=admin, json={"is_active": False}
        ).status_code
        == 200
    )
    user = db.get(AppUser, owner_id)
    rows = db.execute(notifications.feed_stmt(user, include_service_visit_ready=True)).all()
    assert rows == []


def test_notice_failure_rolls_back_ready_transition_and_audit(client, ready_world, db, monkeypatch):
    owner, _, staff, _, _, tid, path = ready_world
    engineer = db.get(AppUser, client.get(f"{API}/me", headers=staff).json()["id"])
    actual = visits.record_visit_ready

    def fail_after_db_write(session, visit, vehicle_id):
        actual(session, visit, vehicle_id)
        session.flush()
        raise RuntimeError("synthetic transaction failure")

    monkeypatch.setattr(visits, "record_visit_ready", fail_after_db_write)
    with pytest.raises(RuntimeError, match="synthetic transaction failure"), db.begin_nested():
        visits.update(db, engineer, tid, 4, visits.VisitAction.READY_FOR_PICKUP, None)
    assert ready_count(db) == 0
    assert (
        db.scalar(select(ServiceVisitEvent).where(ServiceVisitEvent.action == "ready_for_pickup"))
        is None
    )
    original = client.get(path, headers=owner).json()
    assert original["state"] == "in_service" and original["version"] == 4
