import os
import random
import shutil
from datetime import datetime, timedelta
from pathlib import Path
from uuid import uuid4

from fastapi import APIRouter, Depends, File, HTTPException, UploadFile
from sqlalchemy.orm import Session

from app.services.auth import get_current_user
from app.db.database import get_db
from app.services.email_service import send_delete_account_otp
from app.db.models import Reservation, Review, User, Vehicle
from app.services.scheduling import first_available_start
from app.services.reservation_availability import station_has_capacity
from app.services.station_controls import interval_blocking_control, next_unblocked_start
from app.core.security import hash_password, verify_password
from app.db.schemas import (
    ChangePasswordRequest,
    ChargingHistoryOut,
    DeleteAccountVerify,
    NameUpdate,
    PhoneUpdate,
    PreferenceUpdate,
    ReservationCreate,
    ReservationHistoryOut,
    ReservationQuickCreate,
    ReservationQueueCreate,
    ReservationUpdate,
    ReservationView,
    UserProfileOut,
    VehicleCreate,
    VehicleOut,
    VehicleUpdate,
)
from app.services.stations import STATIONS

router = APIRouter(prefix="/profile", tags=["profile"])
QUEUE_GAP_SECONDS = 30


def _station_by_id(station_id: int) -> dict | None:
    return next((station for station in STATIONS if station["id"] == station_id), None)


def _station_ports(station: dict) -> list[dict]:
    ports = station.get("ports") or station.get("plugs") or []
    return [port for port in ports if isinstance(port, dict)] or [{"port_number": 1, "label": "Port 1"}]


def _station_port_numbers(station: dict) -> list[int]:
    numbers: list[int] = []
    for index, port in enumerate(_station_ports(station), start=1):
        try:
            numbers.append(int(port.get("port_number") or index))
        except (TypeError, ValueError):
            numbers.append(index)
    return numbers or [1]


def _validate_port_number(station: dict, port_number: int | None) -> int | None:
    if port_number is None:
        return None
    available_ports = set(_station_port_numbers(station))
    if port_number not in available_ports:
        raise HTTPException(status_code=400, detail="Invalid port_number for station")
    return port_number


def _port_label(port_number: int | None) -> str | None:
    return f"Port {port_number}" if port_number else None


def _port_type(station: dict, port_number: int | None) -> str | None:
    if port_number is None:
        slot_types = station.get("slot_types") or []
        return slot_types[0] if slot_types else None
    for port in _station_ports(station):
        try:
            current_port = int(port.get("port_number") or 0)
        except (TypeError, ValueError):
            continue
        if current_port == port_number:
            return (port.get("type") or port.get("plug") or None)
    slot_types = station.get("slot_types") or []
    return slot_types[0] if slot_types else None


def _active_or_scheduled_reservations_for_port(
    db: Session,
    station_id: int,
    port_number: int,
    now: datetime,
) -> list[Reservation]:
    return (
        db.query(Reservation)
        .filter(
            Reservation.station_id == station_id,
            Reservation.port_number == port_number,
            Reservation.status.notin_(["cancelled", "completed"]),
            Reservation.end_time >= now,
        )
        .order_by(Reservation.start_time.asc(), Reservation.id.asc())
        .all()
    )


