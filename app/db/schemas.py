from datetime import datetime

from pydantic import BaseModel, EmailStr, Field, field_validator


class RegisterRequest(BaseModel):
    full_name: str
    email: EmailStr
    phone: str | None = None
    password: str

    @field_validator("full_name", mode="before")
    @classmethod
    def _strip_full_name(cls, value: object) -> object:
        if isinstance(value, str):
            return value.strip()
        return value

    @field_validator("email", mode="before")
    @classmethod
    def _normalize_email(cls, value: object) -> object:
        if isinstance(value, str):
            return value.strip().lower()
        return value

    @field_validator("phone", mode="before")
    @classmethod
    def _strip_phone(cls, value: object) -> object:
        if isinstance(value, str):
            stripped = value.strip()
            return stripped or None
        return value


class OTPVerify(BaseModel):
    email: EmailStr
    otp: str

    @field_validator("email", mode="before")
    @classmethod
    def _normalize_email(cls, value: object) -> object:
        if isinstance(value, str):
            return value.strip().lower()
        return value

    @field_validator("otp", mode="before")
    @classmethod
    def _strip_otp(cls, value: object) -> object:
        if isinstance(value, str):
            return value.strip()
        return value


class ForgotPasswordRequest(BaseModel):
    email: EmailStr

    @field_validator("email", mode="before")
    @classmethod
    def _normalize_email(cls, value: object) -> object:
        if isinstance(value, str):
            return value.strip().lower()
        return value


class ResetPasswordRequest(BaseModel):
    email: EmailStr
    code: str
    new_password: str

    @field_validator("email", mode="before")
    @classmethod
    def _normalize_email(cls, value: object) -> object:
        if isinstance(value, str):
            return value.strip().lower()
        return value

    @field_validator("code", mode="before")
    @classmethod
    def _strip_code(cls, value: object) -> object:
        if isinstance(value, str):
            return value.strip()
        return value


class Token(BaseModel):
    access_token: str
    token_type: str


class UserOut(BaseModel):
    id: int
    full_name: str
    email: EmailStr
    phone: str | None

    class Config:
        from_attributes = True


class UserProfileResponse(BaseModel):
    id: int
    full_name: str
    email: str
    phone: str | None
    created_at: datetime

    class Config:
        from_attributes = True


class VehicleOut(BaseModel):
    id: int
    type: str
    model: str
    connector_types: str | None = None
    created_at: datetime | None = None
    image_path: str | None = None

    class Config:
        from_attributes = True


class ReservationOut(BaseModel):
    station_id: int
    start_time: datetime
    end_time: datetime
    status: str

    class Config:
        from_attributes = True


class UserProfileOut(BaseModel):
    id: int
    full_name: str
    email: str
    phone: str | None
    profile_picture: str | None
    charging_speed_preference: str | None
    current_type_preference: str | None
    preferred_connectors: str | None
    created_at: datetime
    vehicles: list[VehicleOut]
    reservations: list[ReservationOut]

    class Config:
        from_attributes = True


class StationOut(BaseModel):
    id: int
    name: str
    num_chargers: int
    slot_types: list[str]
    avg_power_kw: float
    price_per_kwh: float
    location: str
    latitude: float
    longitude: float


class StationDetailOut(BaseModel):
    id: int
    name: str
    city: str
    province: str
    address: str
    telephone: str
    types: list[str]
    latitude: float
    longitude: float
    plugs: list[dict] = []
    ports: list[dict] = []
    amenities: list[str] = []
    num_chargers: int
    slot_types: list[str]
    avg_power_kw: float
    price_per_kwh: float
    location: str
    avg_rating: float | None = None
    review_count: int = 0


class ReservationCreate(BaseModel):
    station_id: int
    start_time: datetime
    end_time: datetime
    port_number: int | None = None
    status: str = "upcoming"


class VehicleCreate(BaseModel):
    type: str
    model: str
    connector_types: str | None = None


class VehicleUpdate(BaseModel):
    type: str
    model: str
    connector_types: str | None = None


