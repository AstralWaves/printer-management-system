import os
import time


def _cpu_times() -> tuple[int, int] | None:
    try:
        with open("/proc/stat", encoding="ascii") as stat_file:
            fields = stat_file.readline().split()[1:]
        values = [int(value) for value in fields]
        idle = values[3] + (values[4] if len(values) > 4 else 0)
        return sum(values), idle
    except (OSError, ValueError, IndexError):
        return None


def _memory() -> tuple[int, int] | None:
    values: dict[str, int] = {}
    try:
        with open("/proc/meminfo", encoding="ascii") as meminfo:
            for line in meminfo:
                key, raw_value = line.split(":", 1)
                values[key] = int(raw_value.split()[0])
        total = values["MemTotal"]
        available = values["MemAvailable"]
        return total, total - available
    except (OSError, ValueError, KeyError, IndexError):
        return None


def get_system_metrics() -> dict[str, object]:
    if os.name != "posix" or not os.path.exists("/proc/stat"):
        return {
            "available": False,
            "cpu_percent": None,
            "memory_percent": None,
            "memory_used_kb": None,
            "memory_total_kb": None,
        }

    before = _cpu_times()
    time.sleep(0.1)
    after = _cpu_times()
    memory = _memory()
    cpu_percent = None
    if before and after:
        total_delta = after[0] - before[0]
        idle_delta = after[1] - before[1]
        if total_delta > 0:
            cpu_percent = round(100 * (total_delta - idle_delta) / total_delta, 1)

    memory_total, memory_used = memory if memory else (None, None)
    memory_percent = (
        round(100 * memory_used / memory_total, 1)
        if memory_total
        else None
    )
    return {
        "available": cpu_percent is not None or memory_percent is not None,
        "cpu_percent": cpu_percent,
        "memory_percent": memory_percent,
        "memory_used_kb": memory_used,
        "memory_total_kb": memory_total,
    }
