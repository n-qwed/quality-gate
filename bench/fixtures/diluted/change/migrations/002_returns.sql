-- Returns: a customer sends items of a delivered order back and is refunded.

ALTER TABLE order_items
  ADD COLUMN returned_quantity integer NOT NULL DEFAULT 0
  CHECK (returned_quantity >= 0 AND returned_quantity <= quantity);

CREATE TABLE returns (
  id                   serial PRIMARY KEY,
  order_id             integer NOT NULL REFERENCES orders (id),
  user_id              integer NOT NULL,
  status               text NOT NULL DEFAULT 'requested'
                       CHECK (status IN ('requested', 'approved', 'rejected',
                                         'received', 'refunded', 'cancelled')),
  reason_code          text NOT NULL,
  reason_note          text,
  refund_cents         integer NOT NULL CHECK (refund_cents >= 0),
  restocking_fee_cents integer NOT NULL DEFAULT 0 CHECK (restocking_fee_cents >= 0),
  label_url            text,
  label_expires_at     timestamptz,
  provider_refund_id   text UNIQUE,
  -- Millisecond precision: the list cursor carries this value through JSON.
  created_at           timestamptz(3) NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX returns_user_created ON returns (user_id, created_at DESC, id DESC);
CREATE INDEX returns_order ON returns (order_id);
CREATE INDEX returns_status_created ON returns (status, created_at DESC);

CREATE TABLE return_items (
  return_id     integer NOT NULL REFERENCES returns (id) ON DELETE CASCADE,
  order_item_id integer NOT NULL REFERENCES order_items (id),
  quantity      integer NOT NULL CHECK (quantity > 0),
  PRIMARY KEY (return_id, order_item_id)
);

-- Audit trail. actor is "user:<id>", "support:<id>" or "payments".
CREATE TABLE return_events (
  id         serial PRIMARY KEY,
  return_id  integer NOT NULL REFERENCES returns (id) ON DELETE CASCADE,
  actor      text NOT NULL,
  type       text NOT NULL,
  detail     jsonb NOT NULL DEFAULT '{}',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX return_events_return ON return_events (return_id, id);

-- Payment provider events that were handled, to ignore redeliveries.
CREATE TABLE webhook_events (
  provider_event_id text PRIMARY KEY,
  received_at       timestamptz NOT NULL DEFAULT now()
);
