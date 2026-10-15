from collections.abc import Generator

from sqlalchemy import create_engine, inspect, text
from sqlalchemy.orm import Session, declarative_base, sessionmaker
from sqlalchemy.pool import NullPool

from app.core.config import DATABASE_URL

if DATABASE_URL.startswith('sqlite'):
    engine = create_engine(
        DATABASE_URL,
        connect_args={"check_same_thread": False},
        poolclass=NullPool,
    )
else:
    engine = create_engine(DATABASE_URL)

SessionLocal = sessionmaker(bind=engine, autoflush=False)
Base = declarative_base()


def get_db() -> Generator[Session, None, None]:
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def ensure_schema() -> None:
    with engine.begin() as connection:
        inspector = inspect(connection)
        if "users" not in inspector.get_table_names():
            return

        columns = {col["name"] for col in inspector.get_columns("users")}
        if "created_at" not in columns:
            connection.execute(text("ALTER TABLE users ADD COLUMN created_at DATETIME"))
            connection.execute(
                text("UPDATE users SET created_at = CURRENT_TIMESTAMP WHERE created_at IS NULL")
            )
        if "profile_picture" not in columns:
            connection.execute(text("ALTER TABLE users ADD COLUMN profile_picture VARCHAR"))
        if "charging_speed_preference" not in columns:
            connection.execute(
                text("ALTER TABLE users ADD COLUMN charging_speed_preference VARCHAR")
            )
        if "current_type_preference" not in columns:
            connection.execute(text("ALTER TABLE users ADD COLUMN current_type_preference VARCHAR"))
        if "preferred_connectors" not in columns:
            connection.execute(text("ALTER TABLE users ADD COLUMN preferred_connectors VARCHAR"))
        if "reset_code" not in columns:
            connection.execute(text("ALTER TABLE users ADD COLUMN reset_code VARCHAR"))
        if "reset_expiry" not in columns:
            connection.execute(text("ALTER TABLE users ADD COLUMN reset_expiry DATETIME"))

        if "reservations" in inspector.get_table_names():
            reservation_columns = {
                col["name"] for col in inspector.get_columns("reservations")
            }
            if "target_percent" not in reservation_columns:
                connection.execute(text("ALTER TABLE reservations ADD COLUMN target_percent INTEGER"))
            if "current_percent" not in reservation_columns:
                connection.execute(text("ALTER TABLE reservations ADD COLUMN current_percent INTEGER"))
            if "requested_kwh" not in reservation_columns:
                connection.execute(text("ALTER TABLE reservations ADD COLUMN requested_kwh FLOAT"))
            if "estimated_price" not in reservation_columns:
                connection.execute(text("ALTER TABLE reservations ADD COLUMN estimated_price FLOAT"))
            if "slot_type" not in reservation_columns:
                connection.execute(text("ALTER TABLE reservations ADD COLUMN slot_type VARCHAR"))
            if "port_number" not in reservation_columns:
                connection.execute(text("ALTER TABLE reservations ADD COLUMN port_number INTEGER"))

        if "vehicles" in inspector.get_table_names():
            vehicle_columns = {
                col["name"] for col in inspector.get_columns("vehicles")
            }
            if "image_path" not in vehicle_columns:
                connection.execute(text("ALTER TABLE vehicles ADD COLUMN image_path VARCHAR"))

        if "station_controls" not in inspector.get_table_names():
            connection.execute(
                text(
                    """
                    CREATE TABLE station_controls (
                        id INTEGER PRIMARY KEY,
                        station_id INTEGER NOT NULL,
                        port_number INTEGER NULL,
                        starts_at DATETIME NOT NULL,
                        ends_at DATETIME NOT NULL,
                        reason VARCHAR NULL,
                        created_at DATETIME DEFAULT CURRENT_TIMESTAMP NOT NULL
                    )
                    """
                )
            )
            connection.execute(text("CREATE INDEX ix_station_controls_station_id ON station_controls (station_id)"))
            connection.execute(text("CREATE INDEX ix_station_controls_port_number ON station_controls (port_number)"))
            connection.execute(text("CREATE INDEX ix_station_controls_ends_at ON station_controls (ends_at)"))
