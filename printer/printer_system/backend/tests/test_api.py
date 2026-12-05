import asyncio
from collections.abc import Generator

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from api.db import Base, get_db
from api.main import UploadSizeLimitMiddleware, app
from api.models import User
from api.security import hash_password


@pytest.fixture()
def client(monkeypatch: pytest.MonkeyPatch) -> Generator[TestClient, None, None]:
    engine = create_engine(
        "sqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    Base.metadata.create_all(engine)
    test_sessions = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)

    def override_db() -> Generator[Session, None, None]:
        db = test_sessions()
        try:
            yield db
        finally:
            db.close()

    app.dependency_overrides[get_db] = override_db
    with test_sessions() as db:
        db.add_all([
            User(
                username="printadmin",
                posix_username="printadmin",
                password_hash=hash_password("test-password-long-enough"),
                role="admin",
            ),
            User(
                username="staff",
                posix_username="staff",
                password_hash=hash_password("test-password-long-enough"),
                role="staff",
            ),
        ])
        db.commit()
    def default_bridge(action: str, *args: str, **kwargs: object) -> object:
        if action == "user-role":
            role = "admin" if args[0] == "printadmin" else "staff"
            return {"role": role}
        return []

    monkeypatch.setattr("api.main.run_bridge", default_bridge)
    with TestClient(app, base_url="https://testserver") as test_client:
        yield test_client
    app.dependency_overrides.clear()
    engine.dispose()


def _login(client: TestClient, username: str = "staff") -> str:
    response = client.post(
        "/api/auth/login",
        json={"username": username, "password": "test-password-long-enough"},
    )
    assert response.status_code == 200
    return response.json()["csrf_token"]


def test_job_list_is_scoped_to_authenticated_posix_user(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(
        "api.main.run_bridge",
        lambda action, *args, **kwargs: (
            {"role": "staff"} if action == "user-role" else [
                {"id": "1", "username": "staff"},
                {"id": "2", "username": "alice"},
            ]
        ),
    )
    _login(client)
    response = client.get("/api/jobs")
    assert response.status_code == 200
    assert [job["id"] for job in response.json()] == ["1"]


def test_mutations_require_csrf_and_role_protected_routes_require_admin(
    client: TestClient, monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(
        "api.main.run_bridge",
        lambda action, *args, **kwargs: (
            {"role": "staff"} if action == "user-role"
            else {"id": args[0], "cancelled": True}
        ),
    )
    csrf_token = _login(client)
    response = client.post("/api/jobs/123/cancel")
    assert response.status_code == 403

    response = client.post(
        "/api/jobs/123/cancel",
        headers={"X-CSRF-Token": csrf_token},
    )
    assert response.status_code == 200
    assert client.get("/api/processes").status_code == 403


def test_scheduler_endpoint_passes_validated_workload_to_existing_backend(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls: list[tuple[str, tuple[str, ...]]] = []

    def bridge(action: str, *args: str, **kwargs: object) -> dict:
        if action == "user-role":
            return {"role": "staff"}
        calls.append((action, args))
        return {
            "algorithm": "rr",
            "time_quantum": 2,
            "average_waiting_time": 1.0,
            "average_turnaround_time": 2.0,
            "average_response_time": 0.5,
            "context_switches": 1,
            "processes": [],
            "gantt": [],
        }

    monkeypatch.setattr("api.main.run_bridge", bridge)
    _login(client)
    response = client.post(
        "/api/scheduling/run",
        headers={"X-CSRF-Token": client.get("/api/auth/me").json()["csrf_token"]},
        json={
            "algorithm": "rr",
            "time_quantum": 2,
            "processes": [
                {"arrival_time": 0, "burst_time": 3, "priority": 50},
                {"arrival_time": 2, "burst_time": 1, "priority": 75},
            ],
        },
    )
    assert response.status_code == 200
    assert calls == [("schedule", ("rr", "2", "0,3,50;2,1,75"))]
    history = client.get("/api/scheduling/history")
    assert history.status_code == 200
    assert history.json()[0]["algorithm"] == "rr"
    assert history.json()[0]["result"] == response.json()


def test_job_upload_rejects_requests_over_the_configured_limit(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("api.main.MAX_UPLOAD_BYTES", 1)
    response = client.post("/api/jobs", content=b"x" * (64 * 1024 + 2))
    assert response.status_code == 413
    assert response.json()["detail"] == "Upload exceeds the configured request size limit."


def test_upload_limit_counts_chunked_request_bodies(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr("api.main.MAX_UPLOAD_BYTES", 1)
    chunks = iter([
        {"type": "http.request", "body": b"x" * 32769, "more_body": True},
        {"type": "http.request", "body": b"x" * 32769, "more_body": False},
    ])
    sent: list[dict] = []

    async def receive() -> dict:
        return next(chunks)

    async def send(message: dict) -> None:
        sent.append(message)

    async def consume_body(scope: dict, body_receive, response_send) -> None:
        while (await body_receive()).get("more_body"):
            pass

    middleware = UploadSizeLimitMiddleware(consume_body)
    asyncio.run(middleware(
        {"type": "http", "path": "/api/jobs", "method": "POST", "headers": []},
        receive,
        send,
    ))
    assert sent[0]["status"] == 413


def test_password_hash_is_not_reversible_and_rejects_wrong_password() -> None:
    encoded = hash_password("test-password-long-enough")
    assert "test-password-long-enough" not in encoded
    assert encoded.startswith("scrypt$")
    from api.security import verify_password

    assert verify_password("test-password-long-enough", encoded)
    assert not verify_password("incorrect-password", encoded)
