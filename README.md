# EV Sewa

EV Sewa is an EV charging reservation platform with a FastAPI backend, an integrated Station Manager web dashboard, and a Flutter mobile app.

## Monorepo Structure

```text
.
|- app/
|  |- main.py                     # FastAPI app wiring, DB init, router & static mounts
|  |- data/
|  |  |- stations.json            # Static source dataset (68 charging stations)
|  |- api/
|  |  |- exception_handlers.py    # Friendly 422 RequestValidationError handler
|  |  |- routers/                 # HTTP + WebSocket routes (auth, stations, profile, admin, realtime)
|  |- core/                       # Environment config (.env) + Argon2/JWT security helpers
|  |- db/                         # SQLAlchemy engine/session, ORM models, Pydantic schemas
|  |- services/                   # Domain services (auth, SMTP, scheduling, capacity, snapshots)
|  |- tests/                      # Backend unittest suite
|  |- legacy/
|     |- simulation/              # Archived simulation/sandbox code (not used in core app)
|- frontend/                      # Station Manager web dashboard (served at /ui)
|- mobile/
|  |- evsewa_app/                 # Flutter app
|- evsewa.py                      # Compatibility entrypoint (exports app)
|- .env.example                   # Safe backend environment template
|- requirements.txt
|- pyproject.toml
```

## Architecture Notes
- Active backend code is under `app/`.
- Simulation/sandbox code has been isolated under `app/legacy/simulation/` to keep production flow clean.
- Current runtime behavior is unchanged; this is a structural refactor.

## System Architecture & Request Lifecycle

### Component Flow (`routers` -> `services` -> `db`)

```text
+--------------------------+       +-----------------------------------+
|   Flutter Mobile App     |       |   Station Manager Web Dashboard   |
|  (mobile/evsewa_app/)    |       |     (frontend/admin.html + .js)   |
+------------+-------------+       +-----------------+-----------------+
             |  HTTP REST + WS                       |  HTTP REST + WS
             |  (/auth, /stations, /profile,         |  (/admin/*, /admin/ws/station)
             |   /ws/stations, /ws/bookings)         |
             v                                       v
+----------------------------------------------------------------------+
|                FastAPI Application Server (app/main.py)              |
|  - app/api/routers/        (HTTP/WS handlers + request validation)   |
|  - app/api/exception_handlers.py (normalized 422 JSON responses)     |
|  - app/services/           (auth, scheduling, capacity, snapshots)   |
|  - app/core/               (dotenv config, Argon2 hashing, HS256 JWT)|
+------+------------------------+------------------------+-------------+
       | SQLAlchemy ORM         | JSON / File I/O        | SMTP TLS (587)
       v                        v                        v
+--------------+       +------------------+     +----------------------+
|  evsewa.db   |       | app/data/        |     | Gmail SMTP Server    |
|  (SQLite)    |       |   stations.json  |     | (smtp.gmail.com:587) |
|              |       | uploads/ (media) |     | OTP & Reset Emails   |
+--------------+       +------------------+     +----------------------+
```

- **HTTP Request Lifecycle:** When a mobile or web request arrives, it enters a router in `app/api/routers/`, is validated by `app/db/schemas.py` (with friendly 422 errors formatted in `app/api/exception_handlers.py`), opens a request-scoped database session from `app/db/database.py`, runs business logic in `app/services/`, and commits updates to `evsewa.db`.
- **WebSocket Lifecycle:** When a client connects to a live stream in `app/api/routers/realtime_routes.py` or `admin_routes.py`, the server opens a short-lived database session on each broadcast tick (`0.5s`–`2s`), builds the snapshot, and closes the session before sleeping so SQLite connections are never held idle.

### Startup Initialization & Station Data Loading
- **Server Startup (`app/main.py`, `app/db/database.py`):** When the application starts, it initializes `evsewa.db`, creates any missing tables or columns, ensures the `uploads/` directory exists, and mounts the Station Manager dashboard at `/ui` and uploaded media at `/uploads`.
- **Station Catalog Loading (`app/services/stations.py`):** At startup, the backend reads the 68 charging stations from `app/data/stations.json` into memory with normalized port, plug, and power details. Dynamic data—reservations, reviews, and pause overrides—is stored in `evsewa.db` and linked by `station_id`.

