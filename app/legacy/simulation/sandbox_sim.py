import random
import time
from dataclasses import dataclass, field


def _now_ts() -> float:
    return time.time()


@dataclass
class Slot:
    slot_id: str
    slot_type: str
    occupied_by: str | None = None
    until_ts: float | None = None


@dataclass
class SimStation:
    station_id: int
    name: str
    slots: list[Slot] = field(default_factory=list)


class SandboxSim:
    def __init__(self) -> None:
        self.stations: list[SimStation] = []
        self.seed = 42
        self.reset()

    def reset(self, station_count: int = 4, seed: int | None = None) -> None:
        if seed is not None:
            self.seed = seed
        rnd = random.Random(self.seed)
        self.stations = []
        slot_types = ["AC", "DC", "CCS2", "Type2"]
        for i in range(1, station_count + 1):
            n_slots = rnd.randint(2, 6)
            slots = []
            for idx in range(1, n_slots + 1):
                slots.append(
                    Slot(
                        slot_id=f"S{i}-{idx}",
                        slot_type=rnd.choice(slot_types),
                    )
                )
            self.stations.append(
                SimStation(
                    station_id=i,
                    name=f"Sim Station {i}",
                    slots=slots,
                )
            )

        # random availability at reset
        now = _now_ts()
        for station in self.stations:
            for slot in station.slots:
                if rnd.random() < 0.35:
                    minutes = rnd.randint(10, 75)
                    slot.occupied_by = f"init_user_{rnd.randint(1, 99)}"
                    slot.until_ts = now + minutes * 60

    def _cleanup(self) -> None:
        now = _now_ts()
        for station in self.stations:
            for slot in station.slots:
                if slot.until_ts is not None and slot.until_ts <= now:
                    slot.occupied_by = None
                    slot.until_ts = None

    def _find_station(self, station_id: int) -> SimStation | None:
        return next((station for station in self.stations if station.station_id == station_id), None)

    def add_user_to_station(self, station_id: int, user_name: str, minutes: int) -> dict:
        self._cleanup()
        station = self._find_station(station_id)
        if not station:
            return {"ok": False, "message": "Station not found"}
        free_slot = next((slot for slot in station.slots if slot.occupied_by is None), None)
        if not free_slot:
            return {"ok": False, "message": "No open slot in this station"}
        free_slot.occupied_by = user_name
        free_slot.until_ts = _now_ts() + max(minutes, 1) * 60
        return {"ok": True, "slot_id": free_slot.slot_id}

    def book_station(self, station_id: int, user_name: str, minutes: int) -> dict:
        return self.add_user_to_station(station_id, user_name, minutes)

    def snapshot(self) -> dict:
        self._cleanup()
        now = _now_ts()
        stations = []
        for station in self.stations:
            active = sum(1 for slot in station.slots if slot.occupied_by is not None)
            available = len(station.slots) - active
            stations.append(
                {
                    "station_id": station.station_id,
                    "name": station.name,
                    "total_slots": len(station.slots),
                    "active_slots": active,
                    "available_slots": available,
                    "packed": available == 0,
                    "slots": [
                        {
                            "slot_id": slot.slot_id,
                            "slot_type": slot.slot_type,
                            "occupied_by": slot.occupied_by,
                            "remaining_minutes": round(max((slot.until_ts or now) - now, 0) / 60, 2)
                            if slot.occupied_by
                            else 0.0,
                        }
                        for slot in station.slots
                    ],
                }
            )
        return {"timestamp": now, "stations": stations}


sandbox_sim = SandboxSim()
