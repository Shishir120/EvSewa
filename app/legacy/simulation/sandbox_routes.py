from fastapi import APIRouter
from pydantic import BaseModel, Field

from app.legacy.simulation.sandbox_sim import sandbox_sim

router = APIRouter(prefix="/sandbox", tags=["sandbox"])


class SandboxResetRequest(BaseModel):
    station_count: int = Field(default=4, ge=1, le=12)
    seed: int = 42


class SandboxUserRequest(BaseModel):
    station_id: int
    user_name: str
    minutes: int = Field(default=30, ge=1, le=300)


@router.get("/state")
def sandbox_state():
    return sandbox_sim.snapshot()


@router.post("/reset")
def sandbox_reset(payload: SandboxResetRequest):
    sandbox_sim.reset(station_count=payload.station_count, seed=payload.seed)
    return sandbox_sim.snapshot()


@router.post("/add-user")
def sandbox_add_user(payload: SandboxUserRequest):
    result = sandbox_sim.add_user_to_station(
        station_id=payload.station_id,
        user_name=payload.user_name,
        minutes=payload.minutes,
    )
    return {
        "result": result,
        "state": sandbox_sim.snapshot(),
    }


@router.post("/book")
def sandbox_book(payload: SandboxUserRequest):
    result = sandbox_sim.book_station(
        station_id=payload.station_id,
        user_name=payload.user_name,
        minutes=payload.minutes,
    )
    return {
        "result": result,
        "state": sandbox_sim.snapshot(),
    }