### Authentication, Tokens & Email Verification
- **Registration & OTP Verification (`app/api/routers/auth_routes.py`, `app/services/email_service.py`):** When a user registers, requests a password reset, or requests account deletion, the router generates a 6-digit code with an expiration window (5 minutes for signup; 10 minutes for resets/deletion) and sends it via Gmail SMTP using `EMAIL_ADDRESS` and `EMAIL_PASSWORD`. If sending the signup email fails, the pending user record is rolled back.
- **Password Hashing & JWT Issuance (`app/core/security.py`, `app/services/auth.py`):** Passwords are stored as Argon2 hashes. On login, `app/services/auth.py` checks the password and verified status, and `app/core/security.py` signs an `HS256` JWT using `SECRET_KEY` (valid for 60 minutes for drivers, or 4 hours for station managers via `app/api/routers/admin_routes.py`).

### Reservation Conflict Prevention & Queueing
- **Active Booking Guard (`app/api/routers/user_routes.py`):** Whenever a driver creates a standard, quick, or queued reservation, the endpoint first rejects the request (`409 Conflict`) if the user already has an ongoing or upcoming booking.
- **Overlap & Pause Checks (`app/services/reservation_availability.py`, `app/services/station_controls.py`):** Before confirming a slot, the capacity checker verifies that no active reservation or station/port pause window overlaps the requested time range, using peak-concurrency tracking across intervals when evaluating station-wide capacity.
- **Auto-Assignment & Queue Promotion (`app/services/scheduling.py`, `app/api/routers/user_routes.py`):** If no port is specified (or all ports are busy), the scheduler assigns the first free port or places the user in the earliest unblocked queue slot with a 30-second turnaround gap. When an active session finishes early or is cancelled, the next queued booking on that port is automatically promoted to upcoming.

## Backend Prerequisites
- Python 3.11+ (`.python-version` pins `3.11`)
- `uv` (recommended) or `pip`

## Backend Environment
Copy `.env.example` to `.env` at repository root and fill in your values:

```env
SECRET_KEY=your_secret_key
EMAIL_ADDRESS=your_email@gmail.com
EMAIL_PASSWORD=your_gmail_app_password
```

## Backend Run

### Clone the Repository
```bash
git clone https://github.com/Shishir120/EvSewa.git
cd EvSewa
```

### Option A: uv (recommended)
```powershell
uv sync
uv run uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```

### Option B: pip
```powershell
python -m venv .venv
.\.venv\Scripts\activate
pip install -r requirements.txt
uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```

### Legacy-compatible entrypoint
If you prefer older command style:
```powershell
uvicorn evsewa:app --host 0.0.0.0 --port 8000 --reload
```

## Mobile (Flutter) Run

```powershell
cd mobile/evsewa_app
flutter pub get
```

For physical Android device over USB:
```powershell
adb devices
adb reverse tcp:8000 tcp:8000
flutter run --dart-define=API_BASE_URL=http://127.0.0.1:8000 --dart-define=WS_BASE_URL=ws://127.0.0.1:8000
```

## Wireless Android Device Testing

Use these steps to run the Flutter app on a physical Android phone without a USB cable.

1. Connect the laptop and phone to the same Wi-Fi network.

2. From the repository root, start the backend and leave the terminal running:

```powershell
uv run uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```

`0.0.0.0` is only the server listen address; do not open it in a browser.

3. Find the laptop's Wi-Fi IPv4 address:

```powershell
ipconfig
```

Under `Wireless LAN adapter Wi-Fi`, copy the `IPv4 Address`, for example `192.168.1.25`. On the phone, open the following URL in a browser to confirm it can reach the backend:

```text
http://192.168.1.25:8000/docs
```

Replace `192.168.1.25` with the laptop's actual Wi-Fi IP. If this does not open, allow Python through Windows Firewall on private networks. Do not use `127.0.0.1` on the phone: it refers to the phone itself.

4. On the phone, enable Developer options (tap **Build number** seven times in **About phone**), then enable **Wireless debugging** in Developer options. Choose **Pair device with pairing code**.

5. Install Android SDK Platform-Tools if `adb` is unavailable. In Android Studio, open **SDK Manager** > **SDK Tools**, select **Android SDK Platform-Tools**, then apply the change. Pair and connect using the IP and ports shown on the phone:

```powershell
adb pair PHONE_IP:PAIRING_PORT
adb connect PHONE_IP:DEBUGGING_PORT
adb devices
```

The phone should be listed with status `device`. The pairing port and debugging port are different.

6. From the Flutter project directory, install packages and run the app. Replace the example IP with the laptop's Wi-Fi IP:

```powershell
cd mobile/evsewa_app
flutter pub get
flutter run --dart-define=API_BASE_URL=http://192.168.1.25:8000 --dart-define=WS_BASE_URL=ws://192.168.1.25:8000
```

Flutter builds, installs, and opens EV Sewa on the connected phone. Keep the backend terminal running while testing.

## HTTP REST & WebSocket API Reference

### HTTP Endpoints

#### Static Mounts (`app/main.py`)

| Method | Path | Auth Required | Description |
| :--- | :--- | :--- | :--- |
| `GET` | `/ui` | No | Serves the Station Manager web dashboard (`frontend/admin.html`). |
| `GET` | `/uploads/{file_path}` | No | Serves uploaded profile pictures and vehicle photos from `uploads/`. |

#### Auth Router (`app/api/routers/auth_routes.py`)

| Method | Path | Auth Required | Description |
| :--- | :--- | :--- | :--- |
| `GET` | `/auth/` | No | Auth service status check (`{"status": "EVSEWA Auth Running"}`). |
| `POST` | `/auth/register` | No | Registers unverified user (or resends OTP if unverified) and emails 6-digit OTP. |
| `POST` | `/auth/verify-otp` | No | Verifies 6-digit registration OTP (5-min expiry) and sets `is_verified=True`. |
| `POST` | `/auth/login` | No (OAuth2 form) | Authenticates verified user (`username`=email, `password`) and returns JWT. |
| `GET` | `/auth/me` | User Bearer JWT | Returns basic authenticated user info (`id`, `full_name`, `email`, `phone`). |
| `POST` | `/auth/forgot-password` | No | Generates 6-digit reset code (10-min expiry) and emails it to the user. |
| `POST` | `/auth/reset-password` | No | Validates reset code and updates the user's Argon2 password hash. |

#### Stations Router (`app/api/routers/stations_routes.py`)

| Method | Path | Auth Required | Description |
| :--- | :--- | :--- | :--- |
| `GET` | `/stations` | No | Lists all 68 stations enriched with `avg_rating` and `review_count`. |
| `GET` | `/stations/nearby` | No | Lists stations sorted by Haversine distance (`lat`, `lng`, `limit`). |
| `GET` | `/stations/open` | No | Lists stations not currently marked `packed` (`limit`). |
| `GET` | `/stations/{station_id}` | No | Returns station details, plugs/ports, amenities, and review summary. |
| `GET` | `/stations/{station_id}/snapshot` | No | Returns live occupancy, available chargers, queue size, and port status. |
| `GET` | `/stations/{station_id}/queue` | No | Lists active/upcoming/queued reservations per port with queue position and ETA. |
| `GET` | `/stations/{station_id}/reviews` | No | Lists station reviews ordered newest first. |
| `POST` | `/stations/{station_id}/reviews` | User Bearer JWT | Submits a `1–5` rating and optional comment for a station. |

#### User Profile, Vehicles & Reservations Router (`app/api/routers/user_routes.py`)

