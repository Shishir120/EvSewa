from app.legacy.simulation.simulation_service import run_simulation
from app.services.stations import STATIONS


def main() -> None:
    result = run_simulation(station_defs=STATIONS)
    print("\n------------ Simulation Summary ------------")
    print(f"Total vehicles charged: {result['total_vehicles_charged']}")
    print(f"Average wait time: {result['average_wait_time']:.2f} min")
    print(f"Average charging time: {result['average_charging_time']:.2f} min")
    print(f"Reserved avg wait: {result['reserved_avg_wait']:.2f} min")
    print(f"Walk-in avg wait: {result['walkin_avg_wait']:.2f} min")
    for station in result["station_metrics"]:
        print(
            f"Station {station['station_id']}: "
            f"utilization={station['utilization_percent']:.1f}% | "
            f"avg_queue={station['avg_queue_length']:.2f} | "
            f"max_queue={station['max_queue_length']}"
        )


if __name__ == "__main__":
    main()
