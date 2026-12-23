#!/bin/bash
# ============================================================
# Bulk AWS tagging — MULTI-ACCOUNT, BASH ONLY
# Bash + AWS CLI + jq (AWS CloudShell; jq preinstalled there)
#
# Multi-account: current account direct, other accounts via
#   assuming TaggingRole in each target account.
# Multi-region: account + region are read from each ARN.
# IAM user/role: tagged via `aws iam tag-user/tag-role`
#   (Resource Groups Tagging API does not reliably tag IAM).
# Everything else (security group, EC2, S3, Lambda, ...):
#   resourcegroupstaggingapi tag-resources, batches of <=20.
#   2,000 ARNs = 100 batch calls.
#
# Runs in GitHub Actions (OIDC apply role in the hub account) or
# CloudShell. Non-interactive CI mode:
#   TAG_MODE=dry|test|yes TAGS=... ARNS_FILE=arns.txt ./scripts/tag_multi.sh
#   dry  = report only, tag nothing, exit 0
#   test = first batch only (max 20)
#   yes  = tag all
# No TAG_MODE = interactive prompt (CloudShell use).
# OUTPUT_DIR (default .) receives backup/failure files for CI artifacts.
#
# FIRST: Terraform must have created TaggingRole in EACH target account.
#
# Safety: dry-run report first, then prompt:
#   test = first batch only (max 20)   yes = all   other = nothing
# Backup JSONL (one line per requested ARN) is written BEFORE
# writes; a failed backup skips that batch/resource. Existing
# tag key with a DIFFERENT value = conflict, skipped, never
# overwritten. FailedResourcesMap is parsed per resource.
# ============================================================

# ---------- EDIT THIS (or override via environment) ----------
TAGS="${TAGS:-Environment=prod,Owner=platform}"  # comma-separated, NO spaces; values cannot contain a comma
ARNS_FILE="${ARNS_FILE:-arns.txt}"
ROLE_NAME="${ROLE_NAME:-TaggingRole}"     # cross-account role in each target account
BATCH="${BATCH:-20}"                      # max 20 (TagResources API limit)
TAG_MODE="${TAG_MODE:-}"                  # dry|test|yes; empty = prompt
OUTPUT_DIR="${OUTPUT_DIR:-.}"             # backup/failure file directory
# --------------------------------------------------------------