| Method | Path | Auth Required | Description |
| :--- | :--- | :--- | :--- |
| `GET` | `/profile/` | User Bearer JWT | Returns full user profile including preferences, vehicles, and reservations. |
| `POST` | `/profile/upload-picture` | User Bearer JWT | Uploads profile picture (`.jpg`, `.jpeg`, `.png`, `.webp`) to `uploads/{user_id}/`. |
| `DELETE` | `/profile/upload-picture` | User Bearer JWT | Clears `profile_picture` on the user record. |
| `PATCH` | `/profile/preferences` | User Bearer JWT | Updates `charging_speed_preference`, `current_type_preference`, and `preferred_connectors`. |
| `PATCH` | `/profile/phone` | User Bearer JWT | Updates user phone number. |
| `PATCH` | `/profile/name` | User Bearer JWT | Updates user `full_name`. |
| `PATCH` | `/profile/password` | User Bearer JWT | Verifies `old_password` and sets new Argon2-hashed password. |
| `POST` | `/profile/delete-account/request-otp` | User Bearer JWT | Sends 6-digit account-deletion OTP (10-min expiry) via email. |
| `DELETE` | `/profile/delete-account` | User Bearer JWT | Verifies OTP and deletes user reviews, reservations, vehicles, account, and uploads. |
| `POST` | `/profile/vehicles` | User Bearer JWT | Adds an EV (`type`, `model`, `connector_types`) to the user's profile. |
| `GET` | `/profile/vehicles` | User Bearer JWT | Lists vehicles owned by the authenticated user. |
| `PUT` | `/profile/vehicles/{vehicle_id}` | User Bearer JWT | Updates an owned vehicle. |
| `DELETE` | `/profile/vehicles/{vehicle_id}` | User Bearer JWT | Deletes an owned vehicle. |
| `POST` | `/profile/vehicles/{vehicle_id}/upload-photo` | User Bearer JWT | Uploads vehicle photo (`.jpg`, `.jpeg`, `.png`, `.webp`). |
| `POST` | `/profile/reservations` | User Bearer JWT | Creates a reservation for an explicit `start_time`–`end_time` window. |
| `POST` | `/profile/reservations/quick` | User Bearer JWT | Same-day quick booking (`start_time_ampm`, `current_percent`, `target_percent`, `battery_capacity_kwh`). |
| `POST` | `/profile/reservations/queue` | User Bearer JWT | Joins the earliest available queue slot on a station port with `status="queued"`. |
| `GET` | `/profile/reservations` | User Bearer JWT | Returns `upcoming` and `past` reservations with live `queue_position` and `queue_ahead`. |
| `GET` | `/profile/charging-history` | User Bearer JWT | Lists past reservations (`end_time < now`) ordered newest first. |
| `PUT` | `/profile/reservations/{reservation_id}` | User Bearer JWT | Updates reservation window/port after re-validating port capacity and controls. |
| `PATCH` | `/profile/reservations/{reservation_id}/complete` | User Bearer JWT | Marks reservation `completed` now and promotes the next queued booking on that port. |
| `PATCH` | `/profile/reservations/{reservation_id}/start-now` | User Bearer JWT | Always returns `403 Forbidden` (reserved for station managers via `/admin`). |
| `DELETE` | `/profile/reservations/{reservation_id}` | User Bearer JWT | Deletes reservation and promotes next queued booking if it was active. |

#### Station Manager Admin Router (`app/api/routers/admin_routes.py`)

| Method | Path | Auth Required | Description |
| :--- | :--- | :--- | :--- |
| `GET` | `/admin/stations` | No | Lists station options for the Station Manager login selector. |
| `POST` | `/admin/login` | No | Authenticates manager (`station_id`, `password`) and returns a `station_manager` JWT. |
| `GET` | `/admin/me` | Manager Bearer JWT | Returns station metadata bound to the manager token. |
| `GET` | `/admin/dashboard` | Manager Bearer JWT | Returns live KPIs, 7-day revenue, status mix, ports, controls, and active/queued/upcoming bookings. |
| `POST` | `/admin/controls/station/pause` | Manager Bearer JWT | Pauses the entire station for `duration_minutes` (`1–1440`) with optional `reason`. |
| `POST` | `/admin/controls/port/{port_number}/pause` | Manager Bearer JWT | Pauses a specific port for `duration_minutes` (`1–1440`). |
| `DELETE` | `/admin/controls/{control_id}` | Manager Bearer JWT | Removes an active station or port pause control. |
| `PATCH` | `/admin/reservations/{reservation_id}/start-now` | Manager Bearer JWT | Starts an upcoming/queued booking immediately (enforces queue `#1` and port availability). |
| `GET` | `/admin/analytics` | Manager Bearer JWT | Revenue, sessions, and kWh metrics (`granularity=day\|week\|month`, `offset`, `anchor_date`). |
| `GET` | `/admin/history` | Manager Bearer JWT | Paginated completed/cancelled reservation log (`status`, `limit`, `offset`). |
| `GET` | `/admin/history/bucket` | Manager Bearer JWT | Drill-down reservation records for a specific analytics bucket. |

### WebSocket Endpoints & Real-Time Events

| Endpoint | Auth | Cadence | Payload `type` & Broadcast Data |
| :--- | :--- | :--- | :--- |
| `WS /ws/stations` (`realtime_routes.py`) | Public (none) | Every `1s` | `station_snapshot` — Sends `timestamp` and `stations` array containing live occupancy, `available_chargers`, `packed`, `paused`, `queue_size`, `estimated_wait_minutes`, `next_slot_free_in_minutes`, per-port states, and review summaries consumed by `StationsController` in Flutter. |
| `WS /ws/bookings?token=<jwt>` (`realtime_routes.py`) | User JWT via query param (`1008` on invalid/missing token) | Every `2s` | `booking_progress` — Sends `timestamp` and `bookings` array (`reservation_id`, `station_id`, `port_number`, `start_time`, `end_time`, computed live `percent`, `status`) consumed by Flutter booking screens and `NotificationCoordinator`. |
| `WS /admin/ws/station?token=<jwt>` (`admin_routes.py`) | Station Manager JWT via query param (`1008` on invalid/missing token) | Every `0.5s` | `station_manager_dashboard` — Sends full `payload` matching `GET /admin/dashboard` to the Station Manager web UI. |

