from redis.asyncio import BlockingConnectionPool, Redis


def make_redis(url: str, max_connections: int = 100, pool_timeout_s: float = 5.0) -> Redis:
    """One client (with its own connection pool) per process; close it in the lifespan.

    The pool is a blocking one: when all `max_connections` are in use, a command waits up to
    `pool_timeout_s` for a free connection. redis-py's default pool has the same size but
    raises MaxConnectionsError at once, so a short burst of more than 100 concurrent
    commands in one process became a burst of 500s."""
    pool = BlockingConnectionPool.from_url(
        url, decode_responses=True, max_connections=max_connections, timeout=pool_timeout_s
    )
    return Redis.from_pool(pool)
