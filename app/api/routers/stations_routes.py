from datetime import datetime
from math import atan2, cos, radians, sin, sqrt

from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.orm import Session

from app.db.database import get_db
from app.db.models import Reservation, Review, User
from app.db.schemas import QueueEntryOut, ReviewCreate, ReviewOut, StationDetailOut
from app.services.auth import get_current_user
from app.services.station_status import build_station_snapshots
from app.services.station_controls import active_controls
from app.services.stations import STATIONS

router = APIRouter(tags=["stations"])


@router.get("/stations", response_model=list[StationDetailOut], summary="List stations")
def list_stations(db: Session = Depends(get_db)):
    return _with_review_summary(STATIONS, db)


def _with_review_summary(stations: list[dict], db: Session) -> list[dict]:
    if not stations:
        return []
    station_ids = [s["id"] for s in stations]
    reviews = db.query(Review).filter(Review.station_id.in_(station_ids)).all()
    summary: dict[int, tuple[float, int]] = {}
    agg: dict[int, list[int]] = {}
    for review in reviews:
        agg.setdefault(review.station_id, []).append(review.rating)
    for station_id, ratings in agg.items():
        count = len(ratings)
        avg = round(sum(ratings) / count, 1) if count else 0.0
        summary[station_id] = (avg, count)
    enriched: list[dict] = []
    for station in stations:
        avg, count = summary.get(station["id"], (None, 0))
        enriched.append(
            {
                **station,
                "avg_rating": avg,
                "review_count": count,
            }
        )
    return enriched


def _distance_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    radius_km = 6371.0
    dlat = radians(lat2 - lat1)
    dlon = radians(lon2 - lon1)
    a = (
        sin(dlat / 2) ** 2
        + cos(radians(lat1)) * cos(radians(lat2)) * sin(dlon / 2) ** 2
    )
    c = 2 * atan2(sqrt(a), sqrt(1 - a))
    return radius_km * c


def _current_packed_station_ids(db: Session) -> set[int]:
    now = datetime.now()
    reservations = (
        db.query(Reservation)
        .filter(
            Reservation.end_time >= now,
            Reservation.status.notin_(["cancelled", "completed"]),
        )
        .all()
    )
    snapshots = build_station_snapshots(STATIONS, reservations, now, controls=active_controls(db, now))
    return {snapshot["station_id"] for snapshot in snapshots if snapshot["packed"]}


def _port_label(port_number: int | None) -> str | None:
    return f"Port {port_number}" if port_number else None


@router.get(
    "/stations/nearby",
    response_model=list[StationDetailOut],
    summary="List stations near a location",
)
def list_nearby_stations(
    lat: float = Query(..., ge=-90, le=90),
    lng: float = Query(..., ge=-180, le=180),
    limit: int = Query(10, ge=1, le=50),
    db: Session = Depends(get_db),
):
    stations = []
    for station in STATIONS:
        distance = _distance_km(lat, lng, station["latitude"], station["longitude"])
        stations.append((distance, station))
    stations.sort(key=lambda item: item[0])
    return _with_review_summary([station for _, station in stations[:limit]], db)


@router.get(
    "/stations/open",
    response_model=list[StationDetailOut],
    summary="List currently open stations",
)
def list_open_stations(
    limit: int = Query(10, ge=1, le=50),
    db: Session = Depends(get_db),
):
    packed_ids = _current_packed_station_ids(db)
    open_stations = [s for s in STATIONS if s["id"] not in packed_ids]
    return _with_review_summary(open_stations[:limit], db)


