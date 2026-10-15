from datetime import datetime, timedelta

from sqlalchemy.orm import Session

from app.db.models import StationControl


def active_controls(db: Session, now: datetime | None = None) -> list[StationControl]:
    now = now or datetime.now()
    return (
        db.query(StationControl)
        .filter(StationControl.starts_at <= now, StationControl.ends_at > now)
        .order_by(StationControl.port_number.asc().nullsfirst(), StationControl.ends_at.asc())
        .all()
    )


def controls_by_station(
    controls: list[StationControl],
) -> dict[int, list[StationControl]]:
    grouped: dict[int, list[StationControl]] = {}
    for control in controls:
        grouped.setdefault(control.station_id, []).append(control)
    return grouped


def interval_blocking_control(
    db: Session,
    station_id: int,
    start_time: datetime,
    end_time: datetime,
    port_number: int | None = None,
) -> StationControl | None:
    if end_time <= start_time:
        return None
    query = db.query(StationControl).filter(
        StationControl.station_id == station_id,
        StationControl.starts_at < end_time,
        StationControl.ends_at > start_time,
    )
    if port_number is None:
        query = query.filter(StationControl.port_number.is_(None))
    else:
        query = query.filter(
            (StationControl.port_number.is_(None)) | (StationControl.port_number == port_number)
        )
    return query.order_by(StationControl.ends_at.asc()).first()


def next_unblocked_start(
    db: Session,
    station_id: int,
    candidate_start: datetime,
    duration: timedelta,
    gap: timedelta,
    port_number: int | None = None,
) -> datetime:
    start = candidate_start
    while True:
        blocking = interval_blocking_control(
            db,
            station_id=station_id,
            start_time=start,
            end_time=start + duration,
            port_number=port_number,
        )
        if blocking is None:
            return start
        start = blocking.ends_at + gap


def station_is_paused(
    controls: list[StationControl],
    station_id: int,
) -> StationControl | None:
    for control in controls:
        if control.station_id == station_id and control.port_number is None:
            return control
    return None


def port_is_paused(
    controls: list[StationControl],
    station_id: int,
    port_number: int,
) -> StationControl | None:
    for control in controls:
        if control.station_id == station_id and control.port_number == port_number:
            return control
    return None


def create_pause(
    db: Session,
    station_id: int,
    duration_minutes: int,
    port_number: int | None = None,
    reason: str | None = None,
    now: datetime | None = None,
) -> StationControl:
    now = now or datetime.now()
    control = StationControl(
        station_id=station_id,
        port_number=port_number,
        starts_at=now,
        ends_at=now + timedelta(minutes=duration_minutes),
        reason=(reason or '').strip() or None,
    )
    db.add(control)
    db.commit()
    db.refresh(control)
    return control


def serialize_control(control: StationControl) -> dict:
    return {
        'id': control.id,
        'station_id': control.station_id,
        'port_number': control.port_number,
        'starts_at': control.starts_at,
        'ends_at': control.ends_at,
        'reason': control.reason,
    }
