#!/usr/bin/env python3
"""Collect one bounded, read-only Linux telemetry snapshot as JSON."""

from __future__ import annotations

import glob
import json
import math
import re
import shutil
import subprocess
import time
from pathlib import Path


def read_text(path: str | Path) -> str | None:
    try:
        return Path(path).read_text(encoding="ascii", errors="replace").strip()
    except (OSError, UnicodeError):
        return None


def number(path: str | Path) -> float | None:
    raw = read_text(path)
    if raw is None:
        return None
    try:
        value = float(raw.split()[0])
        return value if math.isfinite(value) else None
    except (ValueError, IndexError):
        return None


def meminfo() -> dict[str, int]:
    values: dict[str, int] = {}
    text = read_text("/proc/meminfo") or ""
    for line in text.splitlines():
        match = re.match(r"^(\w+):\s+(\d+)", line)
        if match:
            values[match.group(1)] = int(match.group(2))
    return values


def cpu_counters() -> tuple[int | None, int | None, int]:
    lines = (read_text("/proc/stat") or "").splitlines()
    aggregate = lines[0].split() if lines else []
    per_cpu = sum(1 for line in lines if re.match(r"^cpu\d+\s", line))
    if len(aggregate) < 5 or aggregate[0] != "cpu":
        return None, None, max(1, per_cpu)
    try:
        # guest and guest_nice are already included in user and nice.
        counters = [int(value) for value in aggregate[1:9]]
        total = sum(counters)
        idle = counters[3] + (counters[4] if len(counters) > 4 else 0)
        return total, idle, max(1, per_cpu)
    except ValueError:
        return None, None, max(1, per_cpu)


def memory_values(info: dict[str, int]) -> tuple[float | None, float | None]:
    total = info.get("MemTotal", 0)
    available = info.get("MemAvailable")
    ram = 100 * (total - available) / total if total > 0 and available is not None else None
    swap_total = info.get("SwapTotal", 0)
    swap_free = info.get("SwapFree", 0)
    swap = 100 * (swap_total - swap_free) / swap_total if swap_total > 0 else None
    return ram, swap


def load_average() -> float | None:
    text = read_text("/proc/loadavg") or ""
    try:
        return float(text.split()[0])
    except (ValueError, IndexError):
        return None


def physical_disk(name: str) -> bool:
    if name.startswith(("loop", "ram", "zram", "dm-", "md", "fd", "sr", "nbd", "zd")):
        return False
    if re.fullmatch(r"(?:sd[a-z]+|vd[a-z]+|xvd[a-z]+|hd[a-z]+)\d+", name):
        return False
    if re.fullmatch(r"nvme\d+n\d+p\d+|mmcblk\d+p\d+", name):
        return False
    return bool(re.fullmatch(r"[A-Za-z0-9_.!-]+", name))


def disk_counters() -> tuple[int | None, int | None]:
    read_sectors = 0
    written_sectors = 0
    found = False
    for line in (read_text("/proc/diskstats") or "").splitlines():
        parts = line.split()
        if len(parts) < 10 or not physical_disk(parts[2]):
            continue
        try:
            read_sectors += int(parts[5])
            written_sectors += int(parts[9])
            found = True
        except ValueError:
            continue
    if not found:
        return None, None
    # Linux reports these sector counters in fixed 512-byte units.
    return read_sectors * 512, written_sectors * 512


def network_counters() -> tuple[int | None, int | None]:
    received = 0
    sent = 0
    found = False
    virtual = re.compile(r"^(?:lo|veth|docker|br-|virbr|tun|tap|wg|tailscale|cni|podman|zt)")
    for line in (read_text("/proc/net/dev") or "").splitlines()[2:]:
        if ":" not in line:
            continue
        name, counters = line.split(":", 1)
        name = name.strip()
        if not name or virtual.match(name) or not re.fullmatch(r"[A-Za-z0-9_.:-]+", name):
            continue
        fields = counters.split()
        if len(fields) < 9:
            continue
        try:
            received += int(fields[0])
            sent += int(fields[8])
            found = True
        except ValueError:
            continue
    return (received, sent) if found else (None, None)


