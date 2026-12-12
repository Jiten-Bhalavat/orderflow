"""Notifier: writes a customer notification (a stand-in for an email) for every final order outcome.

inventory.rejected | payment.completed | payment.failed  ->  /data/outbox/<order>.<event>.json
"""
import json
import os
import pathlib

from common import log, run

OUTBOX = pathlib.Path(os.getenv("OUTBOX_DIR", "/data/outbox"))

SUBJECTS = {
    "inventory.rejected": "Sorry, that item is out of stock",
    "payment.completed": "Your order is confirmed",
    "payment.failed": "Your payment was declined",
}


def check_writable():
    """Fail fast at startup: better to crash now than on the first real order."""
    probe = OUTBOX / ".write-test"
    probe.write_text("ok")
    probe.unlink()


def handle(event, routing_key, channel):
    path = OUTBOX / f"{event['order_id']}.{routing_key}.json"
    path.write_text(json.dumps({
        "to": event["email"],
        "subject": SUBJECTS[routing_key],
        "order": event,
    }, indent=2))
    log.info("notification written: %s", path.name)


if __name__ == "__main__":
    check_writable()
    run("notifier.events", list(SUBJECTS), handle)
