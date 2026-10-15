from __future__ import annotations

import asyncio
from datetime import date, datetime, timedelta

from fastapi import APIRouter, Depends, Header, HTTPException, Query, WebSocket, WebSocketDisconnect
from fastapi.encoders import jsonable_encoder
from jose import JWTError, jwt
from sqlalchemy.orm import Session

from app.core.config import ACCESS_TOKEN_EXPIRE_MINUTES, ALGORITHM, SECRET_KEY
from app.core.security import create_access_token
from app.db.database import SessionLocal, get_db
from app.db.models import Reservation, StationControl
from app.db.schemas import (
    StationManagerAnalyticsOut,
    StationManagerBucketHistoryOut,
    StationManagerControlOut,
    StationManagerDashboardOut,
    StationManagerHistoryOut,
    StationManagerLoginRequest,
    StationManagerPauseRequest,
    StationManagerStationOption,
    StationManagerToken,
)
from app.services.admin_dashboard import (
    build_station_manager_analytics,
    build_station_manager_bucket_history,
    build_station_manager_dashboard,
    build_station_manager_history,
)
from app.services.reservation_availability import station_has_capacity
from app.services.station_controls import active_controls, create_pause, serialize_control
from app.services.stations import STATIONS

router = APIRouter(prefix="/admin", tags=["admin"])

STATION_MANAGER_PASSWORD = "password"
QUEUE_GAP_SECONDS = 30


def _station_by_id(station_id: int) -> dict | None:
    return next((station for station in STATIONS if station["id"] == station_id), None)


def _port_type(station: dict, port_number: int | None) -> str | None:
    if port_number is None:
        slot_types = station.get("slot_types") or []
        return slot_types[0] if slot_types else None
    for port in station.get("ports") or []:
        try:
            current_port = int(port.get("port_number") or 0)
        except (TypeError, ValueError):
            continue
        if current_port == port_number:
            return port.get("type") or port.get("plug") or None
    slot_types = station.get("slot_types") or []
    return slot_types[0] if slot_types else None


def _decode_manager_token(token: str) -> dict:
    credentials_exception = HTTPException(status_code=401, detail="Invalid admin token")
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
    except JWTError as exc:
        raise credentials_exception from exc

    if payload.get("role") != "station_manager":
        raise credentials_exception
    station_id = payload.get("station_id")
    if not isinstance(station_id, int):
        raise credentials_exception
    station = _station_by_id(station_id)
    if station is None:
        raise credentials_exception
    return {"station_id": station_id, "station": station}


def _extract_bearer_token(authorization: str | None) -> str:
    if not authorization:
        raise HTTPException(status_code=401, detail="Missing authorization header")
    scheme, _, token = authorization.partition(" ")
    if scheme.lower() != "bearer" or not token:
        raise HTTPException(status_code=401, detail="Invalid authorization header")
    return token


def get_current_station_manager(authorization: str | None = Header(default=None)) -> dict:
    token = _extract_bearer_token(authorization)
    return _decode_manager_token(token)


@router.get("/stations", response_model=list[StationManagerStationOption])
def list_manager_stations():
    return [
        {
            "id": station["id"],
            "name": station["name"],
            "city": station["city"],
            "location": station["location"],
            "num_chargers": station["num_chargers"],
            "slot_types": station["slot_types"],
        }
        for station in STATIONS
    ]


@router.post("/login", response_model=StationManagerToken)
def station_manager_login(payload: StationManagerLoginRequest):
    station = _station_by_id(payload.station_id)
    if station is None:
        raise HTTPException(status_code=404, detail="Station not found")
    if payload.password != STATION_MANAGER_PASSWORD:
        raise HTTPException(status_code=401, detail="Invalid password")

    token = create_access_token(
        {
            "sub": f"station-manager:{station['id']}",
            "station_id": station["id"],
            "role": "station_manager",
        },
        expires=timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES * 4),
    )
    return {
        "access_token": token,
        "token_type": "bearer",
        "station_id": station["id"],
        "station_name": station["name"],
    }


@router.get("/me")
def station_manager_me(manager=Depends(get_current_station_manager)):
    station = manager["station"]
    return {
        "station_id": station["id"],
        "station_name": station["name"],
        "city": station["city"],
        "location": station["location"],
    }


@router.get("/dashboard", response_model=StationManagerDashboardOut)
def station_manager_dashboard(
    manager=Depends(get_current_station_manager),
    db: Session = Depends(get_db),
):
    return build_station_manager_dashboard(db, manager["station"], now=datetime.now())


@router.post("/controls/station/pause", response_model=StationManagerControlOut)
def pause_station(
    payload: StationManagerPauseRequest,
    manager=Depends(get_current_station_manager),
    db: Session = Depends(get_db),
):
    control = create_pause(
        db,
        station_id=manager["station_id"],
        duration_minutes=payload.duration_minutes,
        port_number=None,
        reason=payload.reason,
        now=datetime.now(),
    )
    return serialize_control(control)


@router.post("/controls/port/{port_number}/pause", response_model=StationManagerControlOut)
def pause_port(
    port_number: int,
    payload: StationManagerPauseRequest,
    manager=Depends(get_current_station_manager),
    db: Session = Depends(get_db),
):
    station = manager["station"]
    valid_ports = {int(port.get("port_number") or idx + 1) for idx, port in enumerate(station.get("ports") or [])}
    if valid_ports and port_number not in valid_ports:
        raise HTTPException(status_code=404, detail="Port not found")
    control = create_pause(
        db,
        station_id=manager["station_id"],
        duration_minutes=payload.duration_minutes,
        port_number=port_number,
        reason=payload.reason,
        now=datetime.now(),
    )
    return serialize_control(control)