def gpu_values() -> tuple[float | None, float | None]:
    busy_values: list[float] = []
    vram_used = 0.0
    vram_total = 0.0
    has_vram = False
    for card in sorted(glob.glob("/sys/class/drm/card[0-9]*")):
        if re.search(r"-", Path(card).name):
            continue
        device = Path(card) / "device"
        busy = number(device / "gpu_busy_percent")
        if busy is not None:
            busy_values.append(max(0.0, min(100.0, busy)))
        used = number(device / "mem_info_vram_used")
        total = number(device / "mem_info_vram_total")
        if used is not None and total is not None and total > 0:
            vram_used += used
            vram_total += total
            has_vram = True

    # NVIDIA currently exposes these readings through nvidia-smi rather than
    # sysfs. Run it directly with fixed arguments and a short timeout.
    nvidia = shutil.which("nvidia-smi")
    if nvidia:
        try:
            result = subprocess.run(
                [nvidia, "--query-gpu=utilization.gpu,memory.used,memory.total",
                 "--format=csv,noheader,nounits"],
                capture_output=True, text=True, timeout=0.6, check=False,
            )
            if result.returncode == 0:
                for line in result.stdout.splitlines():
                    fields = [field.strip() for field in line.split(",")]
                    if len(fields) < 3:
                        continue
                    busy, used, total = (float(field) for field in fields[:3])
                    if all(math.isfinite(value) for value in (busy, used, total)):
                        busy_values.append(max(0.0, min(100.0, busy)))
                        if total > 0:
                            # nvidia-smi reports MiB; DRM sysfs reports bytes.
                            vram_used += used * 1024 * 1024
                            vram_total += total * 1024 * 1024
                            has_vram = True
        except (OSError, ValueError, subprocess.TimeoutExpired):
            pass

    gpu = sum(busy_values) / len(busy_values) if busy_values else None
    gpu_memory = 100 * vram_used / vram_total if has_vram and vram_total > 0 else None
    return gpu, gpu_memory


def thermal_values() -> tuple[float | None, float | None]:
    temperatures: list[float] = []
    fans: list[float] = []
    for path in glob.glob("/sys/class/hwmon/hwmon*/temp*_input"):
        raw = number(path)
        if raw is None:
            continue
        celsius = raw / 1000 if abs(raw) >= 1000 else raw
        if -50 <= celsius <= 200:
            temperatures.append(celsius)
    for path in glob.glob("/sys/class/thermal/thermal_zone*/temp"):
        raw = number(path)
        if raw is None:
            continue
        celsius = raw / 1000 if abs(raw) >= 1000 else raw
        if -50 <= celsius <= 200:
            temperatures.append(celsius)
    for path in glob.glob("/sys/class/hwmon/hwmon*/fan*_input"):
        rpm = number(path)
        if rpm is not None and 0 <= rpm <= 100000:
            fans.append(rpm)
    return (max(temperatures) if temperatures else None,
            max(fans) if fans else None)


def battery_power() -> tuple[float | None, str | None]:
    watts = 0.0
    found = False
    states: set[str] = set()
    for supply in glob.glob("/sys/class/power_supply/*"):
        name = Path(supply).name
        kind = (read_text(Path(supply) / "type") or "").lower()
        if kind != "battery" and not name.upper().startswith("BAT"):
            continue
        status = (read_text(Path(supply) / "status") or "").lower()
        if status in {"charging", "discharging", "full", "not charging"}:
            states.add(status)
        power = number(Path(supply) / "power_now")
        if power is not None:
            watts += abs(power) / 1_000_000
            found = True
            continue
        current = number(Path(supply) / "current_now")
        voltage = number(Path(supply) / "voltage_now")
        if current is not None and voltage is not None:
            watts += abs(current * voltage) / 1_000_000_000_000
            found = True
    if not found:
        return None, None
    if len(states) > 1 and "charging" in states and "discharging" in states:
        state = "Mixed"
    elif "discharging" in states:
        state = "Discharging"
    elif "charging" in states:
        state = "Charging"
    elif "full" in states:
        state = "Full"
    else:
        state = "Battery"
    return watts, state


def main() -> None:
    cpu_total, cpu_idle, cores = cpu_counters()
    ram, swap = memory_values(meminfo())
    disk_read, disk_write = disk_counters()
    net_receive, net_send = network_counters()
    gpu, gpu_memory = gpu_values()
    temperature, fan = thermal_values()
    battery, battery_state = battery_power()
    snapshot = {
        "elapsed_ms": time.monotonic_ns() / 1_000_000,
        "time_ms": time.time_ns() / 1_000_000,
        "cpu_total": cpu_total,
        "cpu_idle": cpu_idle,
        "cpu_cores": cores,
        "memory": ram,
        "swap": swap,
        "load": load_average(),
        "gpu": gpu,
        "gpu_memory": gpu_memory,
        "disk_read_bytes": disk_read,
        "disk_write_bytes": disk_write,
        "network_receive_bytes": net_receive,
        "network_send_bytes": net_send,
        "temperature_c": temperature,
        "fan_rpm": fan,
        "battery_watts": battery,
        "battery_state": battery_state,
    }
    print(json.dumps(snapshot, separators=(",", ":")))


def load_average() -> float | None:
    text = read_text("/proc/loadavg") or ""
    try:
        value = float(text.split()[0])
        return value if math.isfinite(value) else None
    except (ValueError, IndexError):
        return None


if __name__ == "__main__":
    main()
