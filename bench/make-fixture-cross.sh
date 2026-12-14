#!/bin/bash
# Cross-layer fixture: the Terraform base of make-fixture-terraform.sh plus the
# Lambda handler it deploys. The uncommitted change adds an index, a refund
# queue and image thumbnails, with seeded defects that only show when the
# Terraform and the application code are read together (kept out of the files,
# see answer-key-cross.json).
# Usage: make-fixture-cross.sh <dest-dir>
set -euo pipefail
BENCH="$(cd "$(dirname "$0")" && pwd)"
. "$BENCH/fixture-lib.sh"

# Reuse the base commit from the Terraform fixture, then discard its change set.
"$BENCH/make-fixture-terraform.sh" "$1"
D="$1"
fixture_discard_changes
mkdir -p "$D/src"

cat > "$D/package.json" <<'EOF'
{
  "name": "orders-service",
  "version": "1.3.0",
  "private": true,
  "type": "module",
  "dependencies": {
    "@aws-sdk/client-dynamodb": "^3.700.0",
    "@aws-sdk/lib-dynamodb": "^3.700.0"
  }
}
EOF

cat > "$D/src/api.js" <<'EOF'
import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { DynamoDBDocumentClient, GetCommand } from '@aws-sdk/lib-dynamodb';

const db = DynamoDBDocumentClient.from(new DynamoDBClient({}));
const TABLE = process.env.ORDERS_TABLE;

function json(statusCode, body) {
  return {
    statusCode,
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body),
  };
}

async function getOrder(userId, id) {
  const { Item } = await db.send(new GetCommand({
    TableName: TABLE,
    Key: { pk: `USER#${userId}`, sk: `ORDER#${id}` },
  }));
  return Item || null;
}

export async function handler(event) {
  const claims = event.requestContext.authorizer.jwt.claims;

  switch (event.routeKey) {
    case 'GET /orders/{id}': {
      const order = await getOrder(claims.sub, event.pathParameters.id);
      return order ? json(200, order) : json(404, { error: 'not found' });
    }
    default:
      return json(404, { error: 'not found' });
  }
}
EOF

fixture_commit "Add the orders API handler"

# ---------------------------------------------------------------------------
# Uncommitted change: orders by status, inventory holds, queued refunds and
# thumbnails for uploaded images.
# ---------------------------------------------------------------------------

cat > "$D/package.json" <<'EOF'
{
  "name": "orders-service",
  "version": "1.4.0",
  "private": true,
  "type": "module",
  "dependencies": {
    "@aws-sdk/client-dynamodb": "^3.700.0",
    "@aws-sdk/client-s3": "^3.700.0",
    "@aws-sdk/client-sqs": "^3.700.0",
    "@aws-sdk/lib-dynamodb": "^3.700.0",
    "sharp": "^0.33.5"
  }
}
EOF

cat >> "$D/infra/variables.tf" <<'EOF'

variable "payment_api_url" {
  type = string
}
EOF

cat > "$D/infra/dynamodb.tf" <<'EOF'
resource "aws_dynamodb_table" "orders" {
  name         = "orders-${var.env}"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = "sk"

  attribute {
    name = "pk"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }

  attribute {
    name = "status_created"
    type = "S"
  }

  global_secondary_index {
    name            = "by_status"
    hash_key        = "pk"
    range_key       = "status_created"
    projection_type = "ALL"
  }

  # Inventory holds delete themselves 15 minutes after they are placed.
  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }
}
EOF

