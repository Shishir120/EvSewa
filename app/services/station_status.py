from datetime import datetime, timedelta

from app.db.models import Reservation, StationControl
from app.services.station_controls import port_is_paused, station_is_paused


def _minutes_from_now(now: datetime, dt: datetime) -> float:
    return max((dt - now).total_seconds() / 60, 0.0)


def _group_by_station(
    reservations: list[Reservation],
) -> dict[int, list[Reservation]]:
    grouped: dict[int, list[Reservation]] = {}
    for reservation in reservations:
        grouped.setdefault(reservation.station_id, []).append(reservation)
    return grouped


def _group_controls_by_station(
    controls: list[StationControl],
) -> dict[int, list[StationControl]]:
    grouped: dict[int, list[StationControl]] = {}
    for control in controls:
        grouped.setdefault(control.station_id, []).append(control)
    return grouped


def _active_reservations(reservations: list[Reservation], now: datetime) -> list[Reservation]:
    return [
        r
        for r in reservations
        if r.status not in {"cancelled", "completed", "queued"}
        and r.start_time <= now
        and r.end_time >= now
    ]


def _port_statuses(
    station: dict,
    reservations: list[Reservation],
    controls: list[StationControl],
    now: datetime,
) -> list[dict]:
    ports = station.get("ports") or []
    station_pause = station_is_paused(controls, station["id"])
    statuses: list[dict] = []
    for port in ports:
        port_number = int(port.get("port_number") or 0)
        active = next(
            (
                reservation
                for reservation in reservations
                if reservation.port_number == port_number
                and reservation.status not in {"cancelled", "completed", "queued"}
                and reservation.start_time <= now
                and reservation.end_time >= now
            ),
            None,
        )
        port_pause = port_is_paused(controls, station["id"], port_number)
        pause = station_pause or port_pause
        statuses.append(
            {
                **port,
                "packed": active is not None or pause is not None,
                "available": active is None and pause is None,
                "paused": pause is not None,
                "paused_until": pause.ends_at if pause else None,
                "pause_reason": pause.reason if pause else None,
                "active_reservation_id": active.id if active else None,
                "active_until": active.end_time.isoformat() if active else None,
                "active_charge_percent": _reservation_percent(active, now) if active else None,
            }
        )
    return statuses


def _timeline_events(
    reservations: list[Reservation],
    now: datetime,
    horizon_end: datetime,
) -> list[tuple[datetime, int]]:
    events: list[tuple[datetime, int]] = []
    for reservation in reservations:
        if reservation.end_time < now or reservation.status in {"cancelled", "completed", "queued"}:
            continue
        if now < reservation.start_time <= horizon_end:
            events.append((max(reservation.start_time, now), 1))
        if reservation.end_time <= horizon_end:
            events.append((reservation.end_time, -1))
    events.sort(key=lambda x: x[0])
    return events


def build_station_snapshots(
    stations: list[dict],
    reservations: list[Reservation],
    now: datetime,
    horizon_minutes: int = 60,
    review_summary: dict[int, tuple[float | None, int]] | None = None,
    controls: list[StationControl] | None = None,
) -> list[dict]:
    grouped = _group_by_station(reservations)
    control_groups = _group_controls_by_station(controls or [])
    horizon_end = now + timedelta(minutes=horizon_minutes)
    snapshots: list[dict] = []

    for station in stations:
        station_id = station["id"]
        station_controls = control_groups.get(station_id, [])
        station_pause = station_is_paused(station_controls, station_id)
        num_slots = max(1, int(station.get("num_chargers") or len(station.get("ports") or []) or 1))
        station_reservations = grouped.get(station_id, [])
        active_reservations = _active_reservations(station_reservations, now)
        active_count = len(active_reservations)
        packed = active_count >= num_slots or station_pause is not None
        queue_now = max(
            sum(1 for r in station_reservations if r.status == "queued" and r.end_time >= now),
            0,
        )
        paused_ports = sum(1 for control in station_controls if control.port_number is not None)
        available_slots = 0 if station_pause else max(num_slots - active_count - paused_ports, 0)

        queued_count = sum(
            1
            for r in station_reservations
            if r.status in {"queued", "upcoming"} and r.end_time >= now
        )
        active_end_times = sorted(r.end_time for r in active_reservations)
        next_slot_free_in = (
            round(_minutes_from_now(now, active_end_times[0]), 2) if active_end_times else 0.0
        )
        if station_pause is not None:
            next_slot_free_in = max(round(_minutes_from_now(now, station_pause.ends_at), 2), next_slot_free_in)

        estimated_wait = 0.0
        if packed and active_end_times:
            idx = min(max(queue_now - 1, 0), len(active_end_times) - 1)
            estimated_wait = round(_minutes_from_now(now, active_end_times[idx]), 2)
        if station_pause is not None:
            estimated_wait = max(estimated_wait, round(_minutes_from_now(now, station_pause.ends_at), 2))

        events = _timeline_events(station_reservations, now, horizon_end)
        occ = active_count
        max_queue_1h = queue_now
        minutes_until_packed = None if station_pause is None else 0.0

        i = 0
        while i < len(events):
            ts = events[i][0]
            delta_at_ts = 0
            while i < len(events) and events[i][0] == ts:
                delta_at_ts += events[i][1]
                i += 1
            occ += delta_at_ts
            queue = max(occ - num_slots, 0)
            if queue > max_queue_1h:
                max_queue_1h = queue
            if minutes_until_packed is None and occ >= num_slots:
                minutes_until_packed = round(_minutes_from_now(now, ts), 2)

        active_percent = None
        if active_reservations:
            active_percent = _reservation_percent(active_reservations[0], now)

        port_statuses = _port_statuses(station, station_reservations, station_controls, now)

        snapshots.append(
            {
                "station_id": station_id,
                "name": station["name"],
                "num_chargers": num_slots,
                "location": station["location"],
                "latitude": station["latitude"],
                "longitude": station["longitude"],
                "active_reservations": active_count,
                "available_chargers": available_slots,
                "occupancy_percent": round(min((active_count / num_slots) * 100, 100), 2),
                "projected_queue_next_hour": max_queue_1h,
                "packed": packed,
                "paused": station_pause is not None,
                "paused_until": station_pause.ends_at if station_pause else None,
                "pause_reason": station_pause.reason if station_pause else None,
                "queue_size": queue_now,
                "estimated_wait_minutes": estimated_wait,
                "next_slot_free_in_minutes": next_slot_free_in,
                "minutes_until_packed": minutes_until_packed,
                "active_charge_percent": active_percent,
                "queued_count": queued_count,
                "ports": port_statuses,
                "avg_rating": review_summary.get(station_id, (None, 0))[0]
                if review_summary
                else None,
                "review_count": review_summary.get(station_id, (None, 0))[1]
                if review_summary
                else 0,
            }
        )

    return snapshots


def _reservation_percent(reservation: Reservation | None, now: datetime) -> int | None:
    if reservation is None:
        return None
    if reservation.current_percent is None or reservation.target_percent is None:
        return None
    if now <= reservation.start_time:
        return reservation.current_percent
    if now >= reservation.end_time:
        return reservation.target_percent
    elapsed = max((now - reservation.start_time).total_seconds(), 0)
    delta = reservation.target_percent - reservation.current_percent
    if delta <= 0:
        return reservation.current_percent
    percent = reservation.current_percent + int(elapsed // 5)
    return min(reservation.target_percent, percent)
