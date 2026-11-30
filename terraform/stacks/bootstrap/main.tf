# stacks/bootstrap: state bucket + CI roles for one account.

locals {
  state_bucket = "omnichat-tfstate-${var.env}"
  oidc_host    = "token.actions.githubusercontent.com"
  repo_sub     = "repo:${var.github_repository}"
}

# ----------------------------------------------------------- state bucket ---

resource "aws_s3_bucket" "tfstate" {
  bucket = local.state_bucket

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled" # every state version is recoverable
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "tfstate_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.tfstate.arn, "${aws_s3_bucket.tfstate.arn}/*"]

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
}

resource "aws_s3_bucket_policy" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  policy = data.aws_iam_policy_document.tfstate_bucket.json
}

# ------------------------------------------------------------ GitHub OIDC ---

resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://${local.oidc_host}"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

# terraform-plan: PR plans (GitHub environment "plan-<env>") and plans of
# reviewed code on main (nightly drift check).
data "aws_iam_policy_document" "plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values = [
        "${local.repo_sub}:environment:plan-${var.env}",
        "${local.repo_sub}:ref:refs/heads/main",
      ]
    }
  }
}

# terraform-apply: ONLY from the GitHub environment "<env>", which is limited
# to the main branch (and needs a reviewer for prod). PR code can never get it.
data "aws_iam_policy_document" "apply_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["${local.repo_sub}:environment:${var.env}"]
    }
  }
}

resource "aws_iam_role" "terraform_plan" {
  name                 = "terraform-plan"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_read_only" {
  role       = aws_iam_role.terraform_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# ReadOnlyAccess can read DATA, not just config. Plan only needs config, so
# take the data reads away (see Q5: "read-only" is not harmless).
data "aws_iam_policy_document" "plan_limits" {
  statement {
    sid    = "NoDataPlaneReads"
    effect = "Deny"
    actions = [
      "secretsmanager:GetSecretValue",
      "dynamodb:GetItem",
      "dynamodb:BatchGetItem",
      "dynamodb:Query",
      "dynamodb:Scan",
      "sqs:ReceiveMessage",
      "kinesis:GetRecords",
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:StartQuery",
    ]
    resources = ["*"]
  }

  statement {
    sid           = "NoObjectReadsOutsideState"
    effect        = "Deny"
    actions       = ["s3:GetObject", "s3:GetObjectVersion"]
    not_resources = ["${aws_s3_bucket.tfstate.arn}/*"]
  }

  # S3-native locking writes a .tflock object next to the state.
  statement {
    sid       = "StateLockFiles"
    effect    = "Allow"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*.tflock"]
  }
}

resource "aws_iam_role_policy" "plan_limits" {
  name   = "plan-limits"
  role   = aws_iam_role.terraform_plan.id
  policy = data.aws_iam_policy_document.plan_limits.json
}

resource "aws_iam_role" "terraform_apply" {
  name                 = "terraform-apply"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  max_session_duration = 3600
}

# Broad on purpose for now; tighten with a permissions boundary as the
# platform settles (and deny IAM changes outside a known path).
resource "aws_iam_role_policy_attachment" "apply_admin" {
  role       = aws_iam_role.terraform_apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# ------------------------------------------------- hub-peering (internal) ---
# Spokes assume this from their network stack to accept peering and add the
# return routes. It can do nothing else.

data "aws_iam_policy_document" "hub_peering_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type = "AWS"
      identifiers = flatten([
        for e in values(module.registry.spokes) : [
          "arn:aws:iam::${e.account_id}:role/terraform-plan",
          "arn:aws:iam::${e.account_id}:role/terraform-apply",
        ]
      ])
    }
  }
}

data "aws_iam_policy_document" "hub_peering" {
  statement {
    sid = "Peering"
    actions = [
      "ec2:AcceptVpcPeeringConnection",
      "ec2:CreateRoute",
      "ec2:DeleteRoute",
      "ec2:CreateTags",
      "ec2:Describe*",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "ReadHubNetworkParams"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["arn:aws:ssm:*:${local.me.account_id}:parameter/omnichat/network/*"]
  }
}

resource "aws_iam_role" "hub_peering" {
  count = local.me.is_hub ? 1 : 0

  name               = "hub-peering"
  assume_role_policy = data.aws_iam_policy_document.hub_peering_trust.json
}

resource "aws_iam_role_policy" "hub_peering" {
  count = local.me.is_hub ? 1 : 0

  name   = "hub-peering"
  role   = aws_iam_role.hub_peering[0].id
  policy = data.aws_iam_policy_document.hub_peering.json
}