@router.get(
    "/stations/{station_id}/queue",
    response_model=list[QueueEntryOut],
    summary="Get station queue",
)
def get_station_queue(
    station_id: int,
    db: Session = Depends(get_db),
):
    now = datetime.now()
    queued = (
        db.query(Reservation)
        .filter(
            Reservation.station_id == station_id,
            Reservation.status.in_(["upcoming", "queued"]),
            Reservation.end_time >= now,
        )
        .order_by(Reservation.start_time.asc(), Reservation.port_number.asc(), Reservation.id.asc())
        .all()
    )
    entries = []
    port_positions: dict[int | None, int] = {}
    for reservation in queued:
        port_number = reservation.port_number
        port_positions[port_number] = port_positions.get(port_number, 0) + 1
        percent = None
        if reservation.current_percent is not None and reservation.target_percent is not None:
            percent = reservation.current_percent
        eta_minutes = max(int((reservation.start_time - now).total_seconds() // 60), 0)
        if reservation.start_time <= now <= reservation.end_time:
            display_status = "current"
        else:
            display_status = "upcoming"
        entries.append(
            {
                "reservation_id": reservation.id,
                "start_time": reservation.start_time,
                "end_time": reservation.end_time,
                "position": port_positions[port_number],
                "port_number": port_number,
                "port_label": _port_label(port_number),
                "percent": percent,
                "status": display_status,
                "eta_minutes": eta_minutes,
                "current_percent": reservation.current_percent,
                "target_percent": reservation.target_percent,
            }
        )
    return entries


@router.get(
    "/stations/{station_id}/reviews",
    response_model=list[ReviewOut],
    summary="Get station reviews",
)
def list_reviews(
    station_id: int,
    db: Session = Depends(get_db),
):
    rows = (
        db.query(Review)
        .join(User, User.id == Review.user_id)
        .filter(Review.station_id == station_id)
        .order_by(Review.created_at.desc())
        .all()
    )
    return [
        {
            "id": review.id,
            "user_id": review.user_id,
            "user_name": review.user.full_name if review.user else None,
            "station_id": review.station_id,
            "rating": review.rating,
            "comment": review.comment,
            "created_at": review.created_at,
        }
        for review in rows
    ]


@router.post(
    "/stations/{station_id}/reviews",
    response_model=ReviewOut,
    summary="Add station review",
)
def add_review(
    station_id: int,
    payload: ReviewCreate,
    current_user=Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if not any(s["id"] == station_id for s in STATIONS):
        raise HTTPException(status_code=400, detail="Invalid station_id")
    review = Review(
        user_id=current_user.id,
        station_id=station_id,
        rating=payload.rating,
        comment=payload.comment,
    )
    db.add(review)
    db.commit()
    db.refresh(review)
    return {
        "id": review.id,
        "user_id": review.user_id,
        "user_name": current_user.full_name,
        "station_id": review.station_id,
        "rating": review.rating,
        "comment": review.comment,
        "created_at": review.created_at,
    }


@router.get("/stations/{station_id}", response_model=StationDetailOut, summary="Get station")
def get_station(station_id: int, db: Session = Depends(get_db)):
    station = next((s for s in STATIONS if s["id"] == station_id), None)
    if not station:
        raise HTTPException(status_code=404, detail="Station not found")
    return _with_review_summary([station], db)[0]


@router.get("/stations/{station_id}/snapshot", summary="Get live station snapshot")
def get_station_snapshot(station_id: int, db: Session = Depends(get_db)):
    station = next((s for s in STATIONS if s["id"] == station_id), None)
    if not station:
        raise HTTPException(status_code=404, detail="Station not found")
    now = datetime.now()
    reservations = (
        db.query(Reservation)
        .filter(
            Reservation.station_id == station_id,
            Reservation.end_time >= now,
            Reservation.status.notin_(["cancelled", "completed"]),
        )
        .all()
    )
    review_rows = db.query(Review).filter(Review.station_id == station_id).all()
    if review_rows:
        avg = round(sum(review.rating for review in review_rows) / len(review_rows), 1)
        review_summary = {station_id: (avg, len(review_rows))}
    else:
        review_summary = {}
    snapshots = build_station_snapshots(
        [station],
        reservations,
        now,
        review_summary=review_summary,
        controls=active_controls(db, now),
    )
    return snapshots[0]
