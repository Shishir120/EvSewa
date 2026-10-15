# EV Sewa

EV Sewa is an EV charging reservation platform with a FastAPI backend and a Flutter mobile app.

## Monorepo Structure

```text
.
|- app/
|  |- main.py                     # FastAPI app wiring
|  |- data/
|  |  |- stations.json           # station source dataset
|  |- api/
|  |  |- routers/                # HTTP + WebSocket routes
|  |- core/                      # config + security
|  |- db/                        # database/session/models/schemas
|  |- services/                  # domain/business services
|  |- legacy/
|     |- simulation/             # archived simulation/sandbox code (not used in core app)
|- mobile/
|  |- evsewa_app/                # Flutter app
|- evsewa.py                     # compatibility entrypoint (exports app)
|- requirements.txt
|- pyproject.toml
```

## Architecture Notes
- Active backend code is under `app/`.
- Simulation/sandbox code has been isolated under `app/legacy/simulation/` to keep production flow clean.
- Current runtime behavior is unchanged; this is a structural refactor.

## Backend Prerequisites
- Python 3.11+
- `uv` (recommended) or `pip`

## Backend Environment
Create `.env` at repository root:

```env
SECRET_KEY=your_secret_key
EMAIL_ADDRESS=your_email@gmail.com
EMAIL_PASSWORD=your_gmail_app_password
```

## Backend Run

### Option A: uv (recommended)
```powershell
cd e:\Minor-Project\evsewa_codex
uv sync
uv run uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```

### Option B: pip
```powershell
cd e:\Minor-Project\evsewa_codex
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
cd e:\Minor-Project\evsewa_codex\mobile\evsewa_app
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
cd mobile\evsewa_app
flutter pub get
flutter run --dart-define=API_BASE_URL=http://192.168.1.25:8000 --dart-define=WS_BASE_URL=ws://192.168.1.25:8000
```

Flutter builds, installs, and opens EV Sewa on the connected phone. Keep the backend terminal running while testing.

## Database Behavior
- SQLite DB file: `evsewa.db`
- Tables auto-create on startup.
- If DB is deleted, a fresh DB is generated automatically.

## Productionization Suggestions (Next Step)
- Add Alembic migrations
- Split settings by env (`dev`, `staging`, `prod`)
- Add tests for routers/services
- Add CI pipeline (`lint + typecheck + tests`)
- Add Docker + docker-compose
