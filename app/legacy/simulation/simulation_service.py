import random
import statistics
from dataclasses import asdict, dataclass

import simpy


@dataclass
class VehicleEvent:
    name: str
    station_id: int
    is_reserved: bool
    wait_time: float
    charge_duration: float
    arrival_time: float
    start_service_time: float
    end_service_time: float
    queue_at_arrival: int


@dataclass
class ReservedArrival:
    station_id: int
    arrival_time: float
    charge_duration: int
    name: str


@dataclass
class DemandWindow:
    start_minute: int
    end_minute: int
    multiplier: float
    station_id: int | None = None


@dataclass
class PackedWindow:
    station_id: int
    start_minute: int
    end_minute: int
    arrival_interval_minutes: int
    charge_duration_minutes: int
    arrival_burst: int


class ChargingStation:
    def __init__(self, env: simpy.Environment, station_id: int, num_chargers: int):
        self.env = env
        self.id = station_id
        self.num_chargers = num_chargers
        self.resource = simpy.Resource(env, capacity=num_chargers)
        self.total_usage_time = 0.0
        self.queue_samples: list[int] = []
        self.max_queue_length = 0

    def record_usage(self, duration: float) -> None:
        self.total_usage_time += duration

    def sample_queue(self) -> None:
        queue_len = len(self.resource.queue)
        self.queue_samples.append(queue_len)
        if queue_len > self.max_queue_length:
            self.max_queue_length = queue_len


def monitor_station_queue(
    env: simpy.Environment,
    station: ChargingStation,
    sample_every: int = 1,
):
    while True:
        station.sample_queue()
        yield env.timeout(sample_every)


def _active_windows(now_minute: float, windows: list[DemandWindow]) -> list[DemandWindow]:
    return [w for w in windows if w.start_minute <= now_minute < w.end_minute]


def _rate_multiplier(now_minute: float, windows: list[DemandWindow]) -> float:
    active = _active_windows(now_minute, windows)
    global_windows = [w.multiplier for w in active if w.station_id is None]
    if not global_windows:
        return 1.0
    return max(global_windows)


def _station_weights(
    stations: list[ChargingStation],
    now_minute: float,
    windows: list[DemandWindow],
) -> list[float]:
    active = _active_windows(now_minute, windows)
    by_station: dict[int, float] = {}
    for window in active:
        if window.station_id is None:
            continue
        by_station[window.station_id] = max(by_station.get(window.station_id, 1.0), window.multiplier)
    return [max(by_station.get(s.id, 1.0), 0.1) for s in stations]


def vehicle_process(
    env: simpy.Environment,
    name: str,
    station: ChargingStation,
    arrival_time: float,
    charge_duration: int,
    is_reserved: bool,
    events: list[VehicleEvent],
):
    yield env.timeout(arrival_time)
    arrival = env.now
    queue_at_arrival = len(station.resource.queue)

    with station.resource.request() as req:
        yield req
        start_service = env.now
        wait_time = start_service - arrival
        yield env.timeout(charge_duration)
        end_service = env.now
        station.record_usage(charge_duration)
        events.append(
            VehicleEvent(
                name=name,
                station_id=station.id,
                is_reserved=is_reserved,
                wait_time=wait_time,
                charge_duration=charge_duration,
                arrival_time=arrival,
                start_service_time=start_service,
                end_service_time=end_service,
                queue_at_arrival=queue_at_arrival,
            )
        )


def pick_station(
    stations: list[ChargingStation],
    is_reserved: bool,
    weights: list[float] | None = None,
) -> ChargingStation:
    if is_reserved:
        return min(stations, key=lambda s: len(s.resource.queue) + s.resource.count)
    if weights:
        return random.choices(stations, weights=weights, k=1)[0]
    return random.choice(stations)


def walkin_generator(
    env: simpy.Environment,
    stations: list[ChargingStation],
    arrival_rate: float,
    reservation_probability: float,
    events: list[VehicleEvent],
    demand_windows: list[DemandWindow],
):
    vehicle_id = 1
    while True:
        mult = _rate_multiplier(env.now, demand_windows)
        effective_rate = max(arrival_rate * mult, 0.001)
        interarrival = random.expovariate(effective_rate)
        yield env.timeout(interarrival)

        weights = _station_weights(stations, env.now, demand_windows)
        is_reserved = random.random() < reservation_probability
        station = pick_station(stations, is_reserved=is_reserved, weights=weights)
        charge_duration = random.randint(30, 120)

        env.process(
            vehicle_process(
                env=env,
                name=f"WALKIN-{vehicle_id}",
                station=station,
                arrival_time=0,
                charge_duration=charge_duration,
                is_reserved=is_reserved,
                events=events,
            )
        )
        vehicle_id += 1


