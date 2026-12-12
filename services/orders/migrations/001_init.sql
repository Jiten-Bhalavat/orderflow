CREATE TABLE orders (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    sku         text        NOT NULL,
    quantity    int         NOT NULL CHECK (quantity > 0),
    email       text        NOT NULL,
    status      text        NOT NULL DEFAULT 'PENDING',
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX orders_created_at ON orders (created_at DESC);

-- Transactional outbox: events are written in the same transaction as the order.
CREATE TABLE outbox (
    id            bigserial   PRIMARY KEY,
    aggregate_id  uuid        NOT NULL,
    event_type    text        NOT NULL,
    payload       jsonb       NOT NULL,
    traceparent   text,
    created_at    timestamptz NOT NULL DEFAULT now(),
    published_at  timestamptz
);

-- Partial index: the relay only ever looks at unpublished rows.
CREATE INDEX outbox_unpublished ON outbox (id) WHERE published_at IS NULL;
