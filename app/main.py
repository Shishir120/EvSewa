import os

from fastapi import FastAPI
from fastapi.staticfiles import StaticFiles

from app.api.exception_handlers import install_exception_handlers
from app.db.database import Base, engine, ensure_schema
from app.api.routers.auth_routes import router as auth_router
from app.api.routers.admin_routes import router as admin_router
from app.api.routers.realtime_routes import router as realtime_router
from app.api.routers.stations_routes import router as stations_router
from app.api.routers.user_routes import router as user_router
import app.db.models  # noqa: F401

Base.metadata.create_all(bind=engine)
ensure_schema()

app = FastAPI(title="EVSEWA Auth System")
install_exception_handlers(app)
app.include_router(auth_router)
app.include_router(admin_router)
app.include_router(user_router)
app.include_router(stations_router)
app.include_router(realtime_router)
os.makedirs("uploads", exist_ok=True)
if os.path.isdir("frontend"):
    app.mount("/ui", StaticFiles(directory="frontend", html=True), name="frontend")
app.mount("/uploads", StaticFiles(directory="uploads"), name="uploads")