class ReservationView(BaseModel):
    id: int
    station_id: int
    start_time: datetime
    end_time: datetime
    current_percent: int | None = None
    target_percent: int | None = None
    requested_kwh: float | None = None
    estimated_price: float | None = None
    slot_type: str | None = None
    port_number: int | None = None
    port_label: str | None = None
    queue_position: int | None = None
    queue_ahead: int | None = None
    status: str
    created_at: datetime | None = None

    class Config:
        from_attributes = True


class ReservationHistoryOut(BaseModel):
    upcoming: list[ReservationView]
    past: list[ReservationView]


class ReservationUpdate(BaseModel):
    start_time: datetime
    end_time: datetime
    port_number: int | None = None
    status: str = "upcoming"


class ReservationQuickCreate(BaseModel):
    station_id: int
    port_number: int | None = None
    start_time_ampm: str
    current_percent: int = Field(ge=0, le=99)
    target_percent: int = Field(ge=1, le=100)
    vehicle_id: int | None = None
    battery_capacity_kwh: float = Field(default=50.0, ge=10, le=200)


class ReservationQueueCreate(BaseModel):
    station_id: int
    port_number: int | None = None
    current_percent: int = Field(ge=0, le=99)
    target_percent: int = Field(ge=1, le=100)
    battery_capacity_kwh: float = Field(default=50.0, ge=10, le=200)


class PreferenceUpdate(BaseModel):
    charging_speed_preference: str | None = None
    current_type_preference: str | None = None
    preferred_connectors: str | None = None


class PhoneUpdate(BaseModel):
    phone: str


class NameUpdate(BaseModel):
    full_name: str


class DeleteAccountVerify(BaseModel):
    otp: str


class ChargingHistoryOut(BaseModel):
    id: int
    station_id: int
    start_time: datetime
    end_time: datetime
    requested_kwh: float | None = None
    estimated_price: float | None = None
    slot_type: str | None = None
    port_number: int | None = None

    class Config:
        from_attributes = True


class QueueEntryOut(BaseModel):
    reservation_id: int
    start_time: datetime
    end_time: datetime
    position: int
    port_number: int | None = None
    port_label: str | None = None
    percent: int | None = None
    status: str | None = None
    eta_minutes: int | None = None
    current_percent: int | None = None
    target_percent: int | None = None


class ReviewCreate(BaseModel):
    rating: int = Field(ge=1, le=5)
    comment: str | None = None


class ReviewOut(BaseModel):
    id: int
    user_id: int
    user_name: str | None = None
    station_id: int
    rating: int
    comment: str | None = None
    created_at: datetime

    class Config:
        from_attributes = True


class ChangePasswordRequest(BaseModel):
    old_password: str
    new_password: str


class StationManagerLoginRequest(BaseModel):
    station_id: int
    password: str


class StationManagerStationOption(BaseModel):
    id: int
    name: str
    city: str
    location: str
    num_chargers: int
    slot_types: list[str]


class StationManagerToken(BaseModel):
    access_token: str
    token_type: str
    station_id: int
    station_name: str


class StationManagerRevenuePoint(BaseModel):
    label: str
    revenue: float
    sessions: int
    energy_kwh: float


class StationManagerStatusPoint(BaseModel):
    label: str
    count: int


class StationManagerPortOut(BaseModel):
    port_number: int
    label: str
    plug: str
    power: str
    type: str
    available: bool
    packed: bool
    paused: bool = False
    paused_until: datetime | None = None
    pause_reason: str | None = None
    active_reservation_id: int | None = None
    active_until: datetime | None = None
    active_charge_percent: int | None = None


class StationManagerReservationOut(BaseModel):
    id: int
    user_id: int
    user_name: str | None = None
    start_time: datetime
    end_time: datetime
    status: str
    created_at: datetime | None = None
    port_number: int | None = None
    slot_type: str | None = None
    current_percent: int | None = None
    target_percent: int | None = None
    requested_kwh: float | None = None
    estimated_price: float | None = None


class StationManagerMetricsOut(BaseModel):
    active_sessions: int
    upcoming_sessions: int
    queued_sessions: int
    available_ports: int
    occupancy_percent: float
    projected_queue_next_hour: int
    queue_size: int
    minutes_until_packed: float | None = None
    estimated_wait_minutes: float
    next_slot_free_in_minutes: float
    avg_rating: float | None = None
    review_count: int
    revenue_today: float
    revenue_this_month: float
    total_revenue: float
    energy_today_kwh: float
    total_energy_kwh: float
    average_session_value: float


