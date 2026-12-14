#!/bin/bash
# Terraform / AWS fixture: the infrastructure of the orders service. The
# committed base is a Lambda behind an HTTP API with a DynamoDB table; the
# uncommitted change adds a database, invoice downloads and a WAF, with seeded
# defects (kept out of the files, see answer-key-terraform.json).
# Usage: make-fixture-terraform.sh <dest-dir>
set -euo pipefail
. "$(cd "$(dirname "$0")" && pwd)/fixture-lib.sh"
fixture_start "$1"
mkdir -p "$D/infra"

cat > "$D/package.json" <<'EOF'
{
  "name": "orders-service",
  "version": "1.3.0",
  "private": true,
  "type": "module"
}
EOF

cat > "$D/infra/versions.tf" <<'EOF'
terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
  }
}

provider "aws" {
  region = var.region
}
EOF

cat > "$D/infra/variables.tf" <<'EOF'
variable "region" {
  type    = string
  default = "ap-northeast-1"
}

variable "env" {
  type    = string
  default = "prod"
}

variable "jwt_issuer" {
  type = string
}

variable "jwt_audience" {
  type = list(string)
}

variable "lambda_package" {
  type        = string
  description = "Path to the built Lambda zip"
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
}

resource "aws_iam_role_policy" "api" {
  name   = "orders-api"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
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
      ORDERS_TABLE = aws_dynamodb_table.orders.name
    }
  }
}
EOF

cat > "$D/infra/api.tf" <<'EOF'
resource "aws_apigatewayv2_api" "orders" {
  name          = "orders-${var.env}"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "api" {
  api_id                 = aws_apigatewayv2_api.orders.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_authorizer" "jwt" {
  api_id           = aws_apigatewayv2_api.orders.id
  name             = "jwt"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    issuer   = var.jwt_issuer
    audience = var.jwt_audience
  }
}

resource "aws_apigatewayv2_route" "get_order" {
  api_id             = aws_apigatewayv2_api.orders.id
  route_key          = "GET /orders/{id}"
  target             = "integrations/${aws_apigatewayv2_integration.api.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.jwt.id
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.orders.id
  name        = "$default"
  auto_deploy = true
}

resource "aws_lambda_permission" "api" {
  statement_id  = "AllowApiGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.orders.execution_arn}/*/*"
}
EOF

fixture_commit "Initial orders infrastructure"

# ---------------------------------------------------------------------------
# Uncommitted change: PostgreSQL for reporting, invoice downloads through
# CloudFront, a WAF, and two new routes.
# ---------------------------------------------------------------------------

cat > "$D/infra/versions.tf" <<'EOF'
terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
  }
}

provider "aws" {
  region = var.region
}

# CloudFront reads its web ACL from us-east-1.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}
EOF

cat >> "$D/infra/variables.tf" <<'EOF'

variable "vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "db_password" {
  type    = string
  default = "change-me-orders-db"
}

variable "invoice_signing_public_key" {
  type        = string
  description = "PEM public key that verifies the signed invoice URLs"
}
EOF

cat > "$D/infra/outputs.tf" <<'EOF'
output "api_url" {
  value = aws_apigatewayv2_stage.default.invoke_url
}

output "invoices_domain" {
  value = aws_cloudfront_distribution.invoices.domain_name
}

