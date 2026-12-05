import asyncio
import json
import logging
import re
import time
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

from fastapi import Depends, FastAPI, File, Form, HTTPException, Response, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from .auth import AuthContext, get_auth_context, require_admin
from .bridge import BridgeError, run_bridge
from .config import (
    CORS_ORIGINS,
    DATA_DIR,
    MAX_UPLOAD_BYTES,
    SESSION_COOKIE_NAME,
    SESSION_COOKIE_SECURE,
    SESSION_MAX_AGE_SECONDS,
)
from .db import get_db
from .models import AuditEvent, LoginSession, SchedulingRun, User
from .schemas import (
    JobMoveRequest, JobPriorityUpdate, LoginRequest, ProcessActionRequest,
    ScheduleCompareRequest, ScheduleRequest, UserCreate, UserRoleUpdate,
)
from .security import (
    hash_password,
    new_csrf_token,
    new_session_token,
    token_digest,
    verify_password,
)
from .system_metrics import get_system_metrics

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger("printos.api")

app = FastAPI(
    title="PrintOS API",
    description="HTTP adapter for the existing CUPS and Bash print-management suite.",
    version="1.0.0",
)
ALGORITHMS = [
    {"id": "fcfs", "name": "First Come, First Served"},
    {"id": "sjf", "name": "Shortest Job First (non-preemptive)"},
    {"id": "srtf", "name": "Shortest Remaining Time First"},
    {"id": "prio", "name": "Priority (non-preemptive; higher number first)"},
    {"id": "rr", "name": "Round Robin"},
]
USER_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_.-]{0,63}$")
TITLE_RE = re.compile(r"^[^\x00-\x1f\x7f|]{1,128}$")
MAX_LOGIN_ATTEMPTS = 5
LOCKOUT_SECONDS = 900
_DUMMY_PASSWORD_HASH = hash_password("printos-invalid-user-password")


class UploadRequestTooLarge(Exception):
    pass


class UploadSizeLimitMiddleware:
    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or scope["path"] != "/api/jobs" or scope["method"] != "POST":
            await self.app(scope, receive, send)
            return

        request_limit = MAX_UPLOAD_BYTES + 64 * 1024
        content_length = next(
            (value.decode("ascii", "ignore") for key, value in scope["headers"]
             if key.lower() == b"content-length"),
            None,
        )
        if content_length and content_length.isdigit() and int(content_length) > request_limit:
            await self._reject(send)
            return

        received = 0

        async def limited_receive():
            nonlocal received
            message = await receive()
            if message["type"] == "http.request":
                received += len(message.get("body", b""))
                if received > request_limit:
                    raise UploadRequestTooLarge
            return message

        try:
            await self.app(scope, limited_receive, send)
        except UploadRequestTooLarge:
            await self._reject(send)

    @staticmethod
    async def _reject(send):
        body = b'{"detail":"Upload exceeds the configured request size limit."}'
        await send({
            "type": "http.response.start",
            "status": 413,
            "headers": [(b"content-type", b"application/json"), (b"content-length", str(len(body)).encode("ascii"))],
        })
        await send({"type": "http.response.body", "body": body})


