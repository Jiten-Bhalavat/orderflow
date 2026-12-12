'use strict';
const api = require('@opentelemetry/api');
const { NodeTracerProvider } = require('@opentelemetry/sdk-trace-node');
const { BatchSpanProcessor } = require('@opentelemetry/sdk-trace-base');
const { OTLPTraceExporter } = require('@opentelemetry/exporter-trace-otlp-http');
const { Resource } = require('@opentelemetry/resources');

const provider = new NodeTracerProvider({
  resource: new Resource({ 'service.name': process.env.OTEL_SERVICE_NAME || 'payment' }),
});
if (process.env.OTEL_EXPORTER_OTLP_ENDPOINT) {
  provider.addSpanProcessor(new BatchSpanProcessor(new OTLPTraceExporter()));
}
provider.register(); // also installs the W3C traceparent propagator

module.exports = {
  api,
  tracer: api.trace.getTracer('orderflow/payment'),
  shutdownTracing: () => provider.shutdown(),
};
