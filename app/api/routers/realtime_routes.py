import asyncio
from datetime import datetime

from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from jose import JWTError, jwt
from sqlalchemy import func

from app.core.config import ALGORITHM, SECRET_KEY
from app.db.database import SessionLocal
from app.db.models import Reservation, Review, User
from app.services.station_status import build_station_snapshots
from app.services.station_controls import active_controls
from app.services.stations import STATIONS

router = APIRouter()


@router.websocket("/ws/stations")
async def stations_stream(websocket: WebSocket):
    await websocket.accept()
    try:
        while True:
            now = datetime.now()
            with SessionLocal() as db:
                reservations = (
                    db.query(Reservation)
                    .filter(
                        Reservation.end_time >= now,
                        Reservation.status.notin_(["cancelled", "completed"]),
                    )
                    .all()
                )
                review_rows = (
                    db.query(
                        Review.station_id,
                        func.avg(Review.rating),
                        func.count(Review.id),
                    )
                    .group_by(Review.station_id)
                    .all()
                )
                controls = active_controls(db, now)
            review_summary = {
                station_id: (round(float(avg), 1), int(count))
                for station_id, avg, count in review_rows
            }
            snapshot = build_station_snapshots(
                STATIONS,
                reservations,
                now,
                horizon_minutes=60,
                review_summary=review_summary,
                controls=controls,
            )
            await websocket.send_json(
                {
                    "type": "station_snapshot",
                    "timestamp": now.isoformat(),
                    "stations": snapshot,
                }
            )
            await asyncio.sleep(1)
    except WebSocketDisconnect:
        return


def _reservation_percent(reservation: Reservation, now: datetime) -> int | None:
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


@router.websocket("/ws/bookings")
async def bookings_stream(websocket: WebSocket):
    token = websocket.query_params.get("token")
    if not token:
        await websocket.close(code=1008)
        return

    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        email = payload.get("sub")
        if not email:
            await websocket.close(code=1008)
            return
    except JWTError:
        await websocket.close(code=1008)
        return

    await websocket.accept()
    try:
        while True:
            now = datetime.now()
            with SessionLocal() as db:
                user = db.query(User).filter(User.email == email).first()
                reservations = []
                if user:
                    reservations = (
                        db.query(Reservation)
                        .filter(Reservation.user_id == user.id)
                        .order_by(Reservation.start_time.asc())
                        .all()
                    )
            payload = []
            for reservation in reservations:
                percent = _reservation_percent(reservation, now)
                payload.append(
                    {
                        "reservation_id": reservation.id,
                        "station_id": reservation.station_id,
                        "port_number": reservation.port_number,
                        "start_time": reservation.start_time.isoformat(),
                        "end_time": reservation.end_time.isoformat(),
                        "percent": percent,
                        "status": reservation.status,
                    }
                )
            await websocket.send_json(
                {
                    "type": "booking_progress",
                    "timestamp": now.isoformat(),
                    "bookings": payload,
                }
            )
            await asyncio.sleep(2)
    except WebSocketDisconnect:
        return
