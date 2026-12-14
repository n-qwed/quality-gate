CREATE TABLE orders (
  id               serial PRIMARY KEY,
  user_id          integer NOT NULL,
  status           text NOT NULL DEFAULT 'pending'
                   CHECK (status IN ('pending', 'paid', 'shipped', 'delivered', 'cancelled')),
  total_cents      integer NOT NULL CHECK (total_cents >= 0),
  currency         text NOT NULL DEFAULT 'USD',
  payment_id       text,
  contact_email    text NOT NULL,
  shipping_name    text NOT NULL,
  shipping_address jsonb NOT NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  delivered_at     timestamptz
);

CREATE INDEX orders_user_created ON orders (user_id, created_at DESC, id DESC);

CREATE TABLE order_items (
  id               serial PRIMARY KEY,
  order_id         integer NOT NULL REFERENCES orders (id),
  sku              text NOT NULL,
  title            text NOT NULL,
  quantity         integer NOT NULL CHECK (quantity > 0),
  unit_price_cents integer NOT NULL CHECK (unit_price_cents >= 0),
  final_sale       boolean NOT NULL DEFAULT false
);

CREATE INDEX order_items_order ON order_items (order_id);
