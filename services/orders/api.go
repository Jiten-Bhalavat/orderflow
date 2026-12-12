package main

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promauto"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	amqp "github.com/rabbitmq/amqp091-go"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/propagation"
	"go.opentelemetry.io/otel/trace"
)

var (
	ordersCreated = promauto.NewCounter(prometheus.CounterOpts{
		Name: "orderflow_orders_created_total", Help: "Orders accepted by the API.",
	})
	httpDuration = promauto.NewHistogramVec(prometheus.HistogramOpts{
		Name: "orderflow_http_request_duration_seconds", Help: "HTTP request latency.",
		Buckets: prometheus.DefBuckets,
	}, []string{"method", "code"})
)

type order struct {
	ID        string    `json:"id"`
	SKU       string    `json:"sku"`
	Quantity  int       `json:"quantity"`
	Email     string    `json:"email"`
	Status    string    `json:"status"`
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
}

const orderCols = `id::text, sku, quantity, email, status, created_at, updated_at`

func runAPI(ctx context.Context) error {
	shutdownTracing, err := setupTracing(ctx)
	if err != nil {
		return err
	}
	defer shutdownTracing(context.Background())

	db, err := connectDB(ctx)
	if err != nil {
		return err
	}
	defer db.Close()

	go consumeStatusEvents(ctx, db)

	hostname, _ := os.Hostname()
	var draining atomic.Bool
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		if draining.Load() {
			http.Error(w, "draining", http.StatusServiceUnavailable)
			return
		}
		if err := db.Ping(r.Context()); err != nil {
			http.Error(w, "db unavailable", http.StatusServiceUnavailable)
			return
		}
		w.Write([]byte("ok"))
	})
	mux.HandleFunc("GET /api/orders/version", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"version": version, "hostname": hostname})
	})
	mux.HandleFunc("POST /api/orders", createOrder(db))
	mux.HandleFunc("GET /api/orders", listOrders(db))
	mux.Handle("GET /metrics", promhttp.Handler())

	srv := &http.Server{
		Addr:              ":" + env("PORT", "8080"),
		Handler:           withMetrics(mux),
		ReadHeaderTimeout: 5 * time.Second,
	}
	errCh := make(chan error, 1)
	go func() {
		slog.Info("api listening", "addr", srv.Addr, "version", version, "hostname", hostname)
		errCh <- srv.ListenAndServe()
	}()

	select {
	case err := <-errCh:
		return err
	case <-ctx.Done():
	}
	// Graceful shutdown in two phases:
	//  1. Fail /healthz but keep serving, so Traefik's health check takes us out of rotation
	//     before we stop accepting connections (otherwise requests race against the exit).
	//  2. Stop accepting, finish in-flight requests, exit 0.
	delay, _ := time.ParseDuration(env("DRAIN_DELAY", "3s"))
	slog.Info("SIGTERM received: failing health checks so the load balancer stops sending traffic", "delay", delay.String())
	draining.Store(true)
	time.Sleep(delay)
	slog.Info("draining in-flight requests")
	drainCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(drainCtx); err != nil {
		return err
	}
	slog.Info("shutdown complete")
	return nil
}

func createOrder(db *pgxpool.Pool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		ctx := otel.GetTextMapPropagator().Extract(r.Context(), propagation.HeaderCarrier(r.Header))
		ctx, span := tracer.Start(ctx, "POST /api/orders", trace.WithSpanKind(trace.SpanKindServer))
		defer span.End()

		var in struct {
			SKU      string `json:"sku"`
			Quantity int    `json:"quantity"`
			Email    string `json:"email"`
		}
		err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<16)).Decode(&in)
		if err != nil || in.SKU == "" || in.Quantity < 1 || !strings.Contains(in.Email, "@") {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "expected {sku, quantity >= 1, email}"})
			return
		}

		// Transactional outbox: the order row and its event commit atomically.
		// No "saved to DB but message lost" (or the reverse) if a container dies mid-request.
		tx, err := db.Begin(ctx)
		if err != nil {
			serverError(w, span, err)
			return
		}
		defer tx.Rollback(context.Background())

		var o order
		err = tx.QueryRow(ctx,
			`INSERT INTO orders (sku, quantity, email) VALUES ($1, $2, $3) RETURNING `+orderCols,
			in.SKU, in.Quantity, in.Email,
		).Scan(&o.ID, &o.SKU, &o.Quantity, &o.Email, &o.Status, &o.CreatedAt, &o.UpdatedAt)
		if err != nil {
			serverError(w, span, err)
			return
		}
		payload, _ := json.Marshal(map[string]any{
			"order_id": o.ID, "sku": o.SKU, "quantity": o.Quantity, "email": o.Email,
		})
		_, err = tx.Exec(ctx,
			`INSERT INTO outbox (aggregate_id, event_type, payload, traceparent) VALUES ($1, 'order.created', $2, $3)`,
			o.ID, string(payload), traceparentOf(ctx))
		if err != nil {
			serverError(w, span, err)
			return
		}
		if err := tx.Commit(ctx); err != nil {
			serverError(w, span, err)
			return
		}
		span.SetAttributes(attribute.String("order.id", o.ID))
		ordersCreated.Inc()
		writeJSON(w, http.StatusCreated, o)
	}
}

