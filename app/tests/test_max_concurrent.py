import unittest
from datetime import datetime, timedelta

from app.db.models import Reservation
from app.services.reservation_availability import _max_concurrent_in_window


class TestMaxConcurrentInWindow(unittest.TestCase):
    def test_peak_counts_overlaps(self):
        base = datetime(2026, 2, 21, 4, 0, 0)
        entries = [
            Reservation(
                station_id=1,
                user_id=1,
                start_time=base,
                end_time=base + timedelta(minutes=10),
                status="upcoming",
            ),
            Reservation(
                station_id=1,
                user_id=2,
                start_time=base + timedelta(minutes=5),
                end_time=base + timedelta(minutes=15),
                status="upcoming",
            ),
            Reservation(
                station_id=1,
                user_id=3,
                start_time=base + timedelta(minutes=12),
                end_time=base + timedelta(minutes=20),
                status="upcoming",
            ),
        ]
        peak = _max_concurrent_in_window(
            entries,
            window_start=base,
            window_end=base + timedelta(minutes=30),
        )
        self.assertEqual(peak, 2)


if __name__ == "__main__":
    unittest.main()