## Data Model Overview

Defined in `app/db/models.py` (SQLAlchemy ORM) with Pydantic request/response contracts in `app/db/schemas.py`:

| Table (`Model`) | Key Fields | Relationships & Notes |
| :--- | :--- | :--- |
| `users` (`User`) | `id` (PK), `full_name`, `email` (unique, indexed), `phone` (unique, nullable), `password` (Argon2 hash), `profile_picture`, `charging_speed_preference`, `current_type_preference`, `preferred_connectors`, `is_verified`, `otp`, `otp_expiry`, `reset_code`, `reset_expiry`, `created_at` | `1:N` with `Vehicle` (`vehicles`) and `Reservation` (`reservations`). |
| `vehicles` (`Vehicle`) | `id` (PK), `user_id` (FK -> `users.id`), `type`, `model`, `connector_types`, `image_path`, `created_at` | `N:1` with `User`. Stores EV specs and optional uploaded photo path. |
| `reservations` (`Reservation`) | `id` (PK), `user_id` (FK -> `users.id`), `station_id`, `port_number`, `slot_type`, `start_time`, `end_time`, `current_percent`, `target_percent`, `requested_kwh`, `estimated_price`, `status`, `created_at` | `N:1` with `User`. `station_id` maps to `1`-based station IDs in `app/data/stations.json`. |
| `reviews` (`Review`) | `id` (PK), `user_id` (FK -> `users.id`), `station_id`, `rating`, `comment`, `created_at` | `N:1` with `User`. Aggregated into station `avg_rating` and `review_count`. |
| `station_controls` (`StationControl`) | `id` (PK), `station_id` (indexed), `port_number` (indexed, nullable), `starts_at`, `ends_at` (indexed), `reason`, `created_at` | Stores temporary station-wide (`port_number = NULL`) or port-specific pause windows. |

## Database Behavior
- SQLite DB file: `evsewa.db`
- Tables auto-create on startup.
- If DB is deleted, a fresh DB is generated automatically.

## Operational Verification & Quick Runbook

### Verify Server Health (`curl`)

With the backend running on port `8000`, query the read-only auth status endpoint or fetch station `#1`:

```bash
curl -s http://127.0.0.1:8000/auth/
```

Expected JSON output (`200 OK`):

```json
{"status":"EVSEWA Auth Running"}
```

You can also verify `stations.json` loading and database connectivity with:

```bash
curl -s http://127.0.0.1:8000/stations/1
```

Expected JSON output (`200 OK`, formatted):

```json
{
  "id": 1,
  "name": "Hotel Barahi",
  "city": "Pokhara",
  "province": "3",
  "address": "Lakeside Rd 6",
  "telephone": "61460617",
  "types": ["car"],
  "latitude": 28.20833041093028,
  "longitude": 83.95804772177283,
  "plugs": [
    {"port_number": 1, "label": "Port 1", "plug": "type2", "power": "7.2Kw", "type": "AC"},
    {"port_number": 2, "label": "Port 2", "plug": "ccs2", "power": "30Kw", "type": "DC"},
    {"port_number": 3, "label": "Port 3", "plug": "gb/t", "power": "40Kw", "type": "DC"}
  ],
  "ports": [
    {"port_number": 1, "label": "Port 1", "plug": "type2", "power": "7.2Kw", "type": "AC"},
    {"port_number": 2, "label": "Port 2", "plug": "ccs2", "power": "30Kw", "type": "DC"},
    {"port_number": 3, "label": "Port 3", "plug": "gb/t", "power": "40Kw", "type": "DC"}
  ],
  "amenities": ["wifi", "parking", "food", "coffee", "accomodation", "restroom"],
  "num_chargers": 3,
  "slot_types": ["AC", "DC"],
  "avg_power_kw": 25.73,
  "price_per_kwh": 5.0,
  "location": "Pokhara, Lakeside Rd 6",
  "avg_rating": null,
  "review_count": 0
}
```

## Future Work (Next Step)
- Add Alembic migrations
- Split settings by env (`dev`, `staging`, `prod`)
- Add tests for routers/services
- Add CI pipeline (`lint + typecheck + tests`)
- Add Docker + docker-compose