case "$BATCH" in ''|*[!0-9]*) echo "ERROR: BATCH must be a number 1-20"; exit 1 ;; esac
if [ "$BATCH" -lt 1 ] || [ "$BATCH" -gt 20 ]; then echo "ERROR: BATCH must be 1-20"; exit 1; fi
case "$TAG_MODE" in ""|dry|test|yes) ;; *) echo "ERROR: TAG_MODE must be dry, test or yes (got: $TAG_MODE)"; exit 1 ;; esac
case "$ARNS_FILE" in /*|*../*|../*) echo "ERROR: ARNS_FILE must be a relative path inside the repo"; exit 1 ;; esac
mkdir -p "$OUTPUT_DIR" || { echo "ERROR: cannot create OUTPUT_DIR=$OUTPUT_DIR"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "ERROR: jq not found. It is preinstalled in AWS CloudShell — run this there."; exit 1; }
command -v aws >/dev/null 2>&1 || { echo "ERROR: aws CLI not found."; exit 1; }
[ -f "$ARNS_FILE" ] || { echo "ERROR: $ARNS_FILE not found. Upload it first (one ARN per line)."; exit 1; }

TAGS_JSON=$(printf '%s' "$TAGS" | jq -R '
  split(",") | map(select(length > 0) | split("=") | select(length >= 2) | {(.[0]): (.[1:] | join("="))}) | add // {}')
if [ -z "$TAGS_JSON" ] || [ "$TAGS_JSON" = "null" ] || [ "$TAGS_JSON" = "{}" ]; then
  echo "ERROR: TAGS is empty or not Key=Value,Key=Value format: $TAGS"; exit 1
fi
# IAM shorthand args: Key=Environment,Value=prod Key=Owner,Value=platform
IAM_TAG_ARGS=()
while IFS=$'\t' read -r _k _v; do IAM_TAG_ARGS+=("Key=$_k,Value=$_v"); done < <(
  printf '%s' "$TAGS_JSON" | jq -r 'to_entries[] | [.key, .value] | @tsv')

# Base (hub) credentials: in CI these come from configure-aws-credentials
# (OIDC). Save them so assuming a target role never loses the hub identity.
BASE_AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-}"
BASE_AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-}"
BASE_AWS_SESSION_TOKEN="${AWS_SESSION_TOKEN:-}"
restore_base_creds() {
  if [ -n "$BASE_AWS_ACCESS_KEY_ID" ]; then
    export AWS_ACCESS_KEY_ID="$BASE_AWS_ACCESS_KEY_ID"
    export AWS_SECRET_ACCESS_KEY="$BASE_AWS_SECRET_ACCESS_KEY"
    export AWS_SESSION_TOKEN="$BASE_AWS_SESSION_TOKEN"
  else
    unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
  fi
}
CURRENT_ACCOUNT=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
if [ -z "$CURRENT_ACCOUNT" ] || [ "$CURRENT_ACCOUNT" = "None" ]; then
  echo "ERROR: could not get current account (aws sts get-caller-identity failed)."; exit 1
fi
echo "Multi-account | Mode: ${TAG_MODE:-interactive} | Current account: $CURRENT_ACCOUNT | Tags: $TAGS | Batch: $BATCH"

# Clean list: trim, drop blanks/comments, dedupe
mapfile -t ALL_ARNS < <(tr -d '\r' < "$ARNS_FILE" \
  | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' \
  | grep -v '^$' | grep -v '^#' | sort -u)

INVALID=(); VALID_ARNS=()
for arn in "${ALL_ARNS[@]}"; do
  case "$arn" in arn:*:*:*:*:*) VALID_ARNS+=("$arn") ;; *) INVALID+=("$arn") ;; esac
done
if [ "${#INVALID[@]}" -gt 0 ]; then
  echo "ERROR: ${#INVALID[@]} line(s) in $ARNS_FILE are not ARNs — fix and re-run:"
  printf '  %s\n' "${INVALID[@]}"; exit 1
fi
ALL_ARNS=("${VALID_ARNS[@]}")
[ "${#ALL_ARNS[@]}" -eq 0 ] && { echo "ERROR: no ARNs found."; exit 1; }
echo "ARNs in $ARNS_FILE (deduped): ${#ALL_ARNS[@]}"

arn_service() { echo "$1" | cut -d: -f3; }
arn_region()  { local r; r=$(echo "$1" | cut -d: -f4); [ -z "$r" ] && r="us-east-1"; echo "$r"; }
arn_account() { local a; a=$(echo "$1" | cut -d: -f5); [ -z "$a" ] && a="$CURRENT_ACCOUNT"; echo "$a"; }
arn_resource(){ echo "$1" | cut -d: -f6-; }
# kind: iam-user | iam-role | api
arn_kind() {
  local svc res; svc=$(arn_service "$1"); res=$(arn_resource "$1")
  if [ "$svc" = "iam" ]; then
    case "$res" in user/*) echo "iam-user"; return ;; role/*) echo "iam-role"; return ;; esac
  fi
  echo "api"
}
arn_type() {  # e.g. ec2:security-group, iam:user, s3:bucket
  local svc res; svc=$(arn_service "$1"); res=$(arn_resource "$1")
  case "$res" in
    */*) echo "$svc:$(echo "$res" | cut -d/ -f1)" ;;
    *:*) echo "$svc:$(echo "$res" | cut -d: -f1)" ;;
    *)   if [ "$svc" = "s3" ]; then echo "s3:bucket"; else echo "$svc:$res"; fi ;;
  esac
}
iam_name() { local res; res=$(arn_resource "$1"); echo "${res##*/}"; }  # last segment (handles paths)

WORK_ARNS=("${ALL_ARNS[@]}")

# Groups: account|region|kind, sorted for deterministic order
mapfile -t TAG_GROUPS < <(
  for arn in "${WORK_ARNS[@]}"; do
    echo "$(arn_account "$arn")|$(arn_region "$arn")|$(arn_kind "$arn")"
  done | sort -u)

