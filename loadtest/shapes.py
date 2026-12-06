"""Load shapes. locustfile.py exposes exactly one of them, chosen by FLASHTIX_SHAPE.

All knobs come from environment variables, so `run_experiment.sh` records them in config.json.
"""

import os
import time

from locust import LoadTestShape


def _env(name: str, default: float) -> float:
    return float(os.environ.get(name, default))


class RampShape(LoadTestShape):
    """E1 capacity: +STEP users every STEP_S seconds up to MAX, then stop.
    The first bottleneck shows as the point where p95 or errors bend upwards."""

    step = int(_env("FLASHTIX_STEP", 50))
    step_s = _env("FLASHTIX_STEP_S", 60)
    max_users = int(_env("FLASHTIX_USERS", 600))

    def tick(self):
        steps = int(self.get_run_time() // self.step_s) + 1
        users = steps * self.step
        if users > self.max_users:
            return None
        return users, self.step  # spawn a whole step within ~1 s


class SteadyShape(LoadTestShape):
    """Constant load for DURATION seconds after a SPAWN_S ramp (E2, E4, E7)."""

    users = int(_env("FLASHTIX_USERS", 200))
    spawn_s = _env("FLASHTIX_SPAWN_S", 30)
    duration = _env("FLASHTIX_DURATION", 600)

    def tick(self):
        if self.get_run_time() > self.spawn_s + self.duration:
            return None
        return self.users, max(1.0, self.users / self.spawn_s)


class FlashSaleShape(LoadTestShape):
    """The sale moment (E3, E6, demo): IDLE users wait for T0, then USERS arrive within
    SPIKE_S seconds and stay for DURATION seconds. T0 is an absolute time (FLASHTIX_T0_EPOCH):
    run_experiment.sh creates the event with sales_open_at = T0, so buyers get
    403 SALES_NOT_OPEN until the very moment the spike starts."""

    idle_users = int(_env("FLASHTIX_IDLE_USERS", 20))
    t0_epoch = _env("FLASHTIX_T0_EPOCH", 0)
    users = int(_env("FLASHTIX_USERS", 1000))
    spike_s = _env("FLASHTIX_SPIKE_S", 10)
    duration = _env("FLASHTIX_DURATION", 600)

    def tick(self):
        since_t0 = time.time() - self.t0_epoch
        if since_t0 < 0:
            return self.idle_users, self.idle_users
        if since_t0 > self.duration:
            return None
        return self.users, self.users / self.spike_s


SHAPES = {"ramp": RampShape, "steady": SteadyShape, "flash": FlashSaleShape}
