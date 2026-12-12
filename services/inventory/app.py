"""Inventory service: reserves stock for new orders.

order.created  ->  inventory.reserved | inventory.rejected
"""
import os

import redis

from common import log, publish, run

r = redis.Redis.from_url(os.getenv("REDIS_URL", "redis://redis:6379/0"), decode_responses=True)

SEED_STOCK = {"KB-101": 100, "MS-202": 100, "MN-303": 5}  # monitors run out fast, on purpose

# Check-and-decrement in one atomic step inside Redis: no race between replicas.
RESERVE = r.register_script("""
local stock = tonumber(redis.call('GET', KEYS[1]) or '-1')
local want = tonumber(ARGV[1])
if stock < want then return -1 end
return redis.call('DECRBY', KEYS[1], want)
""")


def handle(event, routing_key, channel):
    order_id = event["order_id"]
    # The outbox relay is at-least-once, so the same event can arrive twice. SET NX = idempotency.
    if not r.set(f"inventory:processed:{order_id}", 1, nx=True, ex=86400):
        log.info("duplicate event for %s ignored", order_id)
        return

    left = RESERVE(keys=[f"stock:{event['sku']}"], args=[event["quantity"]])
    if left < 0:
        publish(channel, "inventory.rejected", {**event, "reason": "out of stock"})
        log.info("order %s rejected: %s out of stock", order_id, event["sku"])
    else:
        publish(channel, "inventory.reserved", {**event, "stock_left": left})
        log.info("order %s reserved, %s %s left", order_id, left, event["sku"])


if __name__ == "__main__":
    for sku, qty in SEED_STOCK.items():
        r.set(f"stock:{sku}", qty, nx=True)
    run("inventory.requests", ["order.created"], handle)
