package main

import (
	"context"
	"errors"
	"log/slog"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	amqp "github.com/rabbitmq/amqp091-go"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/trace"
)

// runRelay moves events from the outbox table to RabbitMQ.
// Delivery is at-least-once: if the relay dies after publishing but before marking the row,
// the event is sent again. Consumers are idempotent, so that's safe.
func runRelay(ctx context.Context) error {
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

	slog.Info("outbox relay started")
	for ctx.Err() == nil {
		if err := relayOnce(ctx, db); err != nil && ctx.Err() == nil {
			slog.Warn("relay error, reconnecting in 3s", "err", err)
			select {
			case <-ctx.Done():
			case <-time.After(3 * time.Second):
			}
		}
	}
	slog.Info("relay stopped cleanly")
	return nil
}

func relayOnce(ctx context.Context, db *pgxpool.Pool) error {
	conn, ch, err := dialAMQP()
	if err != nil {
		return err
	}
	defer conn.Close()
	if err := ch.Confirm(false); err != nil { // publisher confirms: the broker acks every message
		return err
	}

	ticker := time.NewTicker(500 * time.Millisecond)
	defer ticker.Stop()
	for {
		n, err := publishBatch(ctx, db, ch)
		if err != nil {
			return err
		}
		if n > 0 {
			continue // drain a backlog without waiting for the next tick
		}
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
		}
	}
}

func publishBatch(ctx context.Context, db *pgxpool.Pool, ch *amqp.Channel) (int, error) {
	tx, err := db.Begin(ctx)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback(context.Background())

	// SKIP LOCKED: several relay replicas can run side by side without double-sending.
	rows, err := tx.Query(ctx, `
		SELECT id, event_type, payload::text, coalesce(traceparent, '')
		FROM outbox WHERE published_at IS NULL
		ORDER BY id LIMIT 50
		FOR UPDATE SKIP LOCKED`)
	if err != nil {
		return 0, err
	}
	type event struct {
		id                   int64
		kind, payload, trace string
	}
	var batch []event
	for rows.Next() {
		var e event
		if err := rows.Scan(&e.id, &e.kind, &e.payload, &e.trace); err != nil {
			rows.Close()
			return 0, err
		}
		batch = append(batch, e)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return 0, err
	}

	for _, e := range batch {
		pctx, span := tracer.Start(contextFromTraceparent(e.trace), "outbox.publish "+e.kind,
			trace.WithSpanKind(trace.SpanKindProducer))
		headers := amqp.Table{}
		otel.GetTextMapPropagator().Inject(pctx, amqpCarrier(headers))

		confirm, err := ch.PublishWithDeferredConfirmWithContext(pctx, exchange, e.kind, false, false, amqp.Publishing{
			ContentType:  "application/json",
			DeliveryMode: amqp.Persistent,
			MessageId:    strconv.FormatInt(e.id, 10),
			Headers:      headers,
			Body:         []byte(e.payload),
		})
		if err == nil && !confirm.Wait() {
			err = errors.New("broker nacked publish")
		}
		span.End()
		if err != nil {
			return 0, err
		}
		if _, err := tx.Exec(ctx, `UPDATE outbox SET published_at = now() WHERE id = $1`, e.id); err != nil {
			return 0, err
		}
	}
	return len(batch), tx.Commit(ctx)
}
