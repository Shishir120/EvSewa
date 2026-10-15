import unittest
from datetime import datetime, timedelta

from app.db.models import Reservation
from app.services.scheduling import first_available_start


class TestScheduling(unittest.TestCase):
    def test_first_available_start_fits_between_two_bookings(self):
        base = datetime(2026, 2, 21, 4, 0, 0)
        gap = timedelta(seconds=30)
        duration = timedelta(minutes=5)

        reservations = [
            Reservation(
                id=1,
                station_id=1,
                user_id=1,
                start_time=base.replace(hour=5, minute=0),
                end_time=base.replace(hour=5, minute=10),
                status="upcoming",
            ),
            Reservation(
                id=2,
                station_id=1,
                user_id=2,
                start_time=base.replace(hour=6, minute=0),
                end_time=base.replace(hour=6, minute=10),
                status="upcoming",
            ),
        ]

        candidate = base.replace(hour=5, minute=5)
        start = first_available_start(reservations, candidate, duration, gap)
        self.assertEqual(start, base.replace(hour=5, minute=10) + gap)


if __name__ == "__main__":
    unittest.main()