@router.delete("/controls/{control_id}")
def clear_control(
    control_id: int,
    manager=Depends(get_current_station_manager),
    db: Session = Depends(get_db),
):
    control = (
        db.query(StationControl)
        .filter(StationControl.id == control_id, StationControl.station_id == manager["station_id"])
        .first()
    )
    if not control:
        raise HTTPException(status_code=404, detail="Control not found")
    db.delete(control)
    db.commit()
    return {"message": "Control removed"}


@router.patch("/reservations/{reservation_id}/start-now")
def station_manager_start_now(
    reservation_id: int,
    manager=Depends(get_current_station_manager),
    db: Session = Depends(get_db),
):
    reservation = (
        db.query(Reservation)
        .filter(Reservation.id == reservation_id, Reservation.station_id == manager["station_id"])
        .first()
    )
    if not reservation:
        raise HTTPException(status_code=404, detail="Reservation not found")
    if reservation.status in {"cancelled", "completed"}:
        raise HTTPException(status_code=400, detail="Reservation is already closed")

    now = datetime.now()
    if reservation.end_time <= now:
        raise HTTPException(status_code=400, detail="Reservation already ended")
    if reservation.start_time <= now:
        return build_station_manager_dashboard(db, manager["station"], now=now)

    port_number = reservation.port_number or 1
    if reservation.status == "queued":
        queued = (
            db.query(Reservation)
            .filter(
                Reservation.station_id == reservation.station_id,
                Reservation.port_number == port_number,
                Reservation.status == "queued",
                Reservation.end_time >= now,
            )
            .order_by(Reservation.start_time.asc(), Reservation.id.asc())
            .all()
        )
        if queued and queued[0].id != reservation.id:
            raise HTTPException(status_code=409, detail="Only queue position #1 can start now.")

    delta = max((reservation.target_percent or 0) - (reservation.current_percent or 0), 1)
    duration_seconds = (delta * 5) + 120
    new_start = now
    new_end = now + timedelta(seconds=duration_seconds)

    if not station_has_capacity(
        db,
        station_id=reservation.station_id,
        station_capacity=1,
        start_time=new_start,
        end_time=new_end,
        exclude_reservation_id=reservation.id,
        port_number=port_number,
    ):
        raise HTTPException(status_code=409, detail="Cannot start now. Selected port is unavailable.")

    reservation.port_number = port_number
    reservation.start_time = new_start
    reservation.end_time = new_end
    reservation.status = "active"
    reservation.slot_type = _port_type(manager["station"], port_number) or reservation.slot_type
    db.commit()
    db.refresh(reservation)
    return {
        "message": "Reservation started",
        "reservation_id": reservation.id,
        "start_time": reservation.start_time,
        "end_time": reservation.end_time,
        "status": reservation.status,
    }


@router.get("/analytics", response_model=StationManagerAnalyticsOut)
def station_manager_analytics(
    granularity: str = Query("week", pattern="^(day|week|month)$"),
    offset: int = Query(0, ge=0, le=24),
    anchor_date: date | None = Query(default=None),
    manager=Depends(get_current_station_manager),
    db: Session = Depends(get_db),
):
    return build_station_manager_analytics(
        db,
        manager["station_id"],
        granularity,
        offset,
        anchor_date,
        now=datetime.now(),
    )


@router.get("/history", response_model=StationManagerHistoryOut)
def station_manager_history(
    status: str = Query("all", pattern="^(all|completed|cancelled)$"),
    limit: int = Query(5, ge=1, le=100),
    offset: int = Query(0, ge=0),
    manager=Depends(get_current_station_manager),
    db: Session = Depends(get_db),
):
    return build_station_manager_history(
        db,
        manager["station_id"],
        status,
        limit,
        offset,
    )


@router.get("/history/bucket", response_model=StationManagerBucketHistoryOut)
def station_manager_bucket_history(
    granularity: str = Query("week", pattern="^(day|week|month)$"),
    offset: int = Query(0, ge=0, le=24),
    bucket_index: int = Query(..., ge=0, le=31),
    anchor_date: date | None = Query(default=None),
    manager=Depends(get_current_station_manager),
    db: Session = Depends(get_db),
):
    return build_station_manager_bucket_history(
        db,
        manager["station_id"],
        granularity,
        offset,
        bucket_index,
        anchor_date=anchor_date,
        now=datetime.now(),
    )


@router.websocket("/ws/station")
async def station_manager_stream(websocket: WebSocket):
    token = websocket.query_params.get("token")
    if not token:
        await websocket.close(code=1008)
        return

    try:
        manager = _decode_manager_token(token)
    except HTTPException:
        await websocket.close(code=1008)
        return

    await websocket.accept()
    try:
        while True:
            with SessionLocal() as db:
                payload = build_station_manager_dashboard(
                    db,
                    manager["station"],
                    now=datetime.now(),
                )
            await websocket.send_json(
                {
                    "type": "station_manager_dashboard",
                    "payload": jsonable_encoder(payload),
                }
            )
            await asyncio.sleep(0.5)
    except WebSocketDisconnect:
        return
