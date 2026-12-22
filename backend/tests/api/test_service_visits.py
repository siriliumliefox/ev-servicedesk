"""Visit lifecycle over authenticated HTTP and the real migrated PostgreSQL."""

from datetime import UTC, datetime, timedelta, timezone

import pytest
from sqlalchemy import select, text
from sqlalchemy.exc import DBAPIError

from app.models import ServiceVisit, ServiceVisitEvent
from app.models.enums import UserRole
from tests.api.conftest import API, add_vehicle, error_code
from tests.api.ticket_support import assign, claim, create, set_status


@pytest.fixture
def world(client, as_client, as_staff):
    owner = as_client("+375294810001")
    other = as_client("+375294810002")
    engineer, _ = as_staff("+375294810003")
    stranger, next_engineer = as_staff("+375294810004")
    admin, _ = as_staff("+375294810005", UserRole.ADMIN)
    vehicle = add_vehicle(client, owner)
    ticket = create(
        client, owner, vehicle["id"], description="Запишите на ТО. Когда удобно приехать: завтра"
    )
    return owner, other, engineer, stranger, admin, vehicle, ticket, next_engineer


def test_access_and_legacy_booking_unchanged(client, world, db):
    owner, other, engineer, stranger, admin, vehicle, ticket, next_engineer = world
    tid = ticket["id"]
    path = f"{API}/tickets/{tid}/visit"
    assert client.get(path, headers=owner).status_code == 404
    assert client.put(path, headers=engineer).status_code == 404  # queue visibility isn't enough
    assert client.put(path, headers=owner).status_code == 403
    assert client.put(path, headers=admin).status_code == 403
    claim(client, engineer, tid)
    first = client.put(path, headers=engineer)
    assert first.status_code == 200 and first.json()["state"] == "pending"
    assert first.json()["scheduled_start_at"] is None
    assert client.put(path, headers=engineer).json() == first.json()
    owner_payload = client.get(path, headers=owner).json()
    assert owner_payload == first.json()
    assert set(owner_payload) == {
        "ticket_id",
        "state",
        "version",
        "scheduled_start_at",
        "service_timezone",
        "created_at",
        "updated_at",
    }
    assert client.get(path, headers=admin).json() == first.json()
    missing = f"{API}/tickets/9223372036854775808/visit"
    for headers in (other, stranger):
        hidden = client.get(path, headers=headers)
        assert hidden.status_code == 404
        assert hidden.json() == client.get(missing, headers=headers).json()
    assert client.put(missing, headers=engineer).status_code == 404
    assert (
        client.patch(missing, headers=engineer, json={"version": 1, "action": "cancel"}).status_code
        == 404
    )
    assert (
        client.patch(path, headers=owner, json={"version": 1, "action": "cancel"}).status_code
        == 403
    )
    assert (
        client.patch(path, headers=admin, json={"version": 1, "action": "cancel"}).status_code
        == 403
    )
    assert (
        client.patch(path, headers=stranger, json={"version": 1, "action": "cancel"}).status_code
        == 404
    )
    assert client.get(f"{API}/service-visits", headers=owner).json()["items"] == [first.json()]
    invisible = client.get(f"{API}/service-visits", headers=other).json()
    assert invisible["items"] == [] and invisible["meta"]["total_items"] == 0
    assert client.get(f"{API}/service-visits", headers=admin).status_code == 403

    assign(client, admin, tid, next_engineer.id)
    assert client.get(path, headers=engineer).status_code == 404
    assert client.put(path, headers=engineer).status_code == 404
    assert client.get(path, headers=stranger).status_code == 200
    assert client.delete(f"{API}/vehicles/{vehicle['id']}", headers=owner).status_code == 204
    assert client.get(path, headers=owner).status_code == 404
    assert client.get(f"{API}/service-visits", headers=owner).json()["meta"]["total_items"] == 0
    add_vehicle(client, other, vin=vehicle["vin"])
    assert client.get(path, headers=other).status_code == 404
    assert client.get(f"{API}/service-visits", headers=other).json()["meta"]["total_items"] == 0
    assert client.put(path, headers=stranger).status_code == 404
    assert (
        client.patch(path, headers=stranger, json={"version": 1, "action": "cancel"}).status_code
        == 404
    )
    assert client.get(path, headers=admin).status_code == 200  # legacy staff history visibility

    visit = db.scalar(select(ServiceVisit).where(ServiceVisit.ticket_id == tid))
    events = db.scalars(
        select(ServiceVisitEvent).where(ServiceVisitEvent.visit_id == visit.id)
    ).all()
    assert [event.action for event in events] == ["create"]
    for sql in (
        "UPDATE service_visit_event SET state = state WHERE visit_id = :id",
        "DELETE FROM service_visit_event WHERE visit_id = :id",
    ):
        with pytest.raises(DBAPIError) as error, db.begin_nested():
            db.execute(text(sql), {"id": visit.id})
        assert error.value.orig.diag.constraint_name == "service_visit_event_append_only"
    legacy = client.get(f"{API}/tickets/{tid}", headers=admin).json()
    assert legacy["description"] == ticket["description"] and "visit" not in legacy


