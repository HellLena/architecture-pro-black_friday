from fastapi_cache import FastAPICache
from fastapi_cache.backends.redis import RedisBackend
from redis.asyncio.cluster import RedisCluster
from typing import Tuple


class ClusterRedisBackend(RedisBackend):

    def __init__(self, redis: RedisCluster):
        super().__init__(redis)

    async def get_with_ttl(self, key: str) -> Tuple[int, str | None]:
        # Заменяем pipeline() на pipeline(transaction=False)
        async with self.redis.pipeline(transaction=False) as pipe:
            return await pipe.ttl(key).get(key).execute()

    async def set(self, key: str, value: str, expire: int | None = None) -> None:
        await self.redis.set(key, value, ex=expire)

    async def clear(
            self, namespace: str | None = None, key: str | None = None
    ) -> int:
        if namespace:
            keys = [k async for k in self.redis.scan_iter(match=f"{namespace}:*")]
            if keys:
                async with self.redis.pipeline(transaction=False) as pipe:
                    for k in keys:
                        pipe.delete(k)
                    await pipe.execute()
            return len(keys)
        elif key:
            return await self.redis.delete(key)
        return 0
