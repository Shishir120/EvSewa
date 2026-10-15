import unittest
from datetime import datetime, timedelta

from app.db.models import Reservation
from app.services.station_status import build_station_snapshots


class TestStationPackedSemantics(unittest.TestCase):
    def _station(self, station_id: int) -> dict:
        return {
            "id": station_id,
            "name": f"Station {station_id}",
            "location": "Test",
            "latitude": 0.0,
            "longitude": 0.0,
        }

    def test_future_reservation_does_not_mark_station_packed(self):
        now = datetime(2026, 2, 21, 4, 0, 0)
        reservations = [
            Reservation(
                station_id=1,
                user_id=1,
                start_time=now + timedelta(hours=1),
                end_time=now + timedelta(hours=2),
                status="upcoming",
            )
        ]
        snapshot = build_station_snapshots([self._station(1)], reservations, now)[0]
        self.assertFalse(snapshot["packed"])

    def test_active_reservation_marks_station_packed(self):
        now = datetime(2026, 2, 21, 4, 0, 0)
        reservations = [
            Reservation(
                station_id=1,
                user_id=1,
                start_time=now - timedelta(minutes=10),
                end_time=now + timedelta(minutes=10),
                status="upcoming",
            )
        ]
        snapshot = build_station_snapshots([self._station(1)], reservations, now)[0]
        self.assertTrue(snapshot["packed"])


if __name__ == "__main__":
    unittest.main()