group_arns() {  # $1 account $2 region $3 kind -> prints matching ARNs
  local arn
  for arn in "${WORK_ARNS[@]}"; do
    if [ "$(arn_account "$arn")" = "$1" ] && [ "$(arn_region "$arn")" = "$2" ] && [ "$(arn_kind "$arn")" = "$3" ]; then
      echo "$arn"
    fi
  done
}

# Run aws with throttling retry. Stdout preserved; stderr shown on failure.
# Usage: out=$(aws_retry aws ... ) ; rc=$?
aws_retry() {
  local attempt=1 delay="${RETRY_SLEEP:-2}" out rc errf
  errf=$(mktemp)
  while :; do
    out=$("$@" 2>"$errf"); rc=$?
    if [ $rc -eq 0 ]; then printf '%s' "$out"; rm -f "$errf"; return 0; fi
    if [ $attempt -lt 4 ] && grep -qiE 'throttl|TooManyRequests|RequestLimitExceeded|rate exceeded' "$errf"; then
      echo "      throttled, retrying in ${delay}s..." >&2
      sleep "$delay"; delay=$((delay * 2)); attempt=$((attempt + 1)); continue
    fi
    cat "$errf" >&2; rm -f "$errf"; return $rc
  done
}

STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_FILE="$OUTPUT_DIR/tag-backup-$STAMP.jsonl"
FAIL_FILE="$OUTPUT_DIR/tag-failures-$STAMP.log"
TAGGED=0; FAILED=0; SKIPPED_CONFLICT=0
TEST_MODE=0

backup_line() {  # $1 account $2 region $3 arn $4 existing-tags-json-object
  jq -cn --arg account "$1" --arg region "$2" --arg arn "$3" --argjson existing "$4" \
    '{account:$account, region:$region, arn:$arn, existing_tags:$existing}' >> "$BACKUP_FILE"
}
has_conflict() {  # $1 existing-tags-json-object -> 0 if conflict
  printf '%s' "$1" | jq -e --argjson tags "$TAGS_JSON" \
    'any(to_entries[]; .key as $k | ($tags | has($k)) and $tags[$k] != .value)' >/dev/null 2>&1
}

