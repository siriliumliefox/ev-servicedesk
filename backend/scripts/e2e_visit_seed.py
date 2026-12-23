"""Seed service visit scenarios through role APIs, only in a fresh local E2E stack."""

import os
from collections.abc import Sequence

import httpx
from e2e_backend import POLICY, Api, Failed, Jobs, bearer, bootstrap_admin, check, create_engineer

# Separate fixture identity in the disposable integration stack.
PHONE = "+375290009011"
FIRST_VIN = "L6TZ0019900109001"
SECOND_VIN = "L6TZ0019900109002"
START = "2099-12-01T22:30:00Z"


def seed(api: Api, jobs: Jobs, code: str) -> None:
    admin = bootstrap_admin(api, jobs)
    engineer = create_engineer(api, admin)
    api.json("POST", "/auth/phone/request-code", json={"phone": PHONE})
    tokens = api.json(
        "POST",
        "/auth/phone/verify-code",
        json={"phone": PHONE, "code": code, "pd_policy_version": POLICY},
    )
    owner = bearer(tokens["access_token"])
    cars = [
        api.json("POST", "/vehicles", 201, headers=owner, json={"vin": vin})
        for vin in (FIRST_VIN, SECOND_VIN)
    ]
    advanced = ("arrive", "start_work", "ready_for_pickup")
    cases: Sequence[tuple[int, str, tuple[str, ...], str]] = (
        (cars[0]["id"], "Визит E2E: запланирован", (), "scheduled"),
        (cars[1]["id"], "Визит E2E: готов к выдаче", advanced, "ready_for_pickup"),
        (cars[0]["id"], "Визит E2E: отменён", ("cancel",), "cancelled"),
    )
    for vehicle_id, description, actions, expected in cases:
        ticket = api.json(
            "POST",
            "/tickets",
            201,
            headers=owner,
            json={"vehicle_id": vehicle_id, "category": "maintenance", "description": description},
        )
        path = f"/tickets/{ticket['id']}"
        api.json("POST", f"{path}/claim", headers=engineer)
        visit = api.json("PUT", f"{path}/visit", headers=engineer)
        for action in ("schedule", *actions):
            body = {"version": visit["version"], "action": action}
            if action == "schedule":
                body["scheduled_start_at"] = START
            visit = api.json("PATCH", f"{path}/visit", headers=engineer, json=body)
        visible = api.json("GET", f"{path}/visit", headers=owner)
        check(visible["state"] == expected, "owner visit stage")
        check(visible["service_timezone"] == "Europe/Minsk", "owner visit timezone")
        check(
            (visible["scheduled_start_at"] is None) == (expected == "cancelled"), "owner visit date"
        )
        check(
            api.json("GET", path, headers=owner)["status"] == "in_progress", "legacy ticket state"
        )


    # A different ticket keeps the original ready fixture unchanged.
    legacy_path = "/notifications?page_size=1"
    opted_path = "/notifications?include_service_visit_ready=true"
    legacy_before = api.json("GET", legacy_path, headers=owner)
    opted_before = api.json("GET", opted_path, headers=owner)
    ticket = api.json(
        "POST",
        "/tickets",
        201,
        headers=owner,
        json={
            "vehicle_id": cars[1]["id"],
            "category": "maintenance",
            "description": "Визит E2E: выдача завершена",
        },
    )
    path = f"/tickets/{ticket['id']}"
    api.json("POST", f"{path}/claim", headers=engineer)
    visit = api.json("PUT", f"{path}/visit", headers=engineer)
    for action in ("schedule", *advanced, "complete"):
        body = {"version": visit["version"], "action": action}
        if action == "schedule":
            body["scheduled_start_at"] = START
        visit = api.json("PATCH", f"{path}/visit", headers=engineer, json=body)
    check(visit["state"] == "completed", "notification fixture visit completed")
    check(
        api.json("GET", legacy_path, headers=owner) == legacy_before,
        "legacy notification page and count unaffected",
    )
    opted_after = api.json("GET", opted_path, headers=owner)
    check(
        opted_after["meta"]["total_items"] == opted_before["meta"]["total_items"] + 1,
        "opted-in notification count increases by one",
    )
    matching = [
        item
        for item in opted_after["items"]
        if item["type"] == "service_visit_ready" and item["ticket_id"] == ticket["id"]
    ]
    check(
        len(matching) == 1
        and matching[0]["message"] == "Автомобиль готов к выдаче"
        and matching[0]["read_at"] is None,
        "one unread ready notification for the completed visit",
    )


def main() -> int:
    env = os.environ
    if (
        env.get("API_BASE_URL") != "http://127.0.0.1:18080"
        or env.get("E2E_VISIT_PHONE") != PHONE
        or not env.get("E2E_JOB_RUNNER", "").startswith("docker compose -p ev-integration-")
        or not env.get("E2E_CODE")
    ):
        print("FAIL  visit seed requires an isolated integration stack on the default port")
        return 2
    try:
        seed(Api(env["API_BASE_URL"]), Jobs(env["E2E_JOB_RUNNER"]), env["E2E_CODE"])
    except (Failed, httpx.HTTPError, KeyError, ValueError):
        # The generic API client can include a response excerpt in failures; never print it here.
        print("FAIL  service visit fixtures did not pass API verification")
        return 1
    print("PASS  service visit and in-app notification fixtures")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