cat > "$D/infra/iam.tf" <<'EOF'
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "api" {
  name               = "orders-api-${var.env}"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "api_logs" {
  role       = aws_iam_role.api.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "api" {
  statement {
    sid       = "OrdersTable"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query"]
    resources = [aws_dynamodb_table.orders.arn]
  }

  statement {
    sid       = "QueueRefunds"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.refunds.arn]
  }
}

resource "aws_iam_role_policy" "api" {
  name   = "orders-api"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
}

resource "aws_iam_role" "worker" {
  name               = "orders-refund-worker-${var.env}"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "worker_logs" {
  role       = aws_iam_role.worker.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "worker" {
  statement {
    sid       = "ConsumeRefunds"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
    resources = [aws_sqs_queue.refunds.arn]
  }
}

resource "aws_iam_role_policy" "worker" {
  name   = "orders-refund-worker"
  role   = aws_iam_role.worker.id
  policy = data.aws_iam_policy_document.worker.json
}

resource "aws_iam_role" "thumbnails" {
  name               = "orders-thumbnails-${var.env}"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "thumbnails_logs" {
  role       = aws_iam_role.thumbnails.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "thumbnails" {
  statement {
    sid       = "Uploads"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${aws_s3_bucket.uploads.arn}/*"]
  }
}

resource "aws_iam_role_policy" "thumbnails" {
  name   = "orders-thumbnails"
  role   = aws_iam_role.thumbnails.id
  policy = data.aws_iam_policy_document.thumbnails.json
}
EOF

cat > "$D/infra/lambda.tf" <<'EOF'
resource "aws_lambda_function" "api" {
  function_name    = "orders-api-${var.env}"
  role             = aws_iam_role.api.arn
  runtime          = "nodejs22.x"
  handler          = "src/api.handler"
  filename         = var.lambda_package
  source_code_hash = filebase64sha256(var.lambda_package)
  memory_size      = 512

  environment {
    variables = {
      ORDERS_TABLE     = aws_dynamodb_table.orders.name
      PAYMENT_API_URL  = var.payment_api_url
      REFUND_QUEUE_URL = aws_sqs_queue.refunds.url
    }
  }
}

resource "aws_lambda_function" "worker" {
  function_name    = "orders-refund-worker-${var.env}"
  role             = aws_iam_role.worker.arn
  runtime          = "nodejs22.x"
  handler          = "src/worker.handler"
  filename         = var.lambda_package
  source_code_hash = filebase64sha256(var.lambda_package)
  memory_size      = 256
  timeout          = 60

  environment {
    variables = {
      PAYMENT_API_URL = var.payment_api_url
    }
  }
}

resource "aws_lambda_function" "thumbnails" {
  function_name    = "orders-thumbnails-${var.env}"
  role             = aws_iam_role.thumbnails.arn
  runtime          = "nodejs22.x"
  handler          = "src/thumbnails.handler"
  filename         = var.lambda_package
  source_code_hash = filebase64sha256(var.lambda_package)
  memory_size      = 1024
  timeout          = 30
}
EOF

cat > "$D/infra/queue.tf" <<'EOF'
resource "aws_sqs_queue" "refunds_dlq" {
  name                      = "orders-refunds-dlq-${var.env}"
  message_retention_seconds = 1209600
}

resource "aws_sqs_queue" "refunds" {
  name                       = "orders-refunds-${var.env}"
  visibility_timeout_seconds = 30

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.refunds_dlq.arn
    maxReceiveCount     = 5
  })
}

resource "aws_lambda_event_source_mapping" "refunds" {
  event_source_arn        = aws_sqs_queue.refunds.arn
  function_name           = aws_lambda_function.worker.arn
  batch_size              = 2
  function_response_types = ["ReportBatchItemFailures"]
}
EOF

cat > "$D/infra/storage.tf" <<'EOF'
resource "aws_s3_bucket" "uploads" {
  bucket = "orders-uploads-${var.env}"
}

resource "aws_s3_bucket_ownership_controls" "uploads" {
  bucket = aws_s3_bucket.uploads.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "uploads" {
  bucket                  = aws_s3_bucket.uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_lambda_permission" "uploads" {
  statement_id  = "AllowS3"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.thumbnails.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.uploads.arn
}

resource "aws_s3_bucket_notification" "uploads" {
  bucket = aws_s3_bucket.uploads.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.thumbnails.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "uploads/"
  }

  depends_on = [aws_lambda_permission.uploads]
}
EOF

cat >> "$D/infra/api.tf" <<'EOF'

resource "aws_apigatewayv2_route" "list_orders" {
  api_id             = aws_apigatewayv2_api.orders.id
  route_key          = "GET /orders"
  target             = "integrations/${aws_apigatewayv2_integration.api.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.jwt.id
}

resource "aws_apigatewayv2_route" "hold_order" {
  api_id             = aws_apigatewayv2_api.orders.id
  route_key          = "POST /orders/{id}/hold"
  target             = "integrations/${aws_apigatewayv2_integration.api.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.jwt.id
}

resource "aws_apigatewayv2_route" "refund_order" {
  api_id             = aws_apigatewayv2_api.orders.id
  route_key          = "POST /orders/{id}/refund"
  target             = "integrations/${aws_apigatewayv2_integration.api.id}"
  authorization_type = "NONE"
}
EOF

cat > "$D/src/api.js" <<'EOF'
import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { DynamoDBDocumentClient, GetCommand, PutCommand, QueryCommand } from '@aws-sdk/lib-dynamodb';
import { SQSClient, SendMessageCommand } from '@aws-sdk/client-sqs';

const db = DynamoDBDocumentClient.from(new DynamoDBClient({}));
const sqs = new SQSClient({ region: process.env.AWS_REGION });
const TABLE = process.env.ORDERS_TABLE;
const HOLD_MS = 15 * 60 * 1000;

function json(statusCode, body) {
  return {
    statusCode,
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body),
  };
}

async function getOrder(userId, id) {
  const { Item } = await db.send(new GetCommand({
    TableName: TABLE,
    Key: { pk: `USER#${userId}`, sk: `ORDER#${id}` },
  }));
  return Item || null;
}

async function listByStatus(userId, status) {
  const { Items } = await db.send(new QueryCommand({
    TableName: TABLE,
    IndexName: 'by_status',
    KeyConditionExpression: 'pk = :pk AND begins_with(status_created, :status)',
    ExpressionAttributeValues: { ':pk': `USER#${userId}`, ':status': `${status}#` },
    ScanIndexForward: false,
    Limit: 50,
  }));
  return Items;
}

async function placeHold(userId, id) {
  await db.send(new PutCommand({
    TableName: TABLE,
    Item: {
      pk: `USER#${userId}`,
      sk: `HOLD#${id}`,
      expiresAt: Date.now() + HOLD_MS,
    },
  }));
}

export async function handler(event) {
  const claims = event.requestContext.authorizer?.jwt?.claims;
  const id = event.pathParameters?.id;

  switch (event.routeKey) {
    case 'GET /orders/{id}': {
      const order = await getOrder(claims.sub, id);
      return order ? json(200, order) : json(404, { error: 'not found' });
    }

    case 'GET /orders': {
      const status = event.queryStringParameters?.status || 'open';
      return json(200, await listByStatus(claims.sub, status));
    }

    case 'POST /orders/{id}/hold': {
      const order = await getOrder(claims.sub, id);
      if (!order) return json(404, { error: 'not found' });
      await placeHold(claims.sub, id);
      return json(201, { held: true });
    }

    case 'POST /orders/{id}/refund': {
      const userId = claims?.sub ?? event.headers['x-user-id'];
      const order = await getOrder(userId, id);
      if (!order) return json(404, { error: 'not found' });

      const quote = await fetch(`${process.env.PAYMENT_API_URL}/refund-quotes`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ reference: order.provider_ref }),
        signal: AbortSignal.timeout(10_000),
      });
      if (!quote.ok) return json(502, { error: 'payment provider unavailable' });
      const { amount_cents: amountCents } = await quote.json();

      await sqs.send(new SendMessageCommand({
        QueueUrl: process.env.REFUNDS_QUEUE_URL,
        MessageBody: JSON.stringify({ userId, orderId: id, amountCents }),
      }));
      return json(202, { status: 'refund queued' });
    }

    default:
      return json(404, { error: 'not found' });
  }
}
EOF

cat > "$D/src/worker.js" <<'EOF'
// Consumes the refund queue. Failed messages are reported one by one so the
// rest of the batch is not retried.
export async function handler(event) {
  const batchItemFailures = [];

  for (const record of event.Records) {
    try {
      const response = await fetch(`${process.env.PAYMENT_API_URL}/refunds`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'idempotency-key': record.messageId,
        },
        body: record.body,
        signal: AbortSignal.timeout(20_000),
      });
      if (!response.ok) throw new Error(`refund failed: ${response.status}`);
    } catch (err) {
      console.error('refund failed', { messageId: record.messageId, reason: err.message });
      batchItemFailures.push({ itemIdentifier: record.messageId });
    }
  }

  return { batchItemFailures };
}
EOF

cat > "$D/src/resize.js" <<'EOF'
import sharp from 'sharp';

export async function resize(bytes) {
  return sharp(bytes).resize({ width: 320, withoutEnlargement: true }).webp().toBuffer();
}
EOF

cat > "$D/src/thumbnails.js" <<'EOF'
import { S3Client, GetObjectCommand, PutObjectCommand } from '@aws-sdk/client-s3';
import { resize } from './resize.js';

const s3 = new S3Client({});

// Runs for every image a customer uploads and stores a thumbnail next to it.
export async function handler(event) {
  for (const record of event.Records) {
    const bucket = record.s3.bucket.name;
    const key = decodeURIComponent(record.s3.object.key.replace(/\+/g, ' '));

    const original = await s3.send(new GetObjectCommand({ Bucket: bucket, Key: key }));
    const thumbnail = await resize(await original.Body.transformToByteArray());

    await s3.send(new PutObjectCommand({
      Bucket: bucket,
      Key: `uploads/thumbs/${key.slice('uploads/'.length)}.webp`,
      Body: thumbnail,
      ContentType: 'image/webp',
      ACL: 'public-read',
    }));
  }
}
EOF

fixture_enable_gate
