import json
import re
from pathlib import Path

DEFAULT_PRICE_PER_KWH = 5.0
DEFAULT_POWER_KW = 30.0


def _parse_power_kw(value: str | None) -> float | None:
    if not value:
        return None
    match = re.search(r"(\d+(\.\d+)?)", value)
    if not match:
        return None
    try:
        return float(match.group(1))
    except ValueError:
        return None


def _normalize_slot_type(value: str | None) -> str | None:
    if not value:
        return None
    raw = value.strip()
    if not raw:
        return None
    upper = raw.upper()
    if upper in {"AC", "DC"}:
        return upper
    if upper in {"CCS2", "CCS-2", "CCS 2"}:
        return "CCS2"
    if upper in {"TYPE2", "TYPE 2", "TYPE-2"}:
        return "Type2"
    return raw


def _load_source() -> list[dict]:
    path = Path(__file__).resolve().parents[1] / "data" / "stations.json"
    with path.open("r", encoding="utf-8") as handle:
        data = json.load(handle)
    return data if isinstance(data, list) else []


def _normalize_port(port: dict, port_number: int) -> dict:
    slot_type = _normalize_slot_type(port.get("type") or port.get("plug")) or "AC"
    return {
        "port_number": port_number,
        "label": port.get("label") or f"Port {port_number}",
        "plug": port.get("plug") or "type2",
        "power": port.get("power") or "7.2Kw",
        "type": slot_type,
    }


def _build_station(entry: dict, station_id: int) -> dict:
    raw_ports = entry.get("ports") or []
    raw_plugs = entry.get("plugs") or []
    ports_source = raw_ports if raw_ports else raw_plugs
    ports: list[dict] = []
    for idx, port in enumerate(ports_source, start=1):
        if isinstance(port, dict):
            port_number = int(port.get("port_number") or idx)
            ports.append(_normalize_port(port, port_number))

    if not ports:
        ports = [_normalize_port({}, 1)]

    plug_powers: list[float] = []
    slot_types: list[str] = []
    for port in ports:
        power_kw = _parse_power_kw(str(port.get("power", "")))
        if power_kw is not None:
            plug_powers.append(power_kw)
        slot = _normalize_slot_type(port.get("type") or port.get("plug"))
        if slot and slot not in slot_types:
            slot_types.append(slot)

    if not slot_types:
        slot_types = ["AC"]

    avg_power_kw = (
        sum(plug_powers) / len(plug_powers) if plug_powers else DEFAULT_POWER_KW
    )

    def _to_float(value: str | None) -> float:
        try:
            return float(value)
        except (TypeError, ValueError):
            return 0.0

    city = entry.get("city") or ""
    address = entry.get("address") or ""
    location_parts = [part for part in (city, address) if part]
    location = ", ".join(location_parts) if location_parts else entry.get("name", "Unknown")

    return {
        "id": station_id,
        "name": entry.get("name", f"Station {station_id}"),
        "city": city,
        "province": entry.get("province") or "",
        "address": address,
        "telephone": entry.get("telephone") or "",
        "types": entry.get("type") or [],
        "latitude": _to_float(entry.get("latitude")),
        "longitude": _to_float(entry.get("longitude")),
        "plugs": ports,
        "ports": ports,
        "amenities": entry.get("amenities") or [],
        "num_chargers": max(1, len(ports)),
        "slot_types": slot_types,
        "avg_power_kw": round(avg_power_kw, 2),
        "price_per_kwh": DEFAULT_PRICE_PER_KWH,
        "location": location,
    }


STATIONS = [_build_station(entry, idx + 1) for idx, entry in enumerate(_load_source())]