def test_lifecycle_version_timezone_and_ticket_independence(client, world, db):
    owner, _, engineer, _, _, _, ticket, _ = world
    tid = ticket["id"]
    path = f"{API}/tickets/{tid}/visit"
    claim(client, engineer, tid)
    assert client.put(path, headers=engineer).status_code == 200

    def change(version, action, **data):
        return client.patch(
            path, headers=engineer, json={"version": version, "action": action} | data
        )

    for value in (
        None,
        "2099-12-01T10:00:00",
        4_090_000_000,
        "2000-01-01T10:00:00+03:00",
        "0001-01-01T00:00:00+03:00",  # UTC underflows
        "9999-12-31T23:59:59-03:00",  # UTC overflows
        "9999-12-31T23:59:59Z",  # service local time overflows
    ):
        assert change(1, "schedule", scheduled_start_at=value).status_code == 422
    assert error_code(change(1, "arrive")) == "VISIT_INVALID_TRANSITION"
    assert error_code(change(1, "reschedule")) == "VISIT_INVALID_TRANSITION"
    instant = (datetime.now(UTC) + timedelta(days=2)).astimezone(timezone(timedelta(hours=3)))
    schedule = change(1, "schedule", scheduled_start_at=instant.isoformat())
    assert schedule.status_code == 200, schedule.text
    result = schedule.json()
    assert result["service_timezone"] == "Europe/Minsk"
    persisted = datetime.fromisoformat(result["scheduled_start_at"])
    assert persisted == instant and persisted.utcoffset() == timedelta(0)
    assert datetime.fromisoformat(result["created_at"]) < instant
    assert error_code(change(1, "cancel")) == "VISIT_VERSION_STALE"
    instant += timedelta(hours=2)
    assert change(2, "reschedule", scheduled_start_at=instant.isoformat()).status_code == 200
    assert change(3, "arrive", scheduled_start_at=instant.isoformat()).status_code == 422
    for version, action, state in (
        (3, "arrive", "arrived"),
        (4, "start_work", "in_service"),
        (5, "ready_for_pickup", "ready_for_pickup"),
        (6, "complete", "completed"),
    ):
        response = change(version, action)
        assert response.status_code == 200, response.text
        assert response.json()["state"] == state
        assert response.json()["version"] == version + 1
        assert datetime.fromisoformat(response.json()["scheduled_start_at"]) == instant
    assert error_code(change(7, "cancel")) == "VISIT_INVALID_TRANSITION"
    assert client.get(f"{API}/tickets/{tid}", headers=owner).json()["status"] == "in_progress"
    visit = db.scalar(select(ServiceVisit).where(ServiceVisit.ticket_id == tid))
    events = db.scalars(
        select(ServiceVisitEvent)
        .where(ServiceVisitEvent.visit_id == visit.id)
        .order_by(ServiceVisitEvent.version)
    ).all()
    assert [event.version for event in events] == list(range(1, 8))
    assert events[0].created_at == visit.created_at
    assert events[-1].created_at == visit.updated_at
    assert [event.state for event in events] == [
        "pending",
        "scheduled",
        "scheduled",
        "arrived",
        "in_service",
        "ready_for_pickup",
        "completed",
    ]


def test_cancel_history_and_resolved_ticket_is_read_only(client, world, db):
    owner, _, engineer, _, _, _, ticket, _ = world
    tid = ticket["id"]
    path = f"{API}/tickets/{tid}/visit"
    claim(client, engineer, tid)
    set_status(client, engineer, tid, "resolved")
    assert error_code(client.put(path, headers=engineer)) == "TICKET_RESOLVED"
    set_status(client, engineer, tid, "in_progress")
    assert client.put(path, headers=engineer).status_code == 200
    start = datetime.now(UTC) + timedelta(days=1)
    assert (
        client.patch(
            path,
            headers=engineer,
            json={"version": 1, "action": "schedule", "scheduled_start_at": start.isoformat()},
        ).status_code
        == 200
    )
    set_status(client, engineer, tid, "resolved")
    cancel = {"version": 2, "action": "cancel"}
    assert error_code(client.patch(path, headers=engineer, json=cancel)) == "TICKET_RESOLVED"
    assert client.get(path, headers=owner).json()["state"] == "scheduled"
    set_status(client, engineer, tid, "in_progress")
    cancelled = client.patch(path, headers=engineer, json=cancel)
    assert cancelled.status_code == 200 and cancelled.json()["scheduled_start_at"] is None
    assert cancelled.json()["state"] == "cancelled"
    repeated = client.put(path, headers=engineer)
    assert repeated.json() == cancelled.json()
    visit = db.scalar(select(ServiceVisit).where(ServiceVisit.ticket_id == tid))
    assert db.get(ServiceVisitEvent, (visit.id, 2)).scheduled_start_at == start
    assert db.get(ServiceVisitEvent, (visit.id, 3)).scheduled_start_at is None