# Credentials for one account. Fresh every group: never carry assumed
# creds into another account. Returns non-zero on assume failure.
set_creds() {  # $1 account
  restore_base_creds
  [ "$1" = "$CURRENT_ACCOUNT" ] && return 0
  echo "    Assuming role $ROLE_NAME in $1 ..."
  local creds
  creds=$(aws_retry aws sts assume-role \
      --role-arn "arn:aws:iam::$1:role/$ROLE_NAME" \
      --role-session-name ci-tagging \
      --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' \
      --output text) || return 1
  read -r AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN <<< "$creds"
  if [ -z "${AWS_ACCESS_KEY_ID:-}" ] || [ "$AWS_ACCESS_KEY_ID" = "None" ]; then return 1; fi
  export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
  return 0
}

apply_group() {  # $1 account $2 region $3 kind ; honours TEST_MODE (first batch)
  local ACCOUNT="$1" REGION="$2" KIND="$3"
  mapfile -t ARNS < <(group_arns "$ACCOUNT" "$REGION" "$KIND")
  [ "${#ARNS[@]}" -eq 0 ] && return
  if [ "$TEST_MODE" = "1" ] && [ "${#ARNS[@]}" -gt "$BATCH" ]; then
    ARNS=("${ARNS[@]:0:$BATCH}")
  fi
  local BATCHES=$(( (${#ARNS[@]} + BATCH - 1) / BATCH ))
  echo "--- $ACCOUNT / $REGION / $KIND: ${#ARNS[@]} ARN(s), $BATCHES batch(es)"

  if ! set_creds "$ACCOUNT"; then
    echo "    ERROR: assume-role failed for $ACCOUNT, skipping ${#ARNS[@]} ARN(s)"
    echo "assume-role failed: account=$ACCOUNT region=$REGION kind=$KIND arns=${#ARNS[@]}" >> "$FAIL_FILE"
    FAILED=$((FAILED + ${#ARNS[@]})); return
  fi

  local i arn
  if [ "$KIND" = "iam-user" ] || [ "$KIND" = "iam-role" ]; then
    local list_cmd tag_cmd name_flag
    if [ "$KIND" = "iam-user" ]; then list_cmd="list-user-tags"; tag_cmd="tag-user"; name_flag="--user-name"
    else list_cmd="list-role-tags"; tag_cmd="tag-role"; name_flag="--role-name"; fi
    for arn in "${ARNS[@]}"; do
      local name existing_json existing_obj
      name=$(iam_name "$arn")
      # Backup first (all pages); failure skips this resource
      existing_obj="{}"; local marker="" page ok=1
      while :; do
        if [ -n "$marker" ]; then
          page=$(aws_retry aws iam "$list_cmd" "$name_flag" "$name" --marker "$marker" --output json) || { ok=0; break; }
        else
          page=$(aws_retry aws iam "$list_cmd" "$name_flag" "$name" --output json) || { ok=0; break; }
        fi
        existing_obj=$(printf '%s\n%s' "$existing_obj" "$page" | jq -sc '
          .[0] + ((.[1].Tags // []) | map({(.Key): .Value}) | add // {})')
        marker=$(printf '%s' "$page" | jq -r 'if .IsTruncated then (.Marker // "") else "" end')
        [ -z "$marker" ] && break
      done
      if [ "$ok" != "1" ]; then
        echo "      ERROR: backup ($list_cmd) failed, NOT tagging: $arn"
        echo "backup failed: account=$ACCOUNT arn=$arn" >> "$FAIL_FILE"
        FAILED=$((FAILED + 1)); continue
      fi
      backup_line "$ACCOUNT" "$REGION" "$arn" "$existing_obj"
      if has_conflict "$existing_obj"; then
        echo "      SKIP (conflict, not overwritten): $arn"
        echo "conflict skipped: account=$ACCOUNT arn=$arn existing=$existing_obj" >> "$FAIL_FILE"
        SKIPPED_CONFLICT=$((SKIPPED_CONFLICT + 1)); continue
      fi
      if aws_retry aws iam "$tag_cmd" "$name_flag" "$name" --tags "${IAM_TAG_ARGS[@]}" >/dev/null; then
        echo "      tagged: $arn"; TAGGED=$((TAGGED + 1))
      else
        echo "      ERROR: $tag_cmd failed: $arn"
        echo "tag failed: account=$ACCOUNT arn=$arn" >> "$FAIL_FILE"
        FAILED=$((FAILED + 1))
      fi
    done
  else
    local batch backup_json out failed_count
    for (( i=0; i<${#ARNS[@]}; i+=BATCH )); do
      batch=("${ARNS[@]:i:BATCH}")
      echo "    batch $(( i/BATCH + 1 ))/$BATCHES: ${#batch[@]} resource(s)"
      if ! backup_json=$(aws_retry aws resourcegroupstaggingapi get-resources \
            --region "$REGION" --resource-arn-list "${batch[@]}" --output json); then
        echo "      ERROR: backup failed, batch NOT tagged"
        echo "backup failed: account=$ACCOUNT region=$REGION batch=$(( i/BATCH + 1 ))" >> "$FAIL_FILE"
        FAILED=$((FAILED + ${#batch[@]})); continue
      fi
      # One backup line per requested ARN (absent from response = untagged/not found -> {})
      local tag_list=()
      for arn in "${batch[@]}"; do
        local existing_obj
        existing_obj=$(printf '%s' "$backup_json" | jq -c --arg arn "$arn" '
          ([.ResourceTagMappingList[]? | select(.ResourceARN == $arn) | .Tags // []] | first // [])
          | map({(.Key): .Value}) | add // {}')
        backup_line "$ACCOUNT" "$REGION" "$arn" "$existing_obj"
        if has_conflict "$existing_obj"; then
          echo "      SKIP (conflict, not overwritten): $arn"
          echo "conflict skipped: account=$ACCOUNT region=$REGION arn=$arn existing=$existing_obj" >> "$FAIL_FILE"
          SKIPPED_CONFLICT=$((SKIPPED_CONFLICT + 1))
        else
          tag_list+=("$arn")
        fi
      done
      [ "${#tag_list[@]}" -eq 0 ] && continue
      if ! out=$(aws_retry aws resourcegroupstaggingapi tag-resources \
            --region "$REGION" --resource-arn-list "${tag_list[@]}" \
            --tags "$TAGS" --output json); then
        echo "      ERROR: tag-resources call failed"
        echo "tag call failed: account=$ACCOUNT region=$REGION batch=$(( i/BATCH + 1 ))" >> "$FAIL_FILE"
        FAILED=$((FAILED + ${#tag_list[@]})); continue
      fi
      failed_count=$(printf '%s' "$out" | jq -r '(.FailedResourcesMap // {}) | length' 2>/dev/null)
      case "$failed_count" in ''|*[!0-9]*) failed_count=0 ;; esac
      if [ "$failed_count" -gt 0 ]; then
        echo "      PARTIAL FAILURE: $failed_count of ${#tag_list[@]} failed (see $FAIL_FILE)"
        { echo "partial failure: account=$ACCOUNT region=$REGION batch=$(( i/BATCH + 1 ))"; echo "$out"; } >> "$FAIL_FILE"
      fi
      FAILED=$((FAILED + failed_count))
      TAGGED=$((TAGGED + ${#tag_list[@]} - failed_count))
    done
  fi
  restore_base_creds
}

echo ""
echo ">>> DRY-RUN (nothing will be tagged) — multi-account"
for g in "${TAG_GROUPS[@]}"; do
  IFS='|' read -r acct region kind <<< "$g"
  mapfile -t g_arns < <(group_arns "$acct" "$region" "$kind")
  # count by resource type
  types=$(for arn in "${g_arns[@]}"; do arn_type "$arn"; done | sort | uniq -c \
          | sed 's/^ *//' | paste -sd ', ' -)
  batches=$(( (${#g_arns[@]} + BATCH - 1) / BATCH ))
  echo "--- $acct / $region / $kind: ${#g_arns[@]} ARN(s) [$types] = $batches batch call(s)"
  printf '    %s\n' "${g_arns[@]:0:3}"
  [ "${#g_arns[@]}" -gt 3 ] && echo "    ... and $(( ${#g_arns[@]} - 3 )) more"
done

if [ "$TAG_MODE" = "dry" ]; then
  echo ""
  echo "DRY MODE: nothing was tagged."
  exit 0
fi
echo ""
if [ -n "$TAG_MODE" ]; then
  ANSWER="$TAG_MODE"
else
  echo ">>> Choose:  test = first batch only (max $BATCH)   yes = all ${#WORK_ARNS[@]}"
  read -p ">>> Type test or yes (anything else stops): " ANSWER
fi
case "$ANSWER" in
  test) TEST_MODE=1; echo "TEST MODE: first group, first batch only (max $BATCH)." ;;
  yes)  TEST_MODE=0 ;;
  *)    echo "Stopped. Nothing was tagged."; exit 0 ;;
esac

echo ""
echo ">>> APPLYING (backup -> $BACKUP_FILE)"
for g in "${TAG_GROUPS[@]}"; do
  IFS='|' read -r acct region kind <<< "$g"
  apply_group "$acct" "$region" "$kind"
  [ "$TEST_MODE" = "1" ] && break
done

echo ""
echo "Done. tagged: $TAGGED | failed: $FAILED | skipped (conflict): $SKIPPED_CONFLICT"
echo "Backup (JSONL, one line per requested ARN): $BACKUP_FILE"
if [ "$FAILED" -gt 0 ] || [ "$SKIPPED_CONFLICT" -gt 0 ]; then
  echo "Details in $FAIL_FILE — check it before assuming all are tagged."
fi
if [ "$TEST_MODE" = "1" ]; then
  echo "That was TEST mode. Re-run and type yes to tag the rest (re-tagging same values is harmless)."
fi

# CI must go red when anything failed (conflicts alone do not fail the run).
if [ "$FAILED" -gt 0 ]; then exit 1; fi
