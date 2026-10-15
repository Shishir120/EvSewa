from __future__ import annotations

from datetime import datetime, timedelta

from app.db.models import Reservation


def first_available_start(
    reservations: list[Reservation],
    candidate_start: datetime,
    duration: timedelta,
    gap: timedelta,
) -> datetime:
    start = candidate_start
    items = sorted(
        reservations,
        key=lambda r: (
            r.start_time,
            r.end_time,
            (r.id or 0),
        ),
    )
    for reservation in items:
        if reservation.end_time <= start:
            continue
        if reservation.start_time >= start + duration:
            break
        start = reservation.end_time + gap
    return start