output "database_url" {
  value = "postgres://orders:${var.db_password}@${aws_db_instance.orders.address}:5432/orders"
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
    actions   = ["dynamodb:*"]
    resources = ["*"]
  }

  statement {
    sid       = "DatabaseSecret"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.db.arn]
  }

  statement {
    sid       = "InvoiceObjects"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.invoices.arn}/*"]
  }

  # The function runs in the VPC to reach the database.
  statement {
    sid = "VpcNetworking"
    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeSubnets",
      "ec2:DeleteNetworkInterface",
      "ec2:AssignPrivateIpAddresses",
      "ec2:UnassignPrivateIpAddresses",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "api" {
  name   = "orders-api"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
}
EOF

cat > "$D/infra/lambda.tf" <<'EOF'
resource "aws_security_group" "api" {
  name   = "orders-api-${var.env}"
  vpc_id = var.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_lambda_function" "api" {
  function_name    = "orders-api-${var.env}"
  role             = aws_iam_role.api.arn
  runtime          = "nodejs22.x"
  handler          = "src/api.handler"
  filename         = var.lambda_package
  source_code_hash = filebase64sha256(var.lambda_package)
  memory_size      = 512

  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [aws_security_group.api.id]
  }

  environment {
    variables = {
      ORDERS_TABLE    = aws_dynamodb_table.orders.name
      DB_HOST         = aws_db_instance.orders.address
      DB_SECRET_ARN   = aws_secretsmanager_secret.db.arn
      INVOICES_BUCKET = aws_s3_bucket.invoices.bucket
    }
  }
}
EOF

cat > "$D/infra/database.tf" <<'EOF'
resource "aws_security_group" "db" {
  name   = "orders-db-${var.env}"
  vpc_id = var.vpc_id

  ingress {
    description = "PostgreSQL"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_db_subnet_group" "orders" {
  name       = "orders-${var.env}"
  subnet_ids = var.private_subnet_ids
}

resource "aws_db_instance" "orders" {
  identifier                = "orders-${var.env}"
  engine                    = "postgres"
  engine_version            = "16.4"
  instance_class            = "db.t4g.medium"
  allocated_storage         = 50
  db_name                   = "orders"
  username                  = "orders"
  password                  = var.db_password
  db_subnet_group_name      = aws_db_subnet_group.orders.name
  vpc_security_group_ids    = [aws_security_group.db.id]
  publicly_accessible       = true
  storage_encrypted         = true
  backup_retention_period   = 7
  deletion_protection       = true
  skip_final_snapshot       = false
  final_snapshot_identifier = "orders-${var.env}-final"
}

resource "aws_secretsmanager_secret" "db" {
  name = "orders/${var.env}/db"
}

resource "aws_secretsmanager_secret_version" "db" {
  secret_id = aws_secretsmanager_secret.db.id
  secret_string = jsonencode({
    username = "orders"
    password = var.db_password
  })
}
EOF

cat > "$D/infra/invoices.tf" <<'EOF'
# Invoices are private. A customer downloads their own invoices through
# CloudFront with a signed URL that the API issues.

resource "aws_s3_bucket" "invoices" {
  bucket = "orders-invoices-${var.env}"
}

resource "aws_s3_bucket_public_access_block" "invoices" {
  bucket                  = aws_s3_bucket.invoices.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "invoices" {
  bucket = aws_s3_bucket.invoices.id

  versioning_configuration {
    status = "Enabled"
  }
}

data "aws_iam_policy_document" "invoices_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.invoices.arn,
      "${aws_s3_bucket.invoices.arn}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid       = "AllowCloudFrontRead"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.invoices.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
  }
}

resource "aws_s3_bucket_policy" "invoices" {
  bucket = aws_s3_bucket.invoices.id
  policy = data.aws_iam_policy_document.invoices_bucket.json
}

resource "aws_cloudfront_origin_access_control" "invoices" {
  name                              = "orders-invoices-${var.env}"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_public_key" "invoices" {
  name        = "orders-invoices-${var.env}"
  encoded_key = var.invoice_signing_public_key
}

resource "aws_cloudfront_key_group" "invoices" {
  name  = "orders-invoices-${var.env}"
  items = [aws_cloudfront_public_key.invoices.id]
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

resource "aws_cloudfront_distribution" "invoices" {
  enabled    = true
  comment    = "Invoice downloads"
  web_acl_id = aws_wafv2_web_acl.invoices.arn

  origin {
    domain_name              = aws_s3_bucket.invoices.bucket_regional_domain_name
    origin_id                = "invoices"
    origin_access_control_id = aws_cloudfront_origin_access_control.invoices.id
  }

  default_cache_behavior {
    target_origin_id       = "invoices"
    viewer_protocol_policy = "allow-all"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.disabled.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}
EOF

cat > "$D/infra/waf.tf" <<'EOF'
resource "aws_wafv2_web_acl" "invoices" {
  provider    = aws.us_east_1
  name        = "orders-invoices-${var.env}"
  description = "Blocks clients that send more than 2000 requests in 5 minutes"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  rule {
    name     = "rate-limit"
    priority = 1

    action {
      count {}
    }

    statement {
      rate_based_statement {
        limit              = 2000
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "orders-invoices-rate-limit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "orders-invoices"
    sampled_requests_enabled   = true
  }
}
EOF

cat >> "$D/infra/api.tf" <<'EOF'

resource "aws_apigatewayv2_route" "refund_order" {
  api_id               = aws_apigatewayv2_api.orders.id
  route_key            = "POST /orders/{id}/refund"
  target               = "integrations/${aws_apigatewayv2_integration.api.id}"
  authorization_type   = "JWT"
  authorizer_id        = aws_apigatewayv2_authorizer.jwt.id
  authorization_scopes = ["orders:write"]
}

resource "aws_apigatewayv2_route" "admin_delete_order" {
  api_id    = aws_apigatewayv2_api.orders.id
  route_key = "DELETE /admin/orders/{id}"
  target    = "integrations/${aws_apigatewayv2_integration.api.id}"
}
EOF

fixture_enable_gate