app.add_middleware(UploadSizeLimitMiddleware)
app.add_middleware(
    CORSMiddleware,
    allow_origins=CORS_ORIGINS,
    allow_credentials=True,
    allow_methods=["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
    allow_headers=["Content-Type", "X-CSRF-Token", "Authorization"],
)


def _raise_bridge_error(exc: BridgeError) -> None:
    detail = str(exc)
    if "Administrator role required" in detail or "may only" in detail or "Access denied" in detail:
        code = 403
    elif "Unknown printer" in detail or "Unknown destination" in detail or "not in an active CUPS queue" in detail or "No Linux user" in detail:
        code = 404
    elif "not a CUPS filter/backend" in detail:
        code = 403
    elif "Quota exceeded" in detail or "already printing" in detail or "is not held" in detail:
        code = 409
    elif "Invalid " in detail or "must be " in detail or "between " in detail:
        code = 422
    else:
        code = 503
    logger.warning("Print backend request failed with HTTP %s: %s", code, detail)
    raise HTTPException(status_code=code, detail=detail) from exc


def _record_audit(db: Session, user_id: int | None, action: str, details: dict) -> None:
    db.add(AuditEvent(user_id=user_id, action=action, details=json.dumps(details, sort_keys=True)))


def _record_schedule(db: Session, user_id: int, result: dict) -> None:
    db.add(SchedulingRun(
        user_id=user_id,
        algorithm=result["algorithm"],
        time_quantum=result["time_quantum"],
        average_waiting_time=result["average_waiting_time"],
        average_turnaround_time=result["average_turnaround_time"],
        average_response_time=result["average_response_time"],
        context_switches=result["context_switches"],
        result_json=json.dumps(result, separators=(",", ":")),
    ))


def _serialize_user(user: User) -> dict:
    return {
        "id": user.id,
        "username": user.username,
        "posix_username": user.posix_username,
        "email": user.email,
        "role": user.role,
        "active": user.active,
        "created_at": user.created_at.isoformat(),
    }


def _owned_rows(rows: list[dict], username: str, is_admin: bool) -> list[dict]:
    if is_admin:
        return rows
    return [row for row in rows if row.get("username") == username]


@app.get("/api/health")
def health() -> dict:
    return {"status": "ok", "service": "printos-api"}


@app.post("/api/auth/login")
def login(
    payload: LoginRequest,
    response: Response,
    db: Session = Depends(get_db),
) -> dict:
    user = db.scalar(select(User).where(User.username == payload.username))
    now = int(time.time())
    valid_password = verify_password(
        payload.password, user.password_hash if user else _DUMMY_PASSWORD_HASH
    )
    if not user or not valid_password:
        if user and user.active and (user.locked_until or 0) <= now:
            user.failed_login_attempts += 1
            if user.failed_login_attempts >= MAX_LOGIN_ATTEMPTS:
                user.failed_login_attempts = 0
                user.locked_until = now + LOCKOUT_SECONDS
            db.commit()
        raise HTTPException(status_code=401, detail="Invalid username or password.")
    if not user.active:
        raise HTTPException(status_code=401, detail="Invalid username or password.")
    if user.locked_until and user.locked_until > now:
        raise HTTPException(status_code=429, detail="Account temporarily locked. Try again later.")

    try:
        backend_identity = run_bridge("user-role", user.posix_username)
    except BridgeError as exc:
        _raise_bridge_error(exc)
    backend_role = backend_identity.get("role")
    if backend_role not in {"admin", "staff", "guest"}:
        user.active = False
        db.commit()
        raise HTTPException(status_code=401, detail="Account is not enabled for printing.")
    if backend_role != user.role:
        user.role = backend_role

    user.failed_login_attempts = 0
    user.locked_until = None
    token = new_session_token()
    csrf_token = new_csrf_token()
    db.add(LoginSession(
        user_id=user.id,
        token_hash=token_digest(token),
        csrf_token=csrf_token,
        expires_at=now + SESSION_MAX_AGE_SECONDS,
    ))
    _record_audit(db, user.id, "LOGIN", {})
    db.commit()
    response.set_cookie(
        SESSION_COOKIE_NAME,
        token,
        httponly=True,
        secure=SESSION_COOKIE_SECURE,
        samesite="lax",
        max_age=SESSION_MAX_AGE_SECONDS,
        path="/api",
    )
    return {"user": _serialize_user(user), "csrf_token": csrf_token}


@app.get("/api/auth/me")
def me(context: AuthContext = Depends(get_auth_context)) -> dict:
    return {"user": _serialize_user(context.user), "csrf_token": context.session.csrf_token}


@app.post("/api/auth/logout")
def logout(
    response: Response,
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    context.session.revoked_at = int(time.time())
    _record_audit(db, context.user.id, "LOGOUT", {})
    db.commit()
    response.delete_cookie(SESSION_COOKIE_NAME, path="/api", secure=SESSION_COOKIE_SECURE)
    return {"success": True}


@app.get("/api/printers")
def printers(context: AuthContext = Depends(get_auth_context)) -> list[dict]:
    try:
        return run_bridge("printers")
    except BridgeError as exc:
        _raise_bridge_error(exc)


@app.get("/api/jobs")
def jobs(context: AuthContext = Depends(get_auth_context)) -> list[dict]:
    try:
        rows = run_bridge("jobs")
    except BridgeError as exc:
        _raise_bridge_error(exc)
    return _owned_rows(rows, context.user.posix_username, context.user.role == "admin")


@app.post("/api/jobs")
async def submit_job(
    upload: UploadFile = File(...),
    printer: str = Form(..., min_length=1, max_length=64),
    copies: int = Form(default=1, ge=1, le=99),
    priority: int = Form(default=50, ge=1, le=100),
    title: str | None = Form(default=None, max_length=128),
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    if not USER_RE.fullmatch(printer):
        raise HTTPException(status_code=422, detail="Invalid printer name.")

    original_name = Path(upload.filename or "document").name
    safe_name = re.sub(r"[^A-Za-z0-9._-]", "_", original_name)[:100] or "document"
    job_title = title if title is not None else safe_name
    if not TITLE_RE.fullmatch(job_title):
        raise HTTPException(status_code=422, detail="Title contains unsupported characters.")

    staging_dir = DATA_DIR / "api-uploads"
    staging_dir.mkdir(parents=True, exist_ok=True)
    staged_path = staging_dir / f"{uuid4().hex}-{safe_name}"
    total = 0
    try:
        with staged_path.open("xb") as staged:
            while chunk := await upload.read(64 * 1024):
                total += len(chunk)
                if total > MAX_UPLOAD_BYTES:
                    raise HTTPException(status_code=413, detail="Upload exceeds the configured size limit.")
                staged.write(chunk)
        if total == 0:
            raise HTTPException(status_code=422, detail="Upload is empty.")
        try:
            result = await asyncio.to_thread(
                run_bridge,
                "submit",
                str(staged_path),
                printer,
                context.user.posix_username,
                str(copies),
                str(priority),
                job_title,
                timeout=60,
            )
        except BridgeError as exc:
            _raise_bridge_error(exc)
        _record_audit(
            db, context.user.id, "JOB_SUBMIT",
            {"job_id": result["id"], "printer": printer},
        )
        db.commit()
        return result
    finally:
        await upload.close()
        staged_path.unlink(missing_ok=True)


@app.post("/api/jobs/{job_id}/cancel")
def cancel_job(
    job_id: str,
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    if not job_id.isdigit() or int(job_id) <= 0:
        raise HTTPException(status_code=422, detail="Job id must be a positive integer.")
    try:
        result = run_bridge("cancel", job_id, context.user.posix_username)
    except BridgeError as exc:
        _raise_bridge_error(exc)
    _record_audit(db, context.user.id, "JOB_CANCEL", {"job_id": job_id})
    db.commit()
    return result


def _queue_action(
    job_id: str, action: str, context: AuthContext, value: str | None = None
) -> dict:
    if not job_id.isdigit() or int(job_id) <= 0:
        raise HTTPException(status_code=422, detail="Job id must be a positive integer.")
    args = [action, job_id, context.user.posix_username]
    if value is not None:
        args.append(value)
    try:
        return run_bridge("queue-action", *args)
    except BridgeError as exc:
        _raise_bridge_error(exc)


@app.post("/api/jobs/{job_id}/hold")
def hold_job(
    job_id: str,
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    result = _queue_action(job_id, "hold", context)
    _record_audit(db, context.user.id, "JOB_HOLD", {"job_id": job_id})
    db.commit()
    return result


@app.post("/api/jobs/{job_id}/release")
def release_job(
    job_id: str,
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    result = _queue_action(job_id, "release", context)
    _record_audit(db, context.user.id, "JOB_RELEASE", {"job_id": job_id})
    db.commit()
    return result


@app.post("/api/jobs/{job_id}/priority")
def set_job_priority(
    job_id: str,
    payload: JobPriorityUpdate,
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    result = _queue_action(job_id, "priority", context, str(payload.priority))
    _record_audit(
        db, context.user.id, "JOB_PRIORITY",
        {"job_id": job_id, "priority": payload.priority},
    )
    db.commit()
    return result


@app.post("/api/jobs/{job_id}/move")
def move_job(
    job_id: str,
    payload: JobMoveRequest,
    context: AuthContext = Depends(require_admin),
    db: Session = Depends(get_db),
) -> dict:
    result = _queue_action(job_id, "move", context, payload.printer)
    _record_audit(
        db, context.user.id, "JOB_MOVE",
        {"job_id": job_id, "printer": payload.printer},
    )
    db.commit()
    return result


@app.get("/api/history")
def history(
    limit: int = 100,
    status_filter: str | None = None,
    context: AuthContext = Depends(get_auth_context),
) -> list[dict]:
    if not 1 <= limit <= 500:
        raise HTTPException(status_code=422, detail="Limit must be between 1 and 500.")
    try:
        rows = run_bridge("history")
    except BridgeError as exc:
        _raise_bridge_error(exc)
    rows = _owned_rows(rows, context.user.posix_username, context.user.role == "admin")
    if status_filter:
        rows = [row for row in rows if row.get("status") == status_filter]
    return rows[-limit:]


@app.get("/api/processes")
def processes(context: AuthContext = Depends(require_admin)) -> list[dict]:
    try:
        return run_bridge("processes")
    except BridgeError as exc:
        _raise_bridge_error(exc)


@app.post("/api/processes/{pid}/action")
def signal_process(
    pid: int,
    payload: ProcessActionRequest,
    context: AuthContext = Depends(require_admin),
    db: Session = Depends(get_db),
) -> dict:
    if pid <= 0:
        raise HTTPException(status_code=422, detail="PID must be a positive integer.")
    try:
        result = run_bridge(
            "process-action", str(pid), payload.action, context.user.posix_username
        )
    except BridgeError as exc:
        _raise_bridge_error(exc)
    _record_audit(
        db, context.user.id, "PROCESS_ACTION",
        {"pid": pid, "action": payload.action},
    )
    db.commit()
    return result


@app.get("/api/scheduling/algorithms")
def scheduling_algorithms(context: AuthContext = Depends(get_auth_context)) -> list[dict]:
    return ALGORITHMS


@app.post("/api/scheduling/run")
def run_scheduling(
    payload: ScheduleRequest,
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    spec = ";".join(
        f"{process.arrival_time},{process.burst_time},{process.priority}"
        for process in payload.processes
    )
    try:
        result = run_bridge(
            "schedule", payload.algorithm, str(payload.time_quantum), spec
        )
    except BridgeError as exc:
        _raise_bridge_error(exc)
    _record_schedule(db, context.user.id, result)
    _record_audit(
        db, context.user.id, "SCHEDULING_RUN",
        {"algorithm": payload.algorithm, "process_count": len(payload.processes)},
    )
    db.commit()
    return result


@app.post("/api/scheduling/compare")
def compare_scheduling(
    payload: ScheduleCompareRequest,
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    spec = ";".join(
        f"{process.arrival_time},{process.burst_time},{process.priority}"
        for process in payload.processes
    )
    try:
        results = [
            run_bridge("schedule", algorithm["id"], str(payload.time_quantum), spec)
            for algorithm in ALGORITHMS
        ]
    except BridgeError as exc:
        _raise_bridge_error(exc)
    for result in results:
        _record_schedule(db, context.user.id, result)
    _record_audit(
        db, context.user.id, "SCHEDULING_COMPARE",
        {"algorithms": [item["id"] for item in ALGORITHMS],
         "process_count": len(payload.processes)},
    )
    db.commit()
    return {"results": results}


@app.get("/api/scheduling/history")
def scheduling_history(
    limit: int = 20,
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> list[dict]:
    if not 1 <= limit <= 100:
        raise HTTPException(status_code=422, detail="Limit must be between 1 and 100.")
    query = select(SchedulingRun).order_by(SchedulingRun.created_at.desc())
    if context.user.role != "admin":
        query = query.where(SchedulingRun.user_id == context.user.id)
    runs = db.scalars(query.limit(limit)).all()
    return [{
        "id": run.id,
        "algorithm": run.algorithm,
        "time_quantum": run.time_quantum,
        "average_waiting_time": run.average_waiting_time,
        "average_turnaround_time": run.average_turnaround_time,
        "average_response_time": run.average_response_time,
        "context_switches": run.context_switches,
        "created_at": run.created_at.isoformat(),
        "result": json.loads(run.result_json),
    } for run in runs]


@app.get("/api/quotas")
def quotas(
    context: AuthContext = Depends(get_auth_context),
) -> list[dict]:
    try:
        rows = run_bridge("quotas")
    except BridgeError as exc:
        _raise_bridge_error(exc)
    if context.user.role != "admin":
        rows = [row for row in rows if row.get("username") == context.user.posix_username]
    return rows


@app.post("/api/quotas/{username}/reset")
def reset_quota(
    username: str,
    context: AuthContext = Depends(require_admin),
    db: Session = Depends(get_db),
) -> dict:
    if not USER_RE.fullmatch(username):
        raise HTTPException(status_code=422, detail="Invalid username.")
    try:
        result = run_bridge("quota-reset", username, context.user.posix_username)
    except BridgeError as exc:
        _raise_bridge_error(exc)
    _record_audit(db, context.user.id, "QUOTA_RESET", {"username": username})
    db.commit()
    return result


@app.get("/api/activity")
def activity(
    limit: int = 30,
    context: AuthContext = Depends(require_admin),
) -> list[dict]:
    if not 1 <= limit <= 100:
        raise HTTPException(status_code=422, detail="Limit must be between 1 and 100.")
    try:
        return run_bridge("activity")[-limit:]
    except BridgeError as exc:
        _raise_bridge_error(exc)


@app.get("/api/dashboard")
def dashboard(
    context: AuthContext = Depends(get_auth_context),
    db: Session = Depends(get_db),
) -> dict:
    try:
        printer_rows = run_bridge("printers")
        job_rows = run_bridge("jobs")
        history_rows = run_bridge("history")
        activity_rows = run_bridge("activity") if context.user.role == "admin" else []
        quota_rows = run_bridge("quotas")
    except BridgeError as exc:
        _raise_bridge_error(exc)

    visible_jobs = _owned_rows(job_rows, context.user.posix_username, context.user.role == "admin")
    visible_history = _owned_rows(
        history_rows, context.user.posix_username, context.user.role == "admin"
    )
    if context.user.role != "admin":
        quota_rows = [row for row in quota_rows if row["username"] == context.user.posix_username]

    stats = {
        "total_printers": len([row for row in printer_rows if not row.get("is_class")]),
        "online_printers": sum(row["state"] in {"idle", "processing"} for row in printer_rows if not row.get("is_class")),
        "offline_printers": sum(row["state"] not in {"idle", "processing"} for row in printer_rows if not row.get("is_class")),
        "pending_jobs": sum(row["status"] in {"pending", "held"} for row in visible_jobs),
        "running_jobs": sum(row["status"] == "processing" for row in visible_jobs),
        "completed_jobs": sum(row["status"] == "completed" for row in visible_history),
        "failed_jobs": sum(row["status"] in {"failed", "aborted", "canceled", "cancelled"} for row in visible_history),
        "active_users": db.scalar(select(func.count(User.id)).where(User.active.is_(True))) if context.user.role == "admin" else 1,
    }
    return {
        "stats": stats,
        "printers": printer_rows,
        "jobs": visible_jobs,
        "recent_history": visible_history[-10:],
        "recent_activity": activity_rows[-10:],
        "quotas": quota_rows,
        "system": get_system_metrics(),
    }


@app.get("/api/analytics")
def analytics(context: AuthContext = Depends(get_auth_context)) -> dict:
    try:
        rows = run_bridge("history")
    except BridgeError as exc:
        _raise_bridge_error(exc)
    rows = _owned_rows(rows, context.user.posix_username, context.user.role == "admin")
    by_printer: dict[str, int] = {}
    by_status: dict[str, int] = {}
    by_day: dict[str, int] = {}
    page_total = 0
    for row in rows:
        printer = row.get("printer", "unknown")
        status_value = row.get("status", "unknown")
        day = row.get("submitted_at", "")[:10] or "unknown"
        by_printer[printer] = by_printer.get(printer, 0) + 1
        by_status[status_value] = by_status.get(status_value, 0) + 1
        by_day[day] = by_day.get(day, 0) + 1
        try:
            page_total += int(row.get("pages", 0)) * int(row.get("copies", 0))
        except (TypeError, ValueError):
            logger.warning("Skipping malformed page count in history record %s", row.get("id"))
    return {
        "total_jobs": len(rows),
        "printed_pages": page_total,
        "by_printer": [{"name": key, "jobs": value} for key, value in sorted(by_printer.items())],
        "by_status": [{"name": key, "jobs": value} for key, value in sorted(by_status.items())],
        "by_day": [{"date": key, "jobs": value} for key, value in sorted(by_day.items())[-30:]],
    }


@app.get("/api/system/health")
def system_health(context: AuthContext = Depends(require_admin)) -> dict:
    try:
        printers = run_bridge("printers")
    except BridgeError as exc:
        _raise_bridge_error(exc)
    return {
        "cups_available": True,
        "printer_count": len(printers),
        "system": get_system_metrics(),
        "api_time": datetime.now(timezone.utc).isoformat(),
    }


@app.post("/api/printers/{printer_name}/{action}")
def printer_control(
    printer_name: str,
    action: str,
    context: AuthContext = Depends(require_admin),
    db: Session = Depends(get_db),
) -> dict:
    if not USER_RE.fullmatch(printer_name) or action not in {"pause", "resume"}:
        raise HTTPException(status_code=422, detail="Unsupported printer operation.")
    try:
        result = run_bridge(
            "printer-action", action, printer_name, context.user.posix_username
        )
    except BridgeError as exc:
        _raise_bridge_error(exc)
    _record_audit(
        db, context.user.id, "PRINTER_CONTROL",
        {"printer": printer_name, "action": action},
    )
    db.commit()
    return result


@app.get("/api/users")
def list_users(
    context: AuthContext = Depends(require_admin),
    db: Session = Depends(get_db),
) -> list[dict]:
    users = db.scalars(select(User).order_by(User.username)).all()
    return [_serialize_user(user) for user in users]


@app.post("/api/users", status_code=201)
def create_user(
    payload: UserCreate,
    context: AuthContext = Depends(require_admin),
    db: Session = Depends(get_db),
) -> dict:
    if db.scalar(select(User.id).where(User.username == payload.username)):
        raise HTTPException(status_code=409, detail="Web account already exists.")
    if payload.username == "root":
        raise HTTPException(status_code=422, detail="The root system account cannot be used for web access.")
    try:
        exists = run_bridge("account-exists", payload.username)
    except BridgeError as exc:
        _raise_bridge_error(exc)
    if not exists.get("exists"):
        raise HTTPException(status_code=422, detail="Create the POSIX account before provisioning web access.")

    user = User(
        username=payload.username,
        posix_username=payload.username,
        email=payload.email,
        password_hash=hash_password(payload.password),
        role=payload.role,
    )
    db.add(user)
    db.flush()
    try:
        run_bridge("set-role", user.posix_username, user.role, context.user.posix_username)
    except BridgeError as exc:
        db.rollback()
        _raise_bridge_error(exc)
    _record_audit(
        db, context.user.id, "USER_CREATE",
        {"username": user.username, "role": user.role},
    )
    db.commit()
    db.refresh(user)
    return _serialize_user(user)


@app.patch("/api/users/{user_id}/role")
def update_user_role(
    user_id: int,
    payload: UserRoleUpdate,
    context: AuthContext = Depends(require_admin),
    db: Session = Depends(get_db),
) -> dict:
    user = db.get(User, user_id)
    if not user:
        raise HTTPException(status_code=404, detail="User not found.")
    if payload.role == "blocked" and user.id == context.user.id:
        raise HTTPException(status_code=409, detail="You cannot block your own account.")
    if (user.role == "admin" and user.active and payload.role != "admin"
            and db.scalar(select(func.count(User.id)).where(
                User.role == "admin", User.active.is_(True)
            )) <= 1):
        raise HTTPException(status_code=409, detail="At least one active administrator must remain.")

    try:
        if payload.role == "blocked":
            run_bridge("block-user", user.posix_username, context.user.posix_username)
            user.active = False
            for session in db.scalars(
                select(LoginSession).where(
                    LoginSession.user_id == user.id,
                    LoginSession.revoked_at.is_(None),
                )
            ):
                session.revoked_at = int(time.time())
        else:
            run_bridge("set-role", user.posix_username, payload.role, context.user.posix_username)
            user.role = payload.role
            user.active = True
    except BridgeError as exc:
        db.rollback()
        _raise_bridge_error(exc)

    _record_audit(
        db, context.user.id, "USER_ROLE_UPDATE",
        {"username": user.username, "role": payload.role},
    )
    db.commit()
    db.refresh(user)
    return _serialize_user(user)
