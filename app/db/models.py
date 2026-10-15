from datetime import datetime

from sqlalchemy import Boolean, Column, DateTime, Float, ForeignKey, Integer, String
from sqlalchemy.orm import relationship

from app.db.database import Base


class User(Base):
    __tablename__ = "users"

    id = Column(Integer, primary_key=True, index=True)
    full_name = Column(String, nullable=False)
    email = Column(String, unique=True, index=True, nullable=False)
    phone = Column(String, unique=True, nullable=True)
    profile_picture = Column(String, nullable=True)
    charging_speed_preference = Column(String, nullable=True)  # fast/slow
    current_type_preference = Column(String, nullable=True)  # AC/DC
    preferred_connectors = Column(String, nullable=True)  # CSV
    created_at = Column(DateTime, default=datetime.utcnow, nullable=False)
    password = Column(String, nullable=False)
    is_verified = Column(Boolean, default=False)
    otp = Column(String, nullable=True)
    otp_expiry = Column(DateTime, nullable=True)
    reset_code = Column(String, nullable=True)
    reset_expiry = Column(DateTime, nullable=True)
    vehicles = relationship("Vehicle", back_populates="user")
    reservations = relationship("Reservation", back_populates="user")


class Vehicle(Base):
    __tablename__ = "vehicles"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=False)
    type = Column(String, nullable=False)
    model = Column(String, nullable=False)
    connector_types = Column(String, nullable=True)  # CSV or JSON list
    created_at = Column(DateTime, default=datetime.utcnow)
    image_path = Column(String, nullable=True)

    user = relationship("User", back_populates="vehicles")


class Reservation(Base):
    __tablename__ = "reservations"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=False)
    station_id = Column(Integer, nullable=False)
    start_time = Column(DateTime, nullable=False)
    end_time = Column(DateTime, nullable=False)
    current_percent = Column(Integer, nullable=True)
    target_percent = Column(Integer, nullable=True)
    requested_kwh = Column(Float, nullable=True)
    estimated_price = Column(Float, nullable=True)
    port_number = Column(Integer, nullable=True)
    slot_type = Column(String, nullable=True)
    status = Column(String, default="completed")
    created_at = Column(DateTime, default=datetime.utcnow)

    user = relationship("User", back_populates="reservations")


class Review(Base):
    __tablename__ = "reviews"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id"), nullable=False)
    station_id = Column(Integer, nullable=False)
    rating = Column(Integer, nullable=False)
    comment = Column(String, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow)

    user = relationship("User")


class StationControl(Base):
    __tablename__ = "station_controls"

    id = Column(Integer, primary_key=True, index=True)
    station_id = Column(Integer, nullable=False, index=True)
    port_number = Column(Integer, nullable=True, index=True)
    starts_at = Column(DateTime, nullable=False)
    ends_at = Column(DateTime, nullable=False, index=True)
    reason = Column(String, nullable=True)
    created_at = Column(DateTime, default=datetime.utcnow, nullable=False)