def _choose_best_port(
    db: Session,
    station: dict,
    requested_start: datetime,
    duration_seconds: int,
    preferred_port_number: int | None,
    now: datetime,
) -> tuple[int, datetime, bool]:
    duration = timedelta(seconds=duration_seconds)
    if preferred_port_number is not None:
        blocking_control = interval_blocking_control(
            db,
            station_id=station["id"],
            start_time=requested_start,
            end_time=requested_start + duration,
            port_number=preferred_port_number,
        )
        if blocking_control is not None:
            until = blocking_control.ends_at.strftime("%I:%M %p").lstrip("0")
            reason = (blocking_control.reason or "").strip()
            detail = reason or f"Port {preferred_port_number} is under maintenance until {until}."
            raise HTTPException(status_code=409, detail=detail)

        reservations = _active_or_scheduled_reservations_for_port(
            db,
            station_id=station["id"],
            port_number=preferred_port_number,
            now=now,
        )
        available = station_has_capacity(
            db,
            station_id=station["id"],
            station_capacity=1,
            start_time=requested_start,
            end_time=requested_start + duration,
            port_number=preferred_port_number,
        )
        if available:
            return preferred_port_number, requested_start, False
        queued_start = first_available_start(
            reservations,
            candidate_start=requested_start,
            duration=duration,
            gap=timedelta(seconds=QUEUE_GAP_SECONDS),
        )
        return preferred_port_number, queued_start, True

    best_available: int | None = None
    best_queued_port: int | None = None
    best_queued_start: datetime | None = None
    for port_number in _station_port_numbers(station):
        available = station_has_capacity(
            db,
            station_id=station["id"],
            station_capacity=1,
            start_time=requested_start,
            end_time=requested_start + duration,
            port_number=port_number,
        )
        if available and best_available is None:
            best_available = port_number
            continue
        reservations = _active_or_scheduled_reservations_for_port(
            db,
            station_id=station["id"],
            port_number=port_number,
            now=now,
        )
        queued_start = first_available_start(
            reservations,
            candidate_start=requested_start,
            duration=duration,
            gap=timedelta(seconds=QUEUE_GAP_SECONDS),
        )
        queued_start = next_unblocked_start(
            db,
            station_id=station["id"],
            candidate_start=queued_start,
            duration=duration,
            gap=timedelta(seconds=QUEUE_GAP_SECONDS),
            port_number=port_number,
        )
        if best_queued_start is None or queued_start < best_queued_start:
            best_queued_port = port_number
            best_queued_start = queued_start

    if best_available is not None:
        return best_available, requested_start, False
    if best_queued_port is not None and best_queued_start is not None:
        return best_queued_port, best_queued_start, True
    raise HTTPException(status_code=409, detail="No charging ports available for this station")


def _promote_next_queued_reservation(
    db: Session,
    station_id: int,
    port_number: int | None,
    now: datetime,
) -> None:
    if port_number is None:
        return
    next_in_queue = (
        db.query(Reservation)
        .filter(
            Reservation.station_id == station_id,
            Reservation.port_number == port_number,
            Reservation.status == "queued",
            Reservation.end_time >= now,
        )
        .order_by(Reservation.start_time.asc(), Reservation.id.asc())
        .first()
    )
    if not next_in_queue:
        return

    delta = max(
        (next_in_queue.target_percent or 0) - (next_in_queue.current_percent or 0),
        1,
    )
    duration_seconds = (delta * 5) + 120
    next_start = next_unblocked_start(
        db,
        station_id=station_id,
        candidate_start=now + timedelta(seconds=QUEUE_GAP_SECONDS),
        duration=timedelta(seconds=duration_seconds),
        gap=timedelta(seconds=QUEUE_GAP_SECONDS),
        port_number=port_number,
    )
    next_in_queue.start_time = next_start
    next_in_queue.end_time = next_start + timedelta(seconds=duration_seconds)
    next_in_queue.status = "upcoming"
    db.commit()
    db.refresh(next_in_queue)


