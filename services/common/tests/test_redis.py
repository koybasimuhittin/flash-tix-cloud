"""make_redis against the compose Redis (`make up`). Skipped when it is not reachable."""

import asyncio
import os

import pytest

from flashtix_common.redis import make_redis

REDIS_URL = os.environ.get("TEST_REDIS_URL", "redis://127.0.0.1:6380/15")

pytestmark = pytest.mark.anyio


async def test_more_commands_than_connections_wait_instead_of_failing():
    redis = make_redis(REDIS_URL, max_connections=5)
    try:
        try:
            await redis.ping()
        except Exception as exc:
            pytest.skip(f"redis not reachable at {REDIS_URL}: {exc}")
        results = await asyncio.gather(*(redis.ping() for _ in range(200)))
        assert results == [True] * 200
    finally:
        await redis.aclose()