func listOrders(db *pgxpool.Pool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		rows, err := db.Query(r.Context(), `SELECT `+orderCols+` FROM orders ORDER BY created_at DESC LIMIT 25`)
		if err != nil {
			serverError(w, nil, err)
			return
		}
		defer rows.Close()
		out := []order{}
		for rows.Next() {
			var o order
			if err := rows.Scan(&o.ID, &o.SKU, &o.Quantity, &o.Email, &o.Status, &o.CreatedAt, &o.UpdatedAt); err != nil {
				serverError(w, nil, err)
				return
			}
			out = append(out, o)
		}
		writeJSON(w, http.StatusOK, out)
	}
}

// ---------- status updates coming back from the pipeline ----------

var statusFor = map[string]string{
	"inventory.reserved": "RESERVED",
	"inventory.rejected": "REJECTED",
	"payment.completed":  "CONFIRMED",
	"payment.failed":     "PAYMENT_FAILED",
}

func consumeStatusEvents(ctx context.Context, db *pgxpool.Pool) {
	for ctx.Err() == nil {
		if err := consumeStatusOnce(ctx, db); err != nil && ctx.Err() == nil {
			slog.Warn("status consumer disconnected, retrying in 3s", "err", err)
			select {
			case <-ctx.Done():
			case <-time.After(3 * time.Second):
			}
		}
	}
}

func consumeStatusOnce(ctx context.Context, db *pgxpool.Pool) error {
	conn, ch, err := dialAMQP()
	if err != nil {
		return err
	}
	defer conn.Close()

	q, err := ch.QueueDeclare("orders.status", true, false, false, false, nil)
	if err != nil {
		return err
	}
	for key := range statusFor {
		if err := ch.QueueBind(q.Name, key, exchange, false, nil); err != nil {
			return err
		}
	}
	if err := ch.Qos(10, 0, false); err != nil {
		return err
	}
	msgs, err := ch.Consume(q.Name, "", false, false, false, false, nil)
	if err != nil {
		return err
	}
	for {
		select {
		case <-ctx.Done():
			return nil
		case d, ok := <-msgs:
			if !ok {
				return errors.New("amqp channel closed")
			}
			applyStatus(db, d)
		}
	}
}

func applyStatus(db *pgxpool.Pool, d amqp.Delivery) {
	ctx := otel.GetTextMapPropagator().Extract(context.Background(), amqpCarrier(d.Headers))
	ctx, span := tracer.Start(ctx, "orders.update_status "+d.RoutingKey, trace.WithSpanKind(trace.SpanKindConsumer))
	defer span.End()

	var ev struct {
		OrderID string `json:"order_id"`
	}
	if err := json.Unmarshal(d.Body, &ev); err != nil || ev.OrderID == "" {
		d.Nack(false, false) // poison message: don't requeue forever
		return
	}
	// Terminal states never go backwards, so out-of-order delivery is harmless.
	_, err := db.Exec(ctx,
		`UPDATE orders SET status = $2, updated_at = now()
		 WHERE id = $1 AND status NOT IN ('CONFIRMED', 'PAYMENT_FAILED', 'REJECTED')`,
		ev.OrderID, statusFor[d.RoutingKey])
	if err != nil {
		slog.Error("status update failed, requeueing", "order_id", ev.OrderID, "err", err)
		d.Nack(false, true)
		return
	}
	d.Ack(false)
}

// ---------- helpers ----------

type statusRecorder struct {
	http.ResponseWriter
	code int
}

func (s *statusRecorder) WriteHeader(code int) { s.code = code; s.ResponseWriter.WriteHeader(code) }

func withMetrics(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, code: http.StatusOK}
		next.ServeHTTP(rec, r)
		httpDuration.WithLabelValues(r.Method, strconv.Itoa(rec.code)).Observe(time.Since(start).Seconds())
	})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

func serverError(w http.ResponseWriter, span trace.Span, err error) {
	slog.Error("request failed", "err", err)
	if span != nil {
		span.RecordError(err)
	}
	writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "internal error"})
}
