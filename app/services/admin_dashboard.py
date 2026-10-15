from __future__ import annotations

from datetime import date, datetime, timedelta

from sqlalchemy import func
from sqlalchemy.orm import Session, joinedload

from app.db.models import Reservation, Review
from app.services.station_controls import active_controls, serialize_control, station_is_paused
from app.services.station_status import build_station_snapshots


def _is_active(reservation: Reservation, now: datetime) -> bool:
    return (
        reservation.status not in {"cancelled", "completed", "queued"}
        and reservation.start_time <= now <= reservation.end_time
    )


def _is_upcoming(reservation: Reservation, now: datetime) -> bool:
    return (
        reservation.status == "upcoming"
        and reservation.start_time > now
        and reservation.end_time >= now
    )


def _is_queued(reservation: Reservation, now: datetime) -> bool:
    return reservation.status == "queued" and reservation.end_time >= now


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


def _serialize_reservation(
    reservation: Reservation,
    now: datetime | None = None,
    display_status: str | None = None,
) -> dict:
    return {
        "id": reservation.id,
        "user_id": reservation.user_id,
        "user_name": reservation.user.full_name if reservation.user else None,
        "start_time": reservation.start_time,
        "end_time": reservation.end_time,
        "status": display_status or reservation.status,
        "created_at": reservation.created_at,
        "port_number": reservation.port_number,
        "slot_type": reservation.slot_type,
        "current_percent": _reservation_percent(reservation, now)
        if now is not None
        else reservation.current_percent,
        "target_percent": reservation.target_percent,
        "requested_kwh": reservation.requested_kwh,
        "estimated_price": reservation.estimated_price,
    }


def _rounded_sum(values: list[float | None]) -> float:
    return round(sum(value or 0.0 for value in values), 2)


def _period_bounds(
    now: datetime,
    granularity: str,
    offset: int,
    anchor_date: date | None = None,
) -> tuple[datetime, datetime, str, str | None, str | None]:
    today = anchor_date or now.date()
    if granularity == "day":
        target = today - timedelta(days=offset)
        start = datetime.combine(target, datetime.min.time())
        end = start + timedelta(days=1)
        return (
            start,
            end,
            target.strftime("%b %d, %Y"),
            (target - timedelta(days=1)).strftime("%b %d, %Y"),
            (target + timedelta(days=1)).strftime("%b %d, %Y") if offset > 0 else None,
        )

    if granularity == "week":
        week_start = today - timedelta(days=today.weekday()) - timedelta(days=offset * 7)
        start = datetime.combine(week_start, datetime.min.time())
        end = start + timedelta(days=7)
        previous_label = f"{(week_start - timedelta(days=7)).strftime('%b %d')} - {(week_start - timedelta(days=1)).strftime('%b %d')}"
        next_label = (
            f"{(week_start + timedelta(days=7)).strftime('%b %d')} - {(week_start + timedelta(days=13)).strftime('%b %d')}"
            if offset > 0
            else None
        )
        return (
            start,
            end,
            f"{week_start.strftime('%b %d')} - {(week_start + timedelta(days=6)).strftime('%b %d')}",
            previous_label,
            next_label,
        )

    month_anchor = today.replace(day=1)
    year = month_anchor.year
    month = month_anchor.month - offset
    while month <= 0:
        month += 12
        year -= 1
    while month > 12:
        month -= 12
        year += 1
    start_date = date(year, month, 1)
    if month == 12:
        next_month = date(year + 1, 1, 1)
    else:
        next_month = date(year, month + 1, 1)
    start = datetime.combine(start_date, datetime.min.time())
    end = datetime.combine(next_month, datetime.min.time())

    prev_year = year if month > 1 else year - 1
    prev_month = month - 1 if month > 1 else 12
    next_year = year if month < 12 else year + 1
    next_month_num = month + 1 if month < 12 else 1
    return (
        start,
        end,
        start.strftime("%B %Y"),
        date(prev_year, prev_month, 1).strftime("%B %Y"),
        date(next_year, next_month_num, 1).strftime("%B %Y") if offset > 0 else None,
    )