def _serialize_reservation_with_queue(
    db: Session,
    reservation: Reservation,
    now: datetime,
) -> dict:
    queue_position = None
    queue_ahead = None
    reservation_port = reservation.port_number or 1
    if reservation.status not in {"cancelled", "completed"} and reservation.end_time >= now:
        queued = (
            db.query(Reservation)
            .filter(
                Reservation.station_id == reservation.station_id,
                Reservation.port_number == reservation_port,
                Reservation.status.notin_(["cancelled", "completed"]),
                Reservation.end_time >= now,
            )
            .order_by(Reservation.start_time.asc(), Reservation.id.asc())
            .all()
        )
        for idx, item in enumerate(queued):
            if item.id == reservation.id:
                queue_position = idx + 1
                queue_ahead = idx
                break

    return {
        "id": reservation.id,
        "station_id": reservation.station_id,
        "start_time": reservation.start_time,
        "end_time": reservation.end_time,
        "current_percent": reservation.current_percent,
        "target_percent": reservation.target_percent,
        "requested_kwh": reservation.requested_kwh,
        "estimated_price": reservation.estimated_price,
        "slot_type": reservation.slot_type,
        "port_number": reservation_port,
        "port_label": _port_label(reservation_port),
        "queue_position": queue_position,
        "queue_ahead": queue_ahead,
        "status": reservation.status,
        "created_at": reservation.created_at,
    }


