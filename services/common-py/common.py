"""Shared plumbing for the Python workers: logging, tracing, and a RabbitMQ consume loop.

Shipped into each worker image through a named build context
(compose `additional_contexts` / bake `contexts`), so there's one copy of it
in the repo and no copy-paste between services.
"""
import json
import logging
import os
import pathlib
import signal
import time

import pika
from opentelemetry import propagate, trace
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.trace import SpanKind

EXCHANGE = "orderflow"
HEARTBEAT = pathlib.Path("/tmp/heartbeat")  # Docker HEALTHCHECK reads this file's age

logging.basicConfig(
    level=logging.INFO,
    format=f"%(asctime)s %(levelname)s [{os.getenv('OTEL_SERVICE_NAME', 'worker')}] %(message)s",
)
log = logging.getLogger("worker")


def _setup_tracing():
    provider = TracerProvider(resource=Resource.create())  # service.name from OTEL_SERVICE_NAME
    if os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT"):
        provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter()))
    trace.set_tracer_provider(provider)
    return trace.get_tracer(__name__)


def publish(channel, routing_key, event):
    """Publish with the current trace context injected, so the next service joins the same trace."""
    headers = {}
    propagate.inject(headers)
    channel.basic_publish(
        EXCHANGE,
        routing_key,
        json.dumps(event).encode(),
        pika.BasicProperties(content_type="application/json", delivery_mode=2, headers=headers),
    )


def run(queue, bindings, handler):
    """Consume `queue` forever. handler(event, routing_key, channel) does the work.

    Ack only after the handler succeeds: a crash means redelivery, not data loss.
    """
    tracer = _setup_tracing()
    stopping = False

    def on_sigterm(signum, frame):
        nonlocal stopping
        stopping = True
        log.info("SIGTERM received, finishing current message then exiting")

    signal.signal(signal.SIGTERM, on_sigterm)
    signal.signal(signal.SIGINT, on_sigterm)

    while not stopping:
        try:
            conn = pika.BlockingConnection(pika.URLParameters(os.environ["AMQP_URL"]))
        except pika.exceptions.AMQPConnectionError as exc:
            log.warning("RabbitMQ not reachable (%s), retrying in 2s", exc)
            time.sleep(2)
            continue

        ch = conn.channel()
        ch.exchange_declare(EXCHANGE, "topic", durable=True)
        ch.queue_declare(queue, durable=True)
        for key in bindings:
            ch.queue_bind(queue, EXCHANGE, key)
        ch.basic_qos(prefetch_count=10)
        ch.confirm_delivery()  # basic_publish now blocks until the broker confirms

        def on_message(channel, method, props, body):
            headers = {k: v.decode() if isinstance(v, bytes) else str(v) for k, v in (props.headers or {}).items()}
            ctx = propagate.extract(headers)
            with tracer.start_as_current_span(f"{queue} {method.routing_key}", context=ctx, kind=SpanKind.CONSUMER) as span:
                try:
                    event = json.loads(body)
                except ValueError:
                    log.error("dropping malformed message")
                    channel.basic_nack(method.delivery_tag, requeue=False)
                    return
                span.set_attribute("order.id", event.get("order_id", ""))
                handler(event, method.routing_key, channel)
            channel.basic_ack(method.delivery_tag)

        ch.basic_consume(queue, on_message)
        log.info("consuming from %s (bindings: %s)", queue, ", ".join(bindings))
        try:
            while not stopping:
                conn.process_data_events(time_limit=1)
                HEARTBEAT.touch()
            conn.close()
        except pika.exceptions.AMQPError as exc:
            log.warning("lost RabbitMQ connection (%s), reconnecting", exc)
            time.sleep(2)

    trace.get_tracer_provider().shutdown()  # flush spans before exit
    log.info("stopped cleanly")