def packed_window_injector(
    env: simpy.Environment,
    station: ChargingStation,
    window: PackedWindow,
    events: list[VehicleEvent],
):
    if env.now < window.start_minute:
        yield env.timeout(window.start_minute - env.now)

    burst_id = 1
    while env.now < window.end_minute:
        for _ in range(max(window.arrival_burst, 1)):
            env.process(
                vehicle_process(
                    env=env,
                    name=f"PACK-{station.id}-{burst_id}",
                    station=station,
                    arrival_time=0,
                    charge_duration=window.charge_duration_minutes,
                    is_reserved=True,
                    events=events,
                )
            )
            burst_id += 1
        yield env.timeout(max(window.arrival_interval_minutes, 1))


def inject_reserved_arrivals(
    env: simpy.Environment,
    stations_by_id: dict[int, ChargingStation],
    reserved_arrivals: list[ReservedArrival],
    events: list[VehicleEvent],
):
    for reservation in reserved_arrivals:
        station = stations_by_id.get(reservation.station_id)
        if not station:
            continue
        env.process(
            vehicle_process(
                env=env,
                name=reservation.name,
                station=station,
                arrival_time=reservation.arrival_time,
                charge_duration=reservation.charge_duration,
                is_reserved=True,
                events=events,
            )
        )


def _build_timeline(
    events: list[VehicleEvent],
    stations: list[ChargingStation],
    sim_time_minutes: int,
    interval_minutes: int = 15,
) -> list[dict]:
    timeline: list[dict] = []
    for minute in range(0, sim_time_minutes + 1, interval_minutes):
        active = 0
        queued = 0
        packed_stations = 0
        for station in stations:
            station_active = sum(
                1
                for event in events
                if event.station_id == station.id
                and event.start_service_time <= minute < event.end_service_time
            )
            station_queue = sum(
                1
                for event in events
                if event.station_id == station.id
                and event.arrival_time <= minute < event.start_service_time
            )
            active += station_active
            queued += station_queue
            if station_active >= station.num_chargers:
                packed_stations += 1
        timeline.append(
            {
                "minute": minute,
                "total_active": active,
                "total_queue": queued,
                "packed_stations": packed_stations,
            }
        )
    return timeline


def run_simulation(
    station_defs: list[dict],
    sim_time_minutes: int = 24 * 60,
    arrival_rate_per_minute: float = 0.1,
    reservation_probability: float = 0.4,
    seed: int = 42,
    reserved_arrivals: list[ReservedArrival] | None = None,
    demand_windows: list[DemandWindow] | None = None,
    packed_windows: list[PackedWindow] | None = None,
) -> dict:
    random.seed(seed)
    env = simpy.Environment()
    stations = [
        ChargingStation(
            env=env,
            station_id=station["id"],
            num_chargers=station["num_chargers"],
        )
        for station in station_defs
    ]
    stations_by_id = {s.id: s for s in stations}
    events: list[VehicleEvent] = []

    for station in stations:
        env.process(monitor_station_queue(env, station, sample_every=1))

    env.process(
        walkin_generator(
            env=env,
            stations=stations,
            arrival_rate=arrival_rate_per_minute,
            reservation_probability=reservation_probability,
            events=events,
            demand_windows=demand_windows or [],
        )
    )

    inject_reserved_arrivals(
        env=env,
        stations_by_id=stations_by_id,
        reserved_arrivals=reserved_arrivals or [],
        events=events,
    )

    for window in packed_windows or []:
        station = stations_by_id.get(window.station_id)
        if not station:
            continue
        env.process(
            packed_window_injector(
                env=env,
                station=station,
                window=window,
                events=events,
            )
        )

    env.run(until=sim_time_minutes)

    wait_times = [event.wait_time for event in events]
    charging_times = [event.charge_duration for event in events]
    reserved_waits = [event.wait_time for event in events if event.is_reserved]
    walkin_waits = [event.wait_time for event in events if not event.is_reserved]

    station_metrics = []
    for station in stations:
        utilization = (station.total_usage_time / (sim_time_minutes * station.num_chargers)) * 100
        avg_queue = statistics.mean(station.queue_samples) if station.queue_samples else 0
        station_metrics.append(
            {
                "station_id": station.id,
                "utilization_percent": round(utilization, 2),
                "avg_queue_length": round(avg_queue, 2),
                "max_queue_length": station.max_queue_length,
                "total_usage_time": round(station.total_usage_time, 2),
            }
        )

    timeline = _build_timeline(events, stations, sim_time_minutes)

    return {
        "total_vehicles_charged": len(events),
        "average_wait_time": round(statistics.mean(wait_times) if wait_times else 0, 2),
        "average_charging_time": round(statistics.mean(charging_times) if charging_times else 0, 2),
        "reserved_avg_wait": round(statistics.mean(reserved_waits) if reserved_waits else 0, 2),
        "walkin_avg_wait": round(statistics.mean(walkin_waits) if walkin_waits else 0, 2),
        "station_metrics": station_metrics,
        "sampled_events": [asdict(event) for event in events[:120]],
        "timeline": timeline,
    }
