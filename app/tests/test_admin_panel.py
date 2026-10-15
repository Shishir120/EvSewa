import unittest

from fastapi.testclient import TestClient

from app.main import app


class AdminPanelTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(app)

    def test_station_manager_login_and_dashboard(self):
        stations_resp = self.client.get("/admin/stations")
        self.assertEqual(stations_resp.status_code, 200, stations_resp.text)
        stations = stations_resp.json()
        self.assertTrue(stations)

        login_resp = self.client.post(
            "/admin/login",
            json={"station_id": stations[0]["id"], "password": "password"},
        )
        self.assertEqual(login_resp.status_code, 200, login_resp.text)
        token = login_resp.json()["access_token"]

        dashboard_resp = self.client.get(
            "/admin/dashboard",
            headers={"Authorization": f"Bearer {token}"},
        )
        self.assertEqual(dashboard_resp.status_code, 200, dashboard_resp.text)
        payload = dashboard_resp.json()
        self.assertEqual(payload["station"]["id"], stations[0]["id"])
        self.assertIn("metrics", payload)
        self.assertIn("revenue_last_7_days", payload)

    def test_station_manager_websocket_stream(self):
        login_resp = self.client.post(
            "/admin/login",
            json={"station_id": 1, "password": "password"},
        )
        token = login_resp.json()["access_token"]

        with self.client.websocket_connect(f"/admin/ws/station?token={token}") as websocket:
            payload = websocket.receive_json()

        self.assertEqual(payload["type"], "station_manager_dashboard")
        self.assertIn("payload", payload)


if __name__ == "__main__":
    unittest.main()