def build_station_manager_analytics(
    db: Session,
    station_id: int,
    granularity: str,
    offset: int,
    anchor_date: date | None = None,
    now: datetime | None = None,
) -> dict:
    now = now or datetime.now()
    start, end, period_label, previous_label, next_label = _period_bounds(
        now,
        granularity,
        offset,
        anchor_date,
    )
    reservations = (
        db.query(Reservation)
        .options(joinedload(Reservation.user))
        .filter(
            Reservation.station_id == station_id,
            Reservation.status != "cancelled",
            Reservation.start_time >= start,
            Reservation.start_time < end,
        )
        .order_by(Reservation.start_time.asc())
        .all()
    )

    points: list[dict] = []
    if granularity == "day":
        for hour in range(24):
            bucket_start = start + timedelta(hours=hour)
            bucket_end = bucket_start + timedelta(hours=1)
            bucket = [
                item for item in reservations if bucket_start <= item.start_time < bucket_end
            ]
            points.append(
                {
                    "label": bucket_start.strftime("%H:%M"),
                    "revenue": _rounded_sum([item.estimated_price for item in bucket]),
                    "sessions": len(bucket),
                    "energy_kwh": _rounded_sum([item.requested_kwh for item in bucket]),
                }
            )
    elif granularity == "week":
        for day_offset in range(7):
            bucket_start = start + timedelta(days=day_offset)
            bucket_end = bucket_start + timedelta(days=1)
            bucket = [
                item for item in reservations if bucket_start <= item.start_time < bucket_end
            ]
            points.append(
                {
                    "label": bucket_start.strftime("%a"),
                    "revenue": _rounded_sum([item.estimated_price for item in bucket]),
                    "sessions": len(bucket),
                    "energy_kwh": _rounded_sum([item.requested_kwh for item in bucket]),
                }
            )
    else:
        total_days = (end - start).days
        for day_offset in range(total_days):
            bucket_start = start + timedelta(days=day_offset)
            bucket_end = bucket_start + timedelta(days=1)
            bucket = [
                item for item in reservations if bucket_start <= item.start_time < bucket_end
            ]
            points.append(
                {
                    "label": bucket_start.strftime("%d"),
                    "revenue": _rounded_sum([item.estimated_price for item in bucket]),
                    "sessions": len(bucket),
                    "energy_kwh": _rounded_sum([item.requested_kwh for item in bucket]),
                }
            )

    total_revenue = _rounded_sum([item.estimated_price for item in reservations])
    total_sessions = len(reservations)
    total_energy = _rounded_sum([item.requested_kwh for item in reservations])

    return {
        "granularity": granularity,
        "offset": offset,
        "period_label": period_label,
        "previous_period_label": previous_label,
        "next_period_label": next_label,
        "summary": {
            "revenue": total_revenue,
            "sessions": total_sessions,
            "energy_kwh": total_energy,
            "average_session_value": round(total_revenue / total_sessions, 2)
            if total_sessions
            else 0.0,
        },
        "points": points,
    }


def build_station_manager_history(
    db: Session,
    station_id: int,
    status: str,
    limit: int,
    offset: int,
) -> dict:
    query = (
        db.query(Reservation)
        .options(joinedload(Reservation.user))
        .filter(Reservation.station_id == station_id)
    )
    if status == "all":
        query = query.filter(Reservation.status.in_(["completed", "cancelled"]))
    else:
        query = query.filter(Reservation.status == status)

    total = query.count()
    items = (
        query.order_by(Reservation.start_time.desc(), Reservation.id.desc())
        .offset(offset)
        .limit(limit)
        .all()
    )
    return {
        "total": total,
        "limit": limit,
        "offset": offset,
        "status": status,
        "items": [_serialize_reservation(item) for item in items],
    }


def build_station_manager_bucket_history(
    db: Session,
    station_id: int,
    granularity: str,
    offset: int,
    bucket_index: int,
    anchor_date: date | None = None,
    now: datetime | None = None,
) -> dict:
    now = now or datetime.now()
    start, end, _, _, _ = _period_bounds(now, granularity, offset, anchor_date)

    if granularity == "day":
        bucket_start = start + timedelta(hours=bucket_index)
        bucket_end = bucket_start + timedelta(hours=1)
        label = bucket_start.strftime("%b %d, %Y %H:00")
    else:
        bucket_start = start + timedelta(days=bucket_index)
        bucket_end = bucket_start + timedelta(days=1)
        label = bucket_start.strftime("%b %d, %Y")

    items = (
        db.query(Reservation)
        .options(joinedload(Reservation.user))
        .filter(
            Reservation.station_id == station_id,
            Reservation.start_time >= bucket_start,
            Reservation.start_time < min(bucket_end, end),
        )
        .order_by(Reservation.start_time.desc(), Reservation.id.desc())
        .all()
    )
    return {
        "bucket_label": label,
        "total": len(items),
        "items": [_serialize_reservation(item) for item in items],
    }


