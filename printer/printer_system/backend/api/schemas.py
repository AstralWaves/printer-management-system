from pydantic import BaseModel, ConfigDict, Field


class LoginRequest(BaseModel):
    username: str = Field(min_length=1, max_length=64)
    password: str = Field(min_length=1, max_length=256)


class UserCreate(BaseModel):
    username: str = Field(pattern=r"^[A-Za-z_][A-Za-z0-9_.-]{0,63}$")
    password: str = Field(min_length=12, max_length=256)
    role: str = Field(pattern=r"^(admin|staff|guest)$")
    email: str | None = Field(default=None, max_length=254)


class UserRoleUpdate(BaseModel):
    role: str = Field(pattern=r"^(admin|staff|guest|blocked)$")


class JobPriorityUpdate(BaseModel):
    priority: int = Field(ge=1, le=100)


class JobMoveRequest(BaseModel):
    printer: str = Field(pattern=r"^[A-Za-z0-9_.-]{1,64}$")


class ProcessActionRequest(BaseModel):
    action: str = Field(pattern=r"^(stop|resume|terminate)$")


class UserResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    username: str
    posix_username: str
    email: str | None
    role: str
    active: bool
    created_at: str


class ScheduleProcess(BaseModel):
    arrival_time: int = Field(ge=0, le=100000)
    burst_time: int = Field(gt=0, le=100000)
    priority: int = Field(default=50, ge=1, le=100)


class ScheduleRequest(BaseModel):
    algorithm: str = Field(pattern=r"^(fcfs|sjf|srtf|prio|rr)$")
    time_quantum: int = Field(default=2, gt=0, le=100000)
    processes: list[ScheduleProcess] = Field(min_length=1, max_length=15)


class ScheduleCompareRequest(BaseModel):
    time_quantum: int = Field(default=2, gt=0, le=100000)
    processes: list[ScheduleProcess] = Field(min_length=1, max_length=15)
