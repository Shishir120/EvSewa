from datetime import datetime, timezone

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from app.services.auth import get_current_user
from app.db.database import get_db
from app.db.models import Reservation, User
from app.services.reservation_availability import station_has_capacity
from app.db.schemas import SimulationRequest, SimulationResponse, StationOccupancyOut, StationOut
from app.legacy.simulation.simulation_service import DemandWindow, PackedWindow, ReservedArrival, run_simulation
from app.services.station_status import build_station_snapshots
from app.services.stations import STATIONS
from app.legacy.simulation.virtual_bookings import list_bookings

router = APIRouter(tags=["simulation"])


@router.get("/stations", response_model=list[StationOut], summary="List charging stations")
def list_stations():
    return STATIONS


@router.get(
    "/stations/occupancy",
    response_model=list[StationOccupancyOut],
    summary="Get station occupancy snapshot",
)
def station_occupancy(db: Session = Depends(get_db)):
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    reservations = db.query(Reservation).filter(Reservation.end_time >= now).all()
    virtuals = list_bookings(now)
    return build_station_snapshots(
        STATIONS,
        reservations + virtuals,
        now,
        horizon_minutes=60,
    )


@router.get("/stations/{station_id}/availability", summary="Check station availability for time window")
def station_availability(
    station_id: int,
    start_time: datetime,
    end_time: datetime,
    db: Session = Depends(get_db),
):
    station = next((s for s in STATIONS if s["id"] == station_id), None)
    if not station:
        return {"available": False, "reason": "invalid_station"}
    if end_time <= start_time:
        return {"available": False, "reason": "invalid_window"}

    available = station_has_capacity(
        db,
        station_id=station_id,
        station_capacity=station["num_chargers"],
        start_time=start_time,
        end_time=end_time,
    )
    return {
        "available": available,
        "reason": "ok" if available else "fully_booked",
        "station_id": station_id,
        "start_time": start_time,
        "end_time": end_time,
    }


@router.post("/simulation/run", response_model=SimulationResponse, summary="Run charging simulation")
def run_station_simulation(
    payload: SimulationRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    reservations = (
        db.query(Reservation)
        .filter(Reservation.end_time >= now)
        .order_by(Reservation.start_time.asc())
        .all()
    )

    reserved_arrivals: list[ReservedArrival] = []
    for reservation in reservations:
        start_minutes = max(0, (reservation.start_time - now).total_seconds() / 60)
        if start_minutes > payload.sim_time_minutes:
            continue

        duration_minutes = max(
            5,
            int((reservation.end_time - reservation.start_time).total_seconds() / 60),
        )
        reserved_arrivals.append(
            ReservedArrival(
                station_id=reservation.station_id,
                arrival_time=start_minutes,
                charge_duration=duration_minutes,
                name=f"RES-{reservation.id}-U{reservation.user_id}",
            )
        )

    result = run_simulation(
        station_defs=STATIONS,
        sim_time_minutes=payload.sim_time_minutes,
        arrival_rate_per_minute=payload.arrival_rate_per_minute,
        reservation_probability=payload.reservation_probability,
        seed=payload.seed,
        reserved_arrivals=reserved_arrivals,
        demand_windows=[
            DemandWindow(
                start_minute=window.start_minute,
                end_minute=window.end_minute,
                multiplier=window.multiplier,
                station_id=window.station_id,
            )
            for window in payload.demand_windows
            if window.end_minute > window.start_minute
        ],
        packed_windows=[
            PackedWindow(
                station_id=window.station_id,
                start_minute=window.start_minute,
                end_minute=window.end_minute,
                arrival_interval_minutes=window.arrival_interval_minutes,
                charge_duration_minutes=window.charge_duration_minutes,
                arrival_burst=window.arrival_burst,
            )
            for window in payload.packed_windows
            if window.end_minute > window.start_minute
        ],
    )
    return result
