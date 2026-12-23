# Bulk AWS tagging — Terraform + GitHub Actions (multi-account, bash)

Multi-account, multi-region bulk tagging for security groups, IAM users,
IAM roles, EC2, S3, etc. Batches of 20 (2,000 ARNs = 100 calls).

## Honest architecture — read this first

**Terraform cannot tag arbitrary existing resources.** The AWS provider
has no generic resource to tag an existing security group / IAM user /
role / EC2 / S3 bucket across accounts and regions. So the split is:

- **Terraform provisions identities only:** GitHub OIDC provider (hub,
  optional toggle), read-only **plan role** + **apply role** in the hub
  account, and **TaggingRole** in each target account (provider aliases,
  examples for 2 targets — copy a block to add more).
- **Bash does the tagging:** `scripts/tag_multi.sh` (the verified
  multi-account script, adapted for CI) runs in GitHub Actions with
  `TAG_MODE=dry|test|yes`. IAM user/role via `iam tag-user/tag-role`;
  everything else via Resource Groups Tagging API. Backup JSONL before
  writes, conflict skip (never overwrite), `FailedResourcesMap` parsed,
  backup/failures uploaded as a workflow artifact.

Credentials are split: PRs assume the **plan role** (trust:
`repo:<org>/<repo>:pull_request`, read-only); apply/tagging assumes the
**apply role** (trust: `repo:<org>/<repo>:environment:prod` only).
No AWS access keys in GitHub — OIDC only, `id-token: write` only on the
two jobs that assume a role.

## Layout

```
.github/workflows/tagging.yml   PR plan+dry-run / dispatch apply+tag
terraform/                      hub roles, OIDC, target TaggingRoles
  main.tf providers.tf variables.tf outputs.tf backend.tf terraform.tfvars
  modules/tagging-role/         one TaggingRole per target account
scripts/tag_multi.sh            CI tagging (TAG_MODE=dry|test|yes)
arns.txt                        sample ARN list — replace with yours
```

## Edit these placeholders first

In `terraform/terraform.tfvars`: `hub_account_id`, `github_org`,
`github_repo`, `target_a_account_id`, `target_b_account_id`,
`state_bucket_name`, `target_deploy_role_name` if not
`OrganizationAccountAccessRole`, `create_oidc_provider=false` if the hub
already has a GitHub OIDC provider. In `arns.txt`: your real ARNs.
Note: newer GitHub repos can put immutable owner/repo IDs in the OIDC
`sub` claim — if assume-role fails, check the claim in the log and adjust
`plan_sub`/`apply_sub` in `terraform/main.tf`.

## Bootstrap order (before the first pipeline run)

Terraform/CI cannot create these for themselves:

1. **State bucket** in the hub account: S3 bucket with versioning,
   default encryption, public access block, TLS-only bucket policy.
   Name it in `state_bucket_name` + repo variable `TF_STATE_BUCKET`.
2. **Target deploy role** in each target account
   (`target_deploy_role_name`, e.g. `OrganizationAccountAccessRole`)
   trusting the hub account, able to create IAM role/policy — Terraform
   assumes it to create `TaggingRole`.
3. **First Terraform apply locally** (your admin credentials, hub):
   ```bash
   cd terraform
   terraform init -backend-config="bucket=<state-bucket>" -backend-config="region=us-east-1"
   terraform plan && terraform apply
   ```
   This creates OIDC provider, plan/apply roles, target TaggingRoles.
   (Chicken-and-egg: CI roles must exist before CI can assume them.)
4. **GitHub repo** (you create it; push this package). Repo variables
   (Settings → Secrets and variables → Actions → Variables):
   `AWS_PLAN_ROLE_ARN` and `AWS_APPLY_ROLE_ARN` (Terraform outputs),
   `AWS_REGION`, `TF_STATE_BUCKET`, optional `TAGS`.
5. **`prod` environment** (Settings → Environments): required reviewers
   + deployment branches = `main` only. Without this, any branch job
   referencing `prod` could present the environment claim.
6. **First run:** open a PR (plan + dry-run must pass), merge, then
   Actions → Bulk tagging → Run workflow on `main`, mode **`test`**
   (first batch, max 20), verify tags + backup artifact, then mode `yes`.

## How runs work

- **Pull request:** fmt → init → validate → Checkov → plan (plan role)
  → `TAG_MODE=dry` report. Tags nothing.
- **workflow_dispatch on main:** `prod` approval → apply role → fmt →
  init → validate → plan → apply saved plan → `TAG_MODE=test|yes` with
  your `tags` / `arns_file` inputs → backup artifact upload.
  Dispatch from any other branch does nothing (job condition).
- Concurrency guard: one run per ref at a time; applies never race state.

## Safety (script, unchanged from CloudShell version)

Dry-run report by account/region/type; backup JSONL one line per ARN
written **before** writes (backup failure skips that batch/resource);
existing key with a different value = conflict, skipped, never
overwritten; dedupe + invalid-line error; throttling retry; IAM/S3
global ARNs handled once; hub credentials preserved across assume-role;
non-zero exit if any resource failed. Check tag policies/SCPs and
tag-reactive automation (Turbot, Cloud Custodian, Karpenter discovery)
before a full `yes` run. Remove unused services from the tagging
policies in `terraform/main.tf` / `modules/tagging-role/main.tf`.

Permissions in each account: `tag:GetResources/TagResources`,
`iam:ListUserTags/TagUser/ListRoleTags/TagRole`, plus service tagging
per resource (e.g. `ec2:CreateTags` for security groups) — included in
the apply role (hub) and TaggingRole (targets).

## Add a target account

Copy provider alias `aws.target_b` → `aws.target_c` in
`terraform/providers.tf`, add `target_c_account_id` variable + tfvars
value, copy `module "target_b"` in `main.tf`, add its TaggingRole/deploy
role ARNs to the locals lists. Provider aliases cannot be dynamic.