class StationManagerControlOut(BaseModel):
    id: int
    station_id: int
    port_number: int | None = None
    starts_at: datetime
    ends_at: datetime
    reason: str | None = None


class StationManagerDashboardOut(BaseModel):
    generated_at: datetime
    station: StationDetailOut
    metrics: StationManagerMetricsOut
    station_paused: bool = False
    station_paused_until: datetime | None = None
    station_pause_reason: str | None = None
    active_controls: list[StationManagerControlOut] = []
    status_breakdown: list[StationManagerStatusPoint]
    revenue_last_7_days: list[StationManagerRevenuePoint]
    recent_reservations: list[StationManagerReservationOut]
    active_reservations: list[StationManagerReservationOut]
    queued_reservations: list[StationManagerReservationOut]
    upcoming_reservations: list[StationManagerReservationOut]
    ports: list[StationManagerPortOut]


class StationManagerAnalyticsPoint(BaseModel):
    label: str
    revenue: float
    sessions: int
    energy_kwh: float


class StationManagerAnalyticsSummary(BaseModel):
    revenue: float
    sessions: int
    energy_kwh: float
    average_session_value: float


class StationManagerAnalyticsOut(BaseModel):
    granularity: str
    offset: int
    period_label: str
    previous_period_label: str | None = None
    next_period_label: str | None = None
    summary: StationManagerAnalyticsSummary
    points: list[StationManagerAnalyticsPoint]


class StationManagerHistoryOut(BaseModel):
    total: int
    limit: int
    offset: int
    status: str
    items: list[StationManagerReservationOut]


class StationManagerBucketHistoryOut(BaseModel):
    bucket_label: str
    total: int
    items: list[StationManagerReservationOut]


class SimulationDemandWindow(BaseModel):
    start_minute: int
    end_minute: int
    multiplier: float = 1.0
    station_id: int | None = None


class SimulationPackedWindow(BaseModel):
    station_id: int
    start_minute: int
    end_minute: int
    arrival_interval_minutes: int = 2
    charge_duration_minutes: int = 90
    arrival_burst: int = 2


class SimulationRequest(BaseModel):
    sim_time_minutes: int = 24 * 60
    arrival_rate_per_minute: float = 0.1
    seed: int = 42
    reservation_probability: float = 0.4
    demand_windows: list[SimulationDemandWindow] = Field(default_factory=list)
    packed_windows: list[SimulationPackedWindow] = Field(default_factory=list)


class SimulationStationMetrics(BaseModel):
    station_id: int
    utilization_percent: float
    avg_queue_length: float
    max_queue_length: int
    total_usage_time: float


class SimulationEventOut(BaseModel):
    name: str
    station_id: int
    is_reserved: bool
    wait_time: float
    charge_duration: float
    arrival_time: float
    start_service_time: float
    end_service_time: float
    queue_at_arrival: int


class SimulationTimelinePoint(BaseModel):
    minute: int
    total_active: int
    total_queue: int
    packed_stations: int


class SimulationResponse(BaseModel):
    total_vehicles_charged: int
    average_wait_time: float
    average_charging_time: float
    reserved_avg_wait: float
    walkin_avg_wait: float
    station_metrics: list[SimulationStationMetrics]
    sampled_events: list[SimulationEventOut]
    timeline: list[SimulationTimelinePoint]


class StationOccupancyOut(BaseModel):
    station_id: int
    name: str
    location: str
    latitude: float
    longitude: float
    num_chargers: int
    active_reservations: int
    available_chargers: int
    occupancy_percent: float
    projected_queue_next_hour: int
    packed: bool
    queue_size: int
    paused: bool = False
    paused_until: datetime | None = None
    pause_reason: str | None = None
    estimated_wait_minutes: float
    next_slot_free_in_minutes: float
    minutes_until_packed: float | None


class StationManagerPauseRequest(BaseModel):
    duration_minutes: int = Field(ge=1, le=24 * 60)
    reason: str | None = None


class StationManagerStartNowRequest(BaseModel):
    reservation_id: int
