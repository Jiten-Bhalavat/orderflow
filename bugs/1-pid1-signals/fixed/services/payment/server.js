'use strict';
// Payment service: inventory.reserved -> payment.completed | payment.failed
// Also serves GET /stats (which replica am I?), /health and /metrics on :3000.
const os = require('node:os');
const http = require('node:http');
const amqp = require('amqplib');
const prom = require('prom-client');
const { api, tracer, shutdownTracing } = require('./tracing');

const AMQP_URL = process.env.AMQP_URL || 'amqp://guest:guest@rabbitmq:5672/';
const FAILURE_RATE = Number(process.env.PAYMENT_FAILURE_RATE || '0.1');
const EXCHANGE = 'orderflow';
const QUEUE = 'payment.requests';
const HOST = os.hostname();

let processed = 0;
let inFlight = 0;
prom.collectDefaultMetrics();
const paymentsTotal = new prom.Counter({
  name: 'orderflow_payments_total', help: 'Payments processed', labelNames: ['result'],
});

const log = (msg, extra = {}) =>
  console.log(JSON.stringify({ time: new Date().toISOString(), service: 'payment', host: HOST, msg, ...extra }));
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function connect() {
  for (let attempt = 1; ; attempt++) {
    try {
      return await amqp.connect(AMQP_URL);
    } catch (err) {
      log('rabbitmq not ready, retrying', { attempt, err: err.message });
      await sleep(2000);
    }
  }
}

async function handle(ch, msg) {
  let event;
  try {
    event = JSON.parse(msg.content.toString());
  } catch {
    log('dropping malformed message');
    return ch.nack(msg, false, false);
  }
  const headers = Object.fromEntries(
    Object.entries(msg.properties.headers || {}).map(([k, v]) => [k, String(v)]),
  );
  const parent = api.propagation.extract(api.ROOT_CONTEXT, headers);

  inFlight++;
  await tracer.startActiveSpan('payment.charge', { kind: api.SpanKind.CONSUMER }, parent, async (span) => {
    try {
      span.setAttribute('order.id', event.order_id);
      await sleep(150 + Math.random() * 250); // pretend to call a card processor
      const ok = Math.random() >= FAILURE_RATE;
      const key = ok ? 'payment.completed' : 'payment.failed';

      const outHeaders = {};
      api.propagation.inject(api.context.active(), outHeaders);
      ch.publish(EXCHANGE, key, Buffer.from(JSON.stringify({ ...event, processed_by: HOST })), {
        persistent: true, contentType: 'application/json', headers: outHeaders,
      });
      await ch.waitForConfirms();
      ch.ack(msg);

      processed++;
      paymentsTotal.inc({ result: ok ? 'completed' : 'failed' });
      log('payment processed', { order_id: event.order_id, result: key });
    } finally {
      span.end();
      inFlight--;
    }
  });
}

async function main() {
  const conn = await connect();
  const ch = await conn.createConfirmChannel();
  await ch.assertExchange(EXCHANGE, 'topic', { durable: true });
  await ch.assertQueue(QUEUE, { durable: true });
  await ch.bindQueue(QUEUE, EXCHANGE, 'inventory.reserved');
  await ch.prefetch(10);
  const { consumerTag } = await ch.consume(QUEUE, (msg) =>
    handle(ch, msg).catch((err) => {
      log('handler failed, requeueing', { err: err.message });
      ch.nack(msg, false, true);
    }));

  const server = http.createServer(async (req, res) => {
    if (req.url === '/health') return res.end('ok');
    if (req.url === '/stats') {
      res.setHeader('Content-Type', 'application/json');
      return res.end(JSON.stringify({ hostname: HOST, processed }));
    }
    if (req.url === '/metrics') {
      res.setHeader('Content-Type', prom.register.contentType);
      return res.end(await prom.register.metrics());
    }
    res.statusCode = 404;
    res.end();
  });
  server.listen(3000, () => log('payment service ready', { queue: QUEUE, port: 3000 }));

  // Graceful shutdown: stop taking new messages, finish the ones in flight, flush traces, exit 0.
  async function shutdown(signal) {
    log(`${signal} received, draining`, { inFlight });
    await ch.cancel(consumerTag);
    while (inFlight > 0) await sleep(50);
    server.close();
    await conn.close();
    await shutdownTracing();
    log('shutdown complete');
    process.exit(0);
  }
  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));
}

main().catch((err) => {
  log('fatal', { err: err.message });
  process.exit(1);
});
