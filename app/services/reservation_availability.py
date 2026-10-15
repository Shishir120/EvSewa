from datetime import datetime

from sqlalchemy.orm import Session

from app.db.models import Reservation
from app.services.station_controls import interval_blocking_control


def _max_concurrent_in_window(
    entries: list[Reservation],
    window_start: datetime,
    window_end: datetime,
) -> int:
    active = 0
    events: list[tuple[datetime, int]] = []

    for entry in entries:
        if entry.start_time < window_end and entry.end_time > window_start:
            if entry.start_time < window_start and entry.end_time > window_start:
                active += 1
            if window_start <= entry.start_time < window_end:
                events.append((entry.start_time, 1))
            if window_start < entry.end_time <= window_end:
                events.append((entry.end_time, -1))

    peak = active
    for _ts, delta in sorted(events, key=lambda item: (item[0], item[1])):
        active += delta
        if active > peak:
            peak = active
    return peak


def station_has_capacity(
    db: Session,
    station_id: int,
    station_capacity: int,
    start_time: datetime,
    end_time: datetime,
    exclude_reservation_id: int | None = None,
    port_number: int | None = None,
) -> bool:
    if end_time <= start_time:
        return False

    blocking_control = interval_blocking_control(
        db,
        station_id=station_id,
        start_time=start_time,
        end_time=end_time,
        port_number=port_number,
    )
    if blocking_control is not None:
        return False

    query = db.query(Reservation).filter(
        Reservation.station_id == station_id,
        Reservation.status.notin_(["cancelled", "completed"]),
        Reservation.start_time < end_time,
        Reservation.end_time > start_time,
    )
    if exclude_reservation_id is not None:
        query = query.filter(Reservation.id != exclude_reservation_id)
    if port_number is not None:
        query = query.filter(Reservation.port_number == port_number)
        existing = query.first()
        return existing is None

    if station_capacity <= 1:
        existing = query.first()
        return existing is None

    reservations = query.all()
    peak = _max_concurrent_in_window(
        reservations,
        window_start=start_time,
        window_end=end_time,
    )
    return peak < station_capacity
