import unittest
from unittest.mock import patch

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import app.db.models  # noqa: F401
from app.api.exception_handlers import install_exception_handlers
from app.api.routers.auth_routes import router as auth_router
from app.db.database import Base, get_db
from app.db.models import User
from app.core.security import hash_password


class TestAuthRegistration(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.engine = create_engine(
            "sqlite+pysqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        cls.SessionLocal = sessionmaker(bind=cls.engine, autoflush=False)
        Base.metadata.create_all(bind=cls.engine)

        app = FastAPI()
        install_exception_handlers(app)
        app.include_router(auth_router)

        def override_get_db():
            db = cls.SessionLocal()
            try:
                yield db
            finally:
                db.close()

        app.dependency_overrides[get_db] = override_get_db
        cls.client = TestClient(app)

    def setUp(self):
        db = self.SessionLocal()
        try:
            db.query(User).delete()
            db.commit()
        finally:
            db.close()

    @patch("app.api.routers.auth_routes.send_otp_email", autospec=True)
    def test_register_new_user_creates_user(self, send_otp_email_mock):
        send_otp_email_mock.return_value = None

        resp = self.client.post(
            "/auth/register",
            json={
                "full_name": "Test User",
                "email": "test@example.com",
                "phone": "1234567890",
                "password": "secret123",
            },
        )
        self.assertEqual(resp.status_code, 200, resp.text)

        db = self.SessionLocal()
        try:
            self.assertEqual(db.query(User).count(), 1)
            user = db.query(User).first()
            self.assertFalse(user.is_verified)
            self.assertIsNotNone(user.otp)
        finally:
            db.close()

    @patch("app.api.routers.auth_routes.send_otp_email", autospec=True)
    def test_register_duplicate_verified_email_returns_409(self, send_otp_email_mock):
        send_otp_email_mock.return_value = None

        db = self.SessionLocal()
        try:
            db.add(
                User(
                    full_name="Existing",
                    email="dupe@example.com",
                    phone=None,
                    password=hash_password("secret123"),
                    is_verified=True,
                )
            )
            db.commit()
        finally:
            db.close()

        resp = self.client.post(
            "/auth/register",
            json={
                "full_name": "Another",
                "email": "dupe@example.com",
                "phone": None,
                "password": "secret123",
            },
        )
        self.assertEqual(resp.status_code, 409, resp.text)
        self.assertEqual(resp.json().get("detail"), "Email already registered")

    @patch("app.api.routers.auth_routes.send_otp_email", autospec=True)
    def test_register_duplicate_unverified_email_resends_otp(self, send_otp_email_mock):
        send_otp_email_mock.return_value = None

        db = self.SessionLocal()
        try:
            user = User(
                full_name="Existing",
                email="pending@example.com",
                phone=None,
                password=hash_password("secret123"),
                is_verified=False,
                otp="111111",
            )
            db.add(user)
            db.commit()
            old_otp = user.otp
        finally:
            db.close()

        resp = self.client.post(
            "/auth/register",
            json={
                "full_name": "Existing",
                "email": "pending@example.com",
                "phone": None,
                "password": "secret123",
            },
        )
        self.assertEqual(resp.status_code, 200, resp.text)

        db = self.SessionLocal()
        try:
            self.assertEqual(db.query(User).count(), 1)
            updated = db.query(User).first()
            self.assertNotEqual(updated.otp, old_otp)
        finally:
            db.close()

    @patch("app.api.routers.auth_routes.send_otp_email", autospec=True)
    def test_register_email_send_failure_rolls_back_user_creation(self, send_otp_email_mock):
        send_otp_email_mock.side_effect = HTTPException(status_code=500, detail="OTP could not be sent")

        resp = self.client.post(
            "/auth/register",
            json={
                "full_name": "Test User",
                "email": "fail@example.com",
                "phone": None,
                "password": "secret123",
            },
        )
        self.assertEqual(resp.status_code, 500, resp.text)

        db = self.SessionLocal()
        try:
            self.assertEqual(db.query(User).count(), 0)
        finally:
            db.close()

    def test_invalid_email_returns_friendly_message(self):
        resp = self.client.post(
            "/auth/register",
            json={
                "full_name": "Test User",
                "email": "not-an-email",
                "phone": None,
                "password": "secret123",
            },
        )
        self.assertEqual(resp.status_code, 422, resp.text)
        self.assertEqual(resp.json().get("detail"), "Please enter a valid email address.")


    def test_login_with_unregistered_email_returns_not_registered(self):
        resp = self.client.post(
            "/auth/login",
            data={
                "username": "missing@gmail.com",
                "password": "secret123",
            },
        )
        self.assertEqual(resp.status_code, 404, resp.text)
        self.assertEqual(resp.json().get("detail"), "not registered")


    @patch("app.api.routers.auth_routes.send_otp_email", autospec=True)
    def test_duplicate_registration_does_not_break_following_requests(self, send_otp_email_mock):
        send_otp_email_mock.return_value = None

        first = self.client.post(
            "/auth/register",
            json={
                "full_name": "Test User",
                "email": "dupecheck@example.com",
                "phone": "1234567890",
                "password": "secret123",
            },
        )
        self.assertEqual(first.status_code, 200, first.text)

        db = self.SessionLocal()
        try:
            user = db.query(User).filter(User.email == "dupecheck@example.com").first()
            user.is_verified = True
            db.commit()
        finally:
            db.close()

        second = self.client.post(
            "/auth/register",
            json={
                "full_name": "Test User",
                "email": "dupecheck@example.com",
                "phone": "1234567890",
                "password": "secret123",
            },
        )
        self.assertEqual(second.status_code, 409, second.text)
        self.assertEqual(second.json().get("detail"), "Email already registered")

        health = self.client.get("/auth/")
        self.assertEqual(health.status_code, 200, health.text)
        self.assertEqual(health.json().get("status"), "EVSEWA Auth Running")

    def test_unregistered_login_does_not_break_following_requests(self):
        resp = self.client.post(
            "/auth/login",
            data={
                "username": "missing@gmail.com",
                "password": "secret123",
            },
        )
        self.assertEqual(resp.status_code, 404, resp.text)
        self.assertEqual(resp.json().get("detail"), "not registered")

        health = self.client.get("/auth/")
        self.assertEqual(health.status_code, 200, health.text)
        self.assertEqual(health.json().get("status"), "EVSEWA Auth Running")


if __name__ == "__main__":
    unittest.main()

