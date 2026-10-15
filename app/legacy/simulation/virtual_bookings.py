from dataclasses import dataclass
from datetime import datetime, timedelta


@dataclass
class VirtualBooking:
    station_id: int
    start_time: datetime
    end_time: datetime
    user_name: str


_virtual_bookings: list[VirtualBooking] = []


def cleanup(now: datetime | None = None) -> None:
    now = now or datetime.now()
    _virtual_bookings[:] = [b for b in _virtual_bookings if b.end_time > now]


def add_booking(station_id: int, minutes: int, user_name: str) -> VirtualBooking:
    now = datetime.now()
    booking = add_booking_with_start(
        station_id=station_id,
        minutes=minutes,
        user_name=user_name,
        start_time=now,
    )
    return booking


def add_booking_with_start(
    station_id: int,
    minutes: int,
    user_name: str,
    start_time: datetime,
) -> VirtualBooking:
    booking = VirtualBooking(
        station_id=station_id,
        start_time=start_time,
        end_time=start_time + timedelta(minutes=max(minutes, 1)),
        user_name=user_name,
    )
    _virtual_bookings.append(booking)
    return booking


def list_bookings(now: datetime | None = None) -> list[VirtualBooking]:
    cleanup(now)
    return list(_virtual_bookings)
