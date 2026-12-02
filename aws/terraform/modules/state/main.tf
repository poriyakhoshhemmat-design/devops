# The state bucket and its lock table.
#
# This module is applied ONCE, with local state, before anything else exists. That is not a
# wart — it is the bottom of the bootstrap: state cannot be stored in a bucket that the
# state has to create.
#
#   cd terraform/modules/state && tofu init && tofu apply -var 'bucket_suffix=<account-id>'
#   tofu state push ...          # optional: move the local state to the bucket afterwards
#
# What it protects, in order of how much it hurts:
#   * versioning — a corrupted state object can be rolled back to an earlier version
#   * object lock — an attacker with s3:DeleteObject cannot delete the history
#   * SSE-KMS — state contains secrets in plaintext (RDS passwords, API keys), so the
#     bucket is encrypted with a customer-managed key, not SSE-S3
#   * public access block — belt and braces, because one policy mistake is all it takes
terraform {
  required_version = ">= 1.8.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
  }
}

variable "bucket_suffix" {
  description = "Account id or similar unique suffix. S3 bucket names are global across every AWS customer."
  type        = string
}

variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "lock_table" {
  type    = string
  default = "tfstate-lock"
}

variable "force_destroy" {
  description = "Allow deletion of a non-empty bucket. true only in a sandbox account — it is the difference between a mistake and a catastrophe."
  type        = bool
  default     = false
}

provider "aws" {
  region = var.region
}

resource "aws_kms_key" "state" {
  description             = "OpenTofu state encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  # A state bucket whose key can be deleted is a state bucket that can be made unreadable.
  tags = { Name = "tfstate" }
}

resource "aws_kms_alias" "state" {
  name          = "alias/tfstate"
  target_key_id = aws_kms_key.state.key_id
}

resource "aws_s3_bucket" "state" {
  bucket = "tfstate-${var.bucket_suffix}"

  # Versioning must be on BEFORE object lock can be enabled, and object lock can only be
  # enabled at creation time. This ordering is why the module exists at all.
  object_lock_enabled = true

  lifecycle {
    prevent_destroy = true
  }

  tags = { Name = "tfstate", Purpose = "opentofu-state" }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Governance mode: a principal with s3:BypassGovernanceRetention can still delete. Compliance
# mode cannot be undone by anyone, including the root user, until the retention expires —
# which is right for audit logs and dangerous for state. Governance is the deliberate choice.
resource "aws_s3_bucket_object_lock_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = 30
    }
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.state.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Deny anything that is not TLS, and deny unencrypted uploads. Without this, one badly
# configured client can write plaintext state.
data "aws_iam_policy_document" "state" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid    = "DenyUnencryptedUploads"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.state.arn}/*"]

    condition {
      test     = "StringNotEquals"
      variable = "s3:x-amz-server-side-encryption"
      values   = ["aws:kms"]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state.json
}

resource "aws_dynamodb_table" "lock" {
  name         = var.lock_table
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.state.arn
  }

  tags = { Name = var.lock_table, Purpose = "opentofu-lock" }
}

output "bucket" {
  value = aws_s3_bucket.state.id
}

output "kms_key_arn" {
  value = aws_kms_key.state.arn
}

output "lock_table" {
  value = aws_dynamodb_table.lock.name
}

output "init_command" {
  description = "Copy-paste for the next stack's init. Keeps the backend config out of git."
  value       = "tofu init -backend-config=\"bucket=${aws_s3_bucket.state.id}\" -backend-config=\"region=${var.region}\" -backend-config=\"dynamodb_table=${aws_dynamodb_table.lock.name}\""
}