@router.get("/", response_model=UserProfileOut, summary="Get my profile")
async def get_profile(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Return user profile with vehicle info and reservation history.
    """
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    return user


@router.post("/upload-picture", summary="Upload profile picture")
async def upload_profile_picture(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Upload and update profile picture (returns local file path).
    """
    if not file.filename:
        raise HTTPException(status_code=400, detail="Missing file name")

    ext = Path(file.filename).suffix.lower()
    allowed_exts = {".jpg", ".jpeg", ".png", ".webp"}
    if ext not in allowed_exts:
        raise HTTPException(status_code=400, detail="Unsupported file type")

    user_upload_dir = os.path.join("uploads", str(current_user.id))
    os.makedirs(user_upload_dir, exist_ok=True)

    generated_name = f"{uuid4().hex}{ext}"
    file_location = os.path.join(user_upload_dir, generated_name)

    data = await file.read()
    with open(file_location, "wb") as saved_file:
        saved_file.write(data)

    current_user.profile_picture = file_location
    db.commit()
    db.refresh(current_user)

    return {"profile_picture": file_location}


@router.delete("/upload-picture", summary="Clear profile picture")
async def clear_profile_picture(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    user.profile_picture = None
    db.commit()
    db.refresh(user)
    return user


@router.post("/reservations", response_model=ReservationView, summary="Create reservation")
async def create_reservation(
    payload: ReservationCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    now = datetime.now()
    existing_user = (
        db.query(Reservation)
        .filter(
            Reservation.user_id == current_user.id,
            Reservation.status.notin_(["cancelled", "completed"]),
            Reservation.end_time >= now,
        )
        .first()
    )
    if existing_user:
        raise HTTPException(status_code=409, detail="You already have an active booking")

    station = _station_by_id(payload.station_id)
    if not station:
        raise HTTPException(status_code=400, detail="Invalid station_id")
    if payload.end_time <= payload.start_time:
        raise HTTPException(status_code=400, detail="end_time must be after start_time")

    chosen_port = _validate_port_number(station, payload.port_number)
    if chosen_port is None:
        requested_duration = max(int((payload.end_time - payload.start_time).total_seconds()), 1)
        chosen_port, chosen_start, queued = _choose_best_port(
            db,
            station=station,
            requested_start=payload.start_time,
            duration_seconds=requested_duration,
            preferred_port_number=None,
            now=now,
        )
        start_time = chosen_start
        end_time = chosen_start + timedelta(seconds=requested_duration)
        status = "queued" if queued else payload.status
    else:
        if not station_has_capacity(
            db,
            station_id=payload.station_id,
            station_capacity=1,
            start_time=payload.start_time,
            end_time=payload.end_time,
            port_number=chosen_port,
        ):
            raise HTTPException(status_code=409, detail="Selected port is fully booked for that time")
        start_time = payload.start_time
        end_time = payload.end_time
        status = payload.status

    reservation = Reservation(
        user_id=current_user.id,
        station_id=payload.station_id,
        port_number=chosen_port,
        start_time=start_time,
        end_time=end_time,
        status=status,
        slot_type=_port_type(station, chosen_port),
    )
    db.add(reservation)
    db.commit()
    db.refresh(reservation)
    return _serialize_reservation_with_queue(db, reservation, now)


@router.post(
    "/reservations/quick",
    response_model=ReservationView,
    summary="Quick reserve (today time + target percent)",
)
async def create_quick_reservation(
    payload: ReservationQuickCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    now = datetime.now()
    existing_user = (
        db.query(Reservation)
        .filter(
            Reservation.user_id == current_user.id,
            Reservation.status.notin_(["cancelled", "completed"]),
            Reservation.end_time >= now,
        )
        .first()
    )
    if existing_user:
        raise HTTPException(status_code=409, detail="You already have an active booking")
    station = _station_by_id(payload.station_id)
    if not station:
        raise HTTPException(status_code=400, detail="Invalid station_id")

    try:
        parsed_time = datetime.strptime(payload.start_time_ampm.strip().upper(), "%I:%M %p")
    except ValueError:
        raise HTTPException(status_code=400, detail="start_time_ampm must be like '03:30 PM'")

    now_local = datetime.now()
    requested_start = now_local.replace(
        hour=parsed_time.hour,
        minute=parsed_time.minute,
        second=0,
        microsecond=0,
    )
    if requested_start.date() != now_local.date():
        raise HTTPException(status_code=400, detail="Reservation must be for today only")
    if requested_start <= now_local:
        raise HTTPException(status_code=400, detail="Start time must be in the future today")

    vehicle = None
    if payload.vehicle_id is not None:
        vehicle = (
            db.query(Vehicle)
            .filter(Vehicle.id == payload.vehicle_id, Vehicle.user_id == current_user.id)
            .first()
        )
    if vehicle is None:
        vehicle = db.query(Vehicle).filter(Vehicle.user_id == current_user.id).first()

    if payload.target_percent <= payload.current_percent:
        raise HTTPException(
            status_code=400,
            detail="target_percent must be greater than current_percent",
        )

    battery_capacity_kwh = payload.battery_capacity_kwh
    delta_percent = payload.target_percent - payload.current_percent
    requested_kwh = round((battery_capacity_kwh * delta_percent) / 100, 2)
    duration_seconds = (delta_percent * 5) + 120
    requested_end = requested_start + timedelta(seconds=duration_seconds)
    if requested_end.date() != now_local.date():
        raise HTTPException(
            status_code=400,
            detail="Calculated charging window crosses today boundary; choose earlier time/lower percent",
        )

    preferred_port = _validate_port_number(station, payload.port_number)
    chosen_port, start_time, queued = _choose_best_port(
        db,
        station=station,
        requested_start=requested_start,
        duration_seconds=duration_seconds,
        preferred_port_number=preferred_port,
        now=now_local,
    )
    end_time = start_time + timedelta(seconds=duration_seconds)
    if end_time.date() != now_local.date():
        raise HTTPException(
            status_code=409,
            detail="No slot available today for that target percent; choose an earlier time or lower target",
        )

    slot_type = _port_type(station, chosen_port)
    estimated_price = round(requested_kwh * float(station.get("price_per_kwh", 0.22)), 2)

    reservation = Reservation(
        user_id=current_user.id,
        station_id=payload.station_id,
        port_number=chosen_port,
        start_time=start_time,
        end_time=end_time,
        current_percent=payload.current_percent,
        target_percent=payload.target_percent,
        requested_kwh=requested_kwh,
        estimated_price=estimated_price,
        slot_type=slot_type,
        status="queued" if queued else "upcoming",
    )
    db.add(reservation)
    db.commit()
    db.refresh(reservation)
    return _serialize_reservation_with_queue(db, reservation, now_local)


@router.post(
    "/reservations/queue",
    response_model=ReservationView,
    summary="Join queue (auto start when slot free)",
)
async def join_queue(
    payload: ReservationQueueCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    now = datetime.now()
    existing_user = (
        db.query(Reservation)
        .filter(
            Reservation.user_id == current_user.id,
            Reservation.status.notin_(["cancelled", "completed"]),
            Reservation.end_time >= now,
        )
        .first()
    )
    if existing_user:
        raise HTTPException(status_code=409, detail="You already have an active booking")
    station = _station_by_id(payload.station_id)
    if not station:
        raise HTTPException(status_code=400, detail="Invalid station_id")
    if payload.target_percent <= payload.current_percent:
        raise HTTPException(
            status_code=400,
            detail="target_percent must be greater than current_percent",
        )

    delta_percent = payload.target_percent - payload.current_percent
    battery_capacity_kwh = payload.battery_capacity_kwh
    requested_kwh = round((battery_capacity_kwh * delta_percent) / 100, 2)
    duration_seconds = (delta_percent * 5) + 120

    preferred_port = _validate_port_number(station, payload.port_number)
    chosen_port, start_time, _queued = _choose_best_port(
        db,
        station=station,
        requested_start=now,
        duration_seconds=duration_seconds,
        preferred_port_number=preferred_port,
        now=now,
    )
    end_time = start_time + timedelta(seconds=duration_seconds)

    slot_type = _port_type(station, chosen_port)
    estimated_price = round(requested_kwh * float(station.get("price_per_kwh", 0.22)), 2)

    reservation = Reservation(
        user_id=current_user.id,
        station_id=payload.station_id,
        port_number=chosen_port,
        start_time=start_time,
        end_time=end_time,
        current_percent=payload.current_percent,
        target_percent=payload.target_percent,
        requested_kwh=requested_kwh,
        estimated_price=estimated_price,
        slot_type=slot_type,
        status="queued",
    )
    db.add(reservation)
    db.commit()
    db.refresh(reservation)
    return _serialize_reservation_with_queue(db, reservation, now)


@router.post("/vehicles", response_model=VehicleOut, summary="Add vehicle")
async def add_vehicle(
    payload: VehicleCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    vehicle = Vehicle(
        user_id=current_user.id,
        type=payload.type,
        model=payload.model,
        connector_types=payload.connector_types,
    )
    db.add(vehicle)
    db.commit()
    db.refresh(vehicle)
    return vehicle


@router.post("/vehicles/{vehicle_id}/upload-photo", response_model=VehicleOut)
async def upload_vehicle_photo(
    vehicle_id: int,
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    vehicle = (
        db.query(Vehicle)
        .filter(Vehicle.id == vehicle_id, Vehicle.user_id == current_user.id)
        .first()
    )
    if not vehicle:
        raise HTTPException(status_code=404, detail="Vehicle not found")

    ext = Path(file.filename).suffix.lower()
    allowed_exts = {".jpg", ".jpeg", ".png", ".webp"}
    if ext not in allowed_exts:
        raise HTTPException(status_code=400, detail="Unsupported file type")

    user_upload_dir = os.path.join("uploads", str(current_user.id), "vehicles")
    os.makedirs(user_upload_dir, exist_ok=True)
    generated_name = f"{uuid4().hex}{ext}"
    file_location = os.path.join(user_upload_dir, generated_name)

    data = await file.read()
    with open(file_location, "wb") as saved_file:
        saved_file.write(data)

    vehicle.image_path = file_location
    db.commit()
    db.refresh(vehicle)
    return vehicle


@router.put("/vehicles/{vehicle_id}", response_model=VehicleOut, summary="Update vehicle")
async def update_vehicle(
    vehicle_id: int,
    payload: VehicleUpdate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    vehicle = (
        db.query(Vehicle)
        .filter(Vehicle.id == vehicle_id, Vehicle.user_id == current_user.id)
        .first()
    )
    if not vehicle:
        raise HTTPException(status_code=404, detail="Vehicle not found")

    vehicle.type = payload.type
    vehicle.model = payload.model
    vehicle.connector_types = payload.connector_types
    db.commit()
    db.refresh(vehicle)
    return vehicle


@router.delete("/vehicles/{vehicle_id}", summary="Delete vehicle")
async def delete_vehicle(
    vehicle_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    vehicle = (
        db.query(Vehicle)
        .filter(Vehicle.id == vehicle_id, Vehicle.user_id == current_user.id)
        .first()
    )
    if not vehicle:
        raise HTTPException(status_code=404, detail="Vehicle not found")
    db.delete(vehicle)
    db.commit()
    return {"message": "Vehicle deleted"}


@router.get("/vehicles", response_model=list[VehicleOut], summary="List my vehicles")
async def list_vehicles(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    vehicles = db.query(Vehicle).filter(Vehicle.user_id == current_user.id).all()
    return vehicles


@router.get(
    "/reservations",
    response_model=ReservationHistoryOut,
    summary="Get reservation history",
)
async def get_reservations(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    now = datetime.now()
    reservations = (
        db.query(Reservation)
        .filter(Reservation.user_id == current_user.id)
        .order_by(Reservation.start_time.asc())
        .all()
    )

    upcoming = [
        _serialize_reservation_with_queue(db, reservation, now)
        for reservation in reservations
        if reservation.status not in {"completed", "cancelled"}
        and reservation.end_time >= now
    ]
    past = [
        _serialize_reservation_with_queue(db, reservation, now)
        for reservation in reservations
        if reservation.status in {"completed", "cancelled"}
        or reservation.end_time < now
    ]
    return {"upcoming": upcoming, "past": past}


@router.get(
    "/charging-history",
    response_model=list[ChargingHistoryOut],
    summary="Get charging history",
)
async def get_charging_history(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    history = (
        db.query(Reservation)
        .filter(
            Reservation.user_id == current_user.id,
            Reservation.end_time < datetime.now(),
        )
        .order_by(Reservation.end_time.desc())
        .all()
    )
    return history


@router.put(
    "/reservations/{reservation_id}",
    response_model=ReservationView,
    summary="Update reservation",
)
async def update_reservation(
    reservation_id: int,
    payload: ReservationUpdate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    reservation = (
        db.query(Reservation)
        .filter(Reservation.id == reservation_id, Reservation.user_id == current_user.id)
        .first()
    )
    if not reservation:
        raise HTTPException(status_code=404, detail="Reservation not found")
    station = _station_by_id(reservation.station_id)
    if not station:
        raise HTTPException(status_code=400, detail="Invalid station_id on reservation")
    if payload.end_time <= payload.start_time:
        raise HTTPException(status_code=400, detail="end_time must be after start_time")

    chosen_port = _validate_port_number(station, payload.port_number) or reservation.port_number or 1
    if not station_has_capacity(
        db,
        station_id=reservation.station_id,
        station_capacity=1,
        start_time=payload.start_time,
        end_time=payload.end_time,
        exclude_reservation_id=reservation_id,
        port_number=chosen_port,
    ):
        raise HTTPException(status_code=409, detail="Selected port is fully booked for that time")

    reservation.port_number = chosen_port
    reservation.start_time = payload.start_time
    reservation.end_time = payload.end_time
    reservation.status = payload.status
    reservation.slot_type = _port_type(station, chosen_port)
    db.commit()
    db.refresh(reservation)
    return _serialize_reservation_with_queue(db, reservation, datetime.now())


@router.patch(
    "/reservations/{reservation_id}/complete",
    response_model=ReservationView,
    summary="Complete charging now",
)
async def complete_reservation(
    reservation_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    reservation = (
        db.query(Reservation)
        .filter(Reservation.id == reservation_id, Reservation.user_id == current_user.id)
        .first()
    )
    if not reservation:
        raise HTTPException(status_code=404, detail="Reservation not found")
    now = datetime.now()
    reservation.end_time = now
    reservation.status = "completed"
    db.commit()
    db.refresh(reservation)

    _promote_next_queued_reservation(
        db,
        station_id=reservation.station_id,
        port_number=reservation.port_number,
        now=now,
    )

    return _serialize_reservation_with_queue(db, reservation, now)


@router.patch(
    "/reservations/{reservation_id}/start-now",
    response_model=ReservationView,
    summary="Start an upcoming booking immediately (disabled for users)",
)
async def start_reservation_now(
    reservation_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    raise HTTPException(
        status_code=403,
        detail="Only the station owner can start a reservation now.",
    )


@router.delete("/reservations/{reservation_id}", summary="Cancel reservation")
async def delete_reservation(
    reservation_id: int,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    reservation = (
        db.query(Reservation)
        .filter(Reservation.id == reservation_id, Reservation.user_id == current_user.id)
        .first()
    )
    if not reservation:
        raise HTTPException(status_code=404, detail="Reservation not found")
    now = datetime.now()
    station_id = reservation.station_id
    port_number = reservation.port_number
    was_active = reservation.start_time <= now < reservation.end_time
    db.delete(reservation)
    db.commit()

    if was_active:
        _promote_next_queued_reservation(
            db,
            station_id=station_id,
            port_number=port_number,
            now=now,
        )

    return {"message": "Reservation deleted"}


@router.patch("/preferences", response_model=UserProfileOut, summary="Update charging preferences")
async def update_preferences(
    payload: PreferenceUpdate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    user.charging_speed_preference = payload.charging_speed_preference
    user.current_type_preference = payload.current_type_preference
    user.preferred_connectors = payload.preferred_connectors
    db.commit()
    db.refresh(user)
    return user


@router.patch("/phone", response_model=UserProfileOut, summary="Update phone number")
async def update_phone(
    payload: PhoneUpdate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    user.phone = payload.phone
    db.commit()
    db.refresh(user)
    return user


@router.patch("/name", response_model=UserProfileOut, summary="Update full name")
async def update_name(
    payload: NameUpdate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    name = payload.full_name.strip()
    if not name:
        raise HTTPException(status_code=400, detail="full_name is required")
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    user.full_name = name
    db.commit()
    db.refresh(user)
    return user


@router.post("/delete-account/request-otp", summary="Request delete-account OTP")
async def request_delete_account_otp(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    otp = str(random.randint(100000, 999999))
    user.otp = otp
    user.otp_expiry = datetime.utcnow() + timedelta(minutes=10)
    db.commit()
    send_delete_account_otp(user.email, otp)
    return {"message": "OTP sent to your email"}


@router.delete("/delete-account", summary="Delete account with OTP")
async def delete_account(
    payload: DeleteAccountVerify,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if not user.otp or not user.otp_expiry:
        raise HTTPException(status_code=400, detail="No delete OTP requested")
    if datetime.utcnow() > user.otp_expiry:
        raise HTTPException(status_code=400, detail="Delete OTP expired")
    if payload.otp.strip() != user.otp:
        raise HTTPException(status_code=400, detail="Invalid OTP")

    user_id = user.id
    upload_dir = os.path.join("uploads", str(user_id))

    db.query(Review).filter(Review.user_id == user_id).delete(synchronize_session=False)
    db.query(Reservation).filter(Reservation.user_id == user_id).delete(
        synchronize_session=False
    )
    db.query(Vehicle).filter(Vehicle.user_id == user_id).delete(synchronize_session=False)
    db.delete(user)
    db.commit()

    if os.path.isdir(upload_dir):
        shutil.rmtree(upload_dir, ignore_errors=True)

    return {"message": "Account deleted"}


@router.patch("/password", summary="Change password")
async def change_password(
    payload: ChangePasswordRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    user = db.query(User).filter(User.id == current_user.id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if not verify_password(payload.old_password, user.password):
        raise HTTPException(status_code=400, detail="Incorrect old password")
    user.password = hash_password(payload.new_password)
    db.commit()
    return {"message": "Password updated"}