def build_station_manager_dashboard(
    db: Session,
    station: dict,
    now: datetime | None = None,
) -> dict:
    now = now or datetime.now()
    station_id = station["id"]

    reservations = (
        db.query(Reservation)
        .options(joinedload(Reservation.user))
        .filter(Reservation.station_id == station_id)
        .order_by(Reservation.start_time.desc(), Reservation.id.desc())
        .all()
    )
    live_reservations = [
        reservation
        for reservation in reservations
        if reservation.end_time >= now and reservation.status != "cancelled"
    ]

    review_rows = (
        db.query(Review.rating, func.count(Review.id))
        .filter(Review.station_id == station_id)
        .group_by(Review.rating)
        .all()
    )
    review_counts = {int(rating): int(count) for rating, count in review_rows}
    review_count = sum(review_counts.values())
    review_total = sum(rating * count for rating, count in review_counts.items())
    avg_rating = round(review_total / review_count, 1) if review_count else None

    controls = active_controls(db, now)
    station_controls = [control for control in controls if control.station_id == station_id]
    station_pause = station_is_paused(station_controls, station_id)
    snapshot = build_station_snapshots(
        [station],
        live_reservations,
        now,
        horizon_minutes=180,
        review_summary={station_id: (avg_rating, review_count)},
        controls=station_controls,
    )[0]

    active_reservations = [item for item in live_reservations if _is_active(item, now)]
    upcoming_reservations = [item for item in live_reservations if _is_upcoming(item, now)]
    queued_reservations = [item for item in live_reservations if _is_queued(item, now)]

    today = now.date()
    month_start = today.replace(day=1)
    completed_or_live = [item for item in reservations if item.status != "cancelled"]
    today_sessions = [item for item in completed_or_live if item.start_time.date() == today]
    month_sessions = [
        item
        for item in completed_or_live
        if item.start_time.date() >= month_start and item.start_time.date() <= today
    ]

    revenue_last_7_days: list[dict] = []
    for offset in range(6, -1, -1):
        day = today - timedelta(days=offset)
        day_sessions = [
            item for item in completed_or_live if item.start_time.date() == day
        ]
        revenue_last_7_days.append(
            {
                "label": day.strftime("%a"),
                "revenue": _rounded_sum([item.estimated_price for item in day_sessions]),
                "sessions": len(day_sessions),
                "energy_kwh": _rounded_sum([item.requested_kwh for item in day_sessions]),
            }
        )

    status_order = ["active", "upcoming", "queued", "completed", "cancelled"]
    status_counts = {
        "active": len(active_reservations),
        "upcoming": len(upcoming_reservations),
        "queued": len(queued_reservations),
        "completed": sum(1 for item in reservations if item.status == "completed"),
        "cancelled": sum(1 for item in reservations if item.status == "cancelled"),
    }
    status_breakdown = [
        {"label": label.title(), "count": status_counts[label]} for label in status_order
    ]

    recent_reservations = [_serialize_reservation(item) for item in reservations[:12]]

    return {
        "generated_at": now,
        "station": {
            **station,
            "avg_rating": avg_rating,
            "review_count": review_count,
        },
        "metrics": {
            "active_sessions": len(active_reservations),
            "upcoming_sessions": len(upcoming_reservations),
            "queued_sessions": len(queued_reservations),
            "available_ports": snapshot["available_chargers"],
            "occupancy_percent": snapshot["occupancy_percent"],
            "projected_queue_next_hour": snapshot["projected_queue_next_hour"],
            "queue_size": snapshot["queue_size"],
            "estimated_wait_minutes": snapshot["estimated_wait_minutes"],
            "next_slot_free_in_minutes": snapshot["next_slot_free_in_minutes"],
            "minutes_until_packed": snapshot["minutes_until_packed"],
            "avg_rating": avg_rating,
            "review_count": review_count,
            "revenue_today": _rounded_sum([item.estimated_price for item in today_sessions]),
            "revenue_this_month": _rounded_sum(
                [item.estimated_price for item in month_sessions]
            ),
            "total_revenue": _rounded_sum(
                [item.estimated_price for item in completed_or_live]
            ),
            "energy_today_kwh": _rounded_sum([item.requested_kwh for item in today_sessions]),
            "total_energy_kwh": _rounded_sum(
                [item.requested_kwh for item in completed_or_live]
            ),
            "average_session_value": round(
                (
                    _rounded_sum([item.estimated_price for item in completed_or_live])
                    / len(completed_or_live)
                ),
                2,
            )
            if completed_or_live
            else 0.0,
        },
        "station_paused": station_pause is not None,
        "station_paused_until": station_pause.ends_at if station_pause else None,
        "station_pause_reason": station_pause.reason if station_pause else None,
        "active_controls": [serialize_control(control) for control in station_controls],
        "status_breakdown": status_breakdown,
        "revenue_last_7_days": revenue_last_7_days,
        "recent_reservations": recent_reservations,
        "active_reservations": [
            _serialize_reservation(item, now=now, display_status="active")
            for item in active_reservations
        ],
        "queued_reservations": [
            _serialize_reservation(item) for item in queued_reservations
        ],
        "upcoming_reservations": [
            _serialize_reservation(item) for item in upcoming_reservations
        ],
        "ports": snapshot["ports"],
    }
