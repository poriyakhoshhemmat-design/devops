# Remote state. This file is partially configured on purpose: the bucket and table names
# are passed at `tofu init` time (or via -backend-config), so the same tree can be used for
# a second account without editing a committed file.
#
#   tofu init -backend-config="bucket=tfstate-prod-<account-id>" \
#             -backend-config="key=aws/prod/terraform.tfstate" \
#             -backend-config="region=eu-central-1" \
#             -backend-config="dynamodb_table=tfstate-lock"
#
# Why not local state: two operators, two laptops, one apply each, one lost VPC.
terraform {
  backend "s3" {
    # --- set at init time ------------------------------------------------------
    # bucket         = "tfstate-prod-000000000000"
    # key            = "aws/prod/terraform.tfstate"
    # region         = "eu-central-1"
    # dynamodb_table = "tfstate-lock"

    # --- always on -------------------------------------------------------------
    encrypt = true

    # Every state object is versioned, and versions expire after 90 days. Without
    # versioning, a corrupted state has no recovery but a manual reconstruction.
    # (Versioning is enabled in terraform/modules/state, not here - the bucket must
    # already exist when init runs.)

    # Prevents two applies from interleaving. The lock is a DynamoDB item that is *not*
    # released when a process dies, which is why runbooks/state-lock.md exists.
    # (OpenTofu 1.8 uses `dynamodb_table`; the newer `use_lockfile` S3 locking needs 1.10+.)
  }
}
