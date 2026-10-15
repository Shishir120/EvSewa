from datetime import datetime

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field

from app.services.stations import STATIONS
from app.legacy.simulation.virtual_bookings import add_booking, add_booking_with_start, list_bookings

router = APIRouter(prefix="/virtual-bookings", tags=["virtual-bookings"])


class VirtualBookingCreate(BaseModel):
    station_id: int
    user_name: str = "virtual_user"
    minutes: int = Field(default=30, ge=1, le=300)
    start_time_ampm: str | None = None


@router.get("")
def get_virtual_bookings():
    return [
        {
            "station_id": booking.station_id,
            "user_name": booking.user_name,
            "start_time": booking.start_time.isoformat(),
            "end_time": booking.end_time.isoformat(),
        }
        for booking in list_bookings()
    ]


@router.post("")
def add_virtual_booking(payload: VirtualBookingCreate):
    if not any(station["id"] == payload.station_id for station in STATIONS):
        raise HTTPException(status_code=400, detail="Invalid station_id")
    if payload.start_time_ampm:
        try:
            parsed_time = datetime.strptime(payload.start_time_ampm.strip().upper(), "%I:%M %p")
        except ValueError:
            raise HTTPException(status_code=400, detail="start_time_ampm must be like '03:30 PM'")

        now_local = datetime.now()
        start_time = now_local.replace(
            hour=parsed_time.hour,
            minute=parsed_time.minute,
            second=0,
            microsecond=0,
        )
        if start_time < now_local:
            raise HTTPException(status_code=400, detail="Virtual booking start time must be in the future today")
        booking = add_booking_with_start(
            station_id=payload.station_id,
            minutes=payload.minutes,
            user_name=payload.user_name,
            start_time=start_time,
        )
    else:
        booking = add_booking(
            station_id=payload.station_id,
            minutes=payload.minutes,
            user_name=payload.user_name,
        )
    return {
        "station_id": booking.station_id,
        "user_name": booking.user_name,
        "start_time": booking.start_time.isoformat(),
        "end_time": booking.end_time.isoformat(),
    }
