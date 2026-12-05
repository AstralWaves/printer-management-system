import os
from pathlib import Path


_PROJECT_ROOT = Path(os.environ.get("PRINTOS_ROOT", Path(__file__).resolve().parents[2])).resolve()
try:
    from dotenv import load_dotenv

    load_dotenv(_PROJECT_ROOT / ".env")
except ImportError:
    pass

PROJECT_ROOT = Path(os.environ.get("PRINTOS_ROOT", _PROJECT_ROOT)).resolve()
DATA_DIR = Path(os.environ.get("PRINTOS_DATA_DIR", PROJECT_ROOT / "data")).resolve()
DATABASE_URL = os.environ.get(
    "DATABASE_URL", f"sqlite:///{(DATA_DIR / 'printos.sqlite3').as_posix()}"
)
BRIDGE_PATH = Path(os.environ.get(
    "PRINTOS_BRIDGE_PATH", PROJECT_ROOT / "modules" / "api_bridge.sh"
)).resolve()
SUDO_PATH = os.environ.get("PRINTOS_SUDO_PATH", "/usr/bin/sudo")
SESSION_COOKIE_NAME = os.environ.get("SESSION_COOKIE_NAME", "printos_session")
SESSION_MAX_AGE_SECONDS = int(os.environ.get("SESSION_MAX_AGE_SECONDS", "43200"))
SESSION_COOKIE_SECURE = os.environ.get("SESSION_COOKIE_SECURE", "false").lower() == "true"
MAX_UPLOAD_BYTES = int(os.environ.get("MAX_UPLOAD_BYTES", str(20 * 1024 * 1024)))
CORS_ORIGINS = [
    origin.strip()
    for origin in os.environ.get(
        "CORS_ORIGINS", "http://localhost:5173,http://127.0.0.1:5173"
    ).split(",")
    if origin.strip()
]
