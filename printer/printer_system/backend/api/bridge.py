import json
import os
import subprocess
from typing import Any

from .config import BRIDGE_PATH, SUDO_PATH


class BridgeError(RuntimeError):
    pass


def run_bridge(action: str, *args: str, timeout: int = 30) -> Any:
    if os.name != "posix":
        raise BridgeError("The CUPS integration requires a Linux host.")

    command = [SUDO_PATH, "-n", str(BRIDGE_PATH), action, *args]
    try:
        result = subprocess.run(
            command, check=False, capture_output=True, text=True, timeout=timeout,
            env={**os.environ, "LC_ALL": "C"},
        )
    except subprocess.TimeoutExpired as exc:
        raise BridgeError("The print backend did not respond before the timeout.") from exc
    except OSError as exc:
        raise BridgeError(f"Unable to start the print backend: {exc}") from exc

    if result.returncode:
        detail = result.stderr.strip() or result.stdout.strip()
        raise BridgeError(detail[:1000] or "The print backend rejected the operation.")
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise BridgeError("The print backend returned an invalid response.") from exc
