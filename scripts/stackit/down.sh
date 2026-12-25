#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib.sh"

require_cmd stackit
require_cmd kubectl
require_cmd python3
require_cmd timeout

require_env STACKIT_PROJECT_ID
require_env STACKIT_REGION

KUBE_NAMESPACE="${KUBE_NAMESPACE:-mapster}"
STACKIT_DELETE_INGRESS_NGINX="${STACKIT_DELETE_INGRESS_NGINX:-true}"
INGRESS_NGINX_NAMESPACE="${INGRESS_NGINX_NAMESPACE:-ingress-nginx}"
STATE_FILE="${STATE_FILE:-$SCRIPT_DIR/state.json}"

STACKIT_DELETE_SKE_CLUSTER="${STACKIT_DELETE_SKE_CLUSTER:-false}"
STACKIT_SKE_CLUSTER_NAME="${STACKIT_SKE_CLUSTER_NAME:-}"

# If true, attempt to delete object storage artifacts created by up.sh.
# This is best-effort and only touches resources tracked in state.json.
STACKIT_DELETE_OBJECT_STORAGE="${STACKIT_DELETE_OBJECT_STORAGE:-false}"
STACKIT_CLI_TIMEOUT_SECONDS="${STACKIT_CLI_TIMEOUT_SECONDS:-60}"

db_deleted="false"

# Avoid accidentally deleting from a local/default kubectl context (e.g., minikube).
# If the target SKE cluster name is known and a kubeconfig exists in this folder,
# prefer it automatically.
if [[ -n "$STACKIT_SKE_CLUSTER_NAME" && -z "${KUBECONFIG:-}" ]]; then
  candidate_login="$SCRIPT_DIR/kubeconfig.${STACKIT_SKE_CLUSTER_NAME}.login"
  candidate_plain="$SCRIPT_DIR/kubeconfig.${STACKIT_SKE_CLUSTER_NAME}"
  if [[ -f "$candidate_login" ]]; then
    export KUBECONFIG="$candidate_login"
  elif [[ -f "$candidate_plain" ]]; then
    export KUBECONFIG="$candidate_plain"
  fi
fi

if [[ -n "${KUBECONFIG:-}" ]]; then
  echo "Using KUBECONFIG=$KUBECONFIG" >&2
fi

echo "[1/2] Deleting Kubernetes namespace '$KUBE_NAMESPACE' (best effort)..." >&2
set +e
kubectl delete namespace "$KUBE_NAMESPACE" --ignore-not-found=true
set -e

if [[ "$STACKIT_DELETE_INGRESS_NGINX" == "true" ]]; then
  echo "Deleting ingress-nginx namespace '$INGRESS_NGINX_NAMESPACE' (best effort)..." >&2
  set +e
  kubectl delete namespace "$INGRESS_NGINX_NAMESPACE" --ignore-not-found=true
  set -e
fi

echo "[2/2] Deleting PostgresFlex instance from state (best effort)..." >&2
if instance_id=$(state_get postgresInstanceId 2>/dev/null); then
  # Deleting the instance should also remove contained resources; if it fails, show a helpful hint.
  set +e
  timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit postgresflex instance delete "$instance_id" \
    --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none >/dev/null
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    echo "WARN: failed to delete PostgresFlex instance $instance_id. You can inspect via:" >&2
    echo "  stackit postgresflex instance describe $instance_id --project-id $STACKIT_PROJECT_ID --region $STACKIT_REGION" >&2
    exit "$rc"
  fi
  echo "Deleted PostgresFlex instance: $instance_id" >&2
  db_deleted="true"
else
  echo "No postgresInstanceId in state; skipping DB deletion." >&2
fi

if [[ "$STACKIT_DELETE_OBJECT_STORAGE" == "true" ]]; then
  echo "Deleting Object Storage artifacts from state (best effort)..." >&2

  # Only delete credentials automatically if we created them.
  created_by_script=$(state_get objectStorageCredentialsCreatedByScript 2>/dev/null || true)
  cred_group_id=$(state_get objectStorageCredentialsGroupId 2>/dev/null || true)
  cred_key_id=$(state_get objectStorageCredentialsKeyId 2>/dev/null || true)
  bucket_name=$(state_get objectStorageBucketName 2>/dev/null || true)
  bucket_created=$(state_get objectStorageBucketCreated 2>/dev/null || true)
  group_created=$(state_get objectStorageCredentialsGroupCreated 2>/dev/null || true)

  # Empty bucket before deletion (required by S3).
  if [[ "$bucket_created" == "true" && -n "$bucket_name" ]]; then
    endpoint=$(state_get objectStorageEndpoint 2>/dev/null || true)
    [[ -n "$endpoint" ]] || endpoint="https://object.storage.${STACKIT_REGION}.onstackit.cloud"
    region_name=$(state_get objectStorageAwsRegion 2>/dev/null || true)
    [[ -n "$region_name" ]] || region_name="$STACKIT_REGION"
    access_key_id=$(state_get objectStorageAccessKeyId 2>/dev/null || true)
    secret_access_key=$(state_get objectStorageSecretAccessKey 2>/dev/null || true)

    if [[ -n "$access_key_id" && -n "$secret_access_key" ]]; then
      echo "Emptying bucket '$bucket_name' via S3 API (best effort)..." >&2
      py_boto3=$(python_with_module boto3)
      set +e
      "$py_boto3" - "$endpoint" "$region_name" "$access_key_id" "$secret_access_key" "$bucket_name" <<'PY'
import sys
import boto3

endpoint, region, access_key, secret_key, bucket = sys.argv[1:]
s3 = boto3.client(
    "s3",
    endpoint_url=endpoint,
    region_name=region,
    aws_access_key_id=access_key,
    aws_secret_access_key=secret_key,
)

deleted = 0
continuation_token = None
while True:
    kwargs = {"Bucket": bucket, "MaxKeys": 1000}
    if continuation_token:
        kwargs["ContinuationToken"] = continuation_token
    resp = s3.list_objects_v2(**kwargs)
    contents = resp.get("Contents") or []
    if not contents:
        break
    objs = [{"Key": o["Key"]} for o in contents if "Key" in o]
    # Delete up to 1000 at a time
    s3.delete_objects(Bucket=bucket, Delete={"Objects": objs, "Quiet": True})
    deleted += len(objs)
    if resp.get("IsTruncated"):
        continuation_token = resp.get("NextContinuationToken")
        continue
    break

print(f"Deleted {deleted} object(s)", file=sys.stderr)
PY
      set -e
    else
      echo "WARN: Missing object storage access keys in state; cannot auto-empty bucket '$bucket_name'." >&2
    fi
  fi

  if [[ "$created_by_script" == "true" && -n "$cred_group_id" && -n "$cred_key_id" ]]; then
    set +e
    timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials delete "$cred_key_id" \
      --credentials-group-id "$cred_group_id" \
      --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none >/dev/null
    set -e
  fi

  if [[ "$group_created" == "true" && -n "$cred_group_id" ]]; then
    set +e
    timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials-group delete "$cred_group_id" \
      --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none >/dev/null
    set -e
  fi

  if [[ "$bucket_created" == "true" && -n "$bucket_name" ]]; then
    set +e
    timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage bucket delete "$bucket_name" \
      --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none >/dev/null
    set -e
  fi

  # Legacy cleanup (pre-state.json / manual runs): if a well-known bucket/group exists,
  # wipe it too. This is intentionally narrow to avoid deleting unrelated data.
  legacy_bucket_name="bucketmapster"
  legacy_group_name="mapsterobjectstoragecredentials"

  set +e
  legacy_buckets_json=$(timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage bucket list \
    --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --output-format json 2>/dev/null)
  legacy_groups_json=$(timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials-group list \
    --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --output-format json 2>/dev/null)
  set -e

  legacy_bucket_exists=$(python3 - "$legacy_buckets_json" "$legacy_bucket_name" <<'PY'
import json,sys
doc=json.loads(sys.argv[1]) if sys.argv[1] else []
name=sys.argv[2]
print('true' if any(isinstance(b,dict) and b.get('name')==name for b in doc) else 'false')
PY
)

  legacy_group_id=$(python3 - "$legacy_groups_json" "$legacy_group_name" <<'PY'
import json,sys
doc=json.loads(sys.argv[1]) if sys.argv[1] else []
name=sys.argv[2]
for g in doc:
  if isinstance(g,dict) and (g.get('displayName')==name or g.get('name')==name):
    print(g.get('credentialsGroupId') or '')
    break
PY
)

  if [[ "$legacy_bucket_exists" == "true" && -n "$legacy_group_id" ]]; then
    echo "Legacy cleanup: emptying + deleting bucket '$legacy_bucket_name' and credentials group '$legacy_group_name'..." >&2

    # Create a temporary credential (secrets shown once). Do NOT echo JSON.
    tmp_create_json=$(timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials create \
      --credentials-group-id "$legacy_group_id" \
      --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format json)

    access_key_id=$(json_find_first_string "$tmp_create_json" accessKeyId access_key_id accessKey access_key 2>/dev/null || true)
    secret_access_key=$(json_find_first_string "$tmp_create_json" secretAccessKey secret_access_key secretKey secret_key 2>/dev/null || true)
    tmp_key_id=$(json_find_first_string "$tmp_create_json" keyId key_id id 2>/dev/null || true)

    if [[ -n "$access_key_id" && -n "$secret_access_key" ]]; then
      endpoint="https://object.storage.${STACKIT_REGION}.onstackit.cloud"
      region_name="$STACKIT_REGION"
      echo "Emptying legacy bucket via S3 API (best effort)..." >&2
      py_boto3=$(python_with_module boto3)
      set +e
      "$py_boto3" - "$endpoint" "$region_name" "$access_key_id" "$secret_access_key" "$legacy_bucket_name" <<'PY'
import sys
import boto3

endpoint, region, access_key, secret_key, bucket = sys.argv[1:]
s3 = boto3.client(
    "s3",
    endpoint_url=endpoint,
    region_name=region,
    aws_access_key_id=access_key,
    aws_secret_access_key=secret_key,
)

deleted = 0
token = None
while True:
    kwargs = {"Bucket": bucket, "MaxKeys": 1000}
    if token:
        kwargs["ContinuationToken"] = token
    resp = s3.list_objects_v2(**kwargs)
    contents = resp.get("Contents") or []
    if not contents:
        break
    objs = [{"Key": o["Key"]} for o in contents if "Key" in o]
    s3.delete_objects(Bucket=bucket, Delete={"Objects": objs, "Quiet": True})
    deleted += len(objs)
    if resp.get("IsTruncated"):
        token = resp.get("NextContinuationToken")
        continue
    break

print(f"Deleted {deleted} object(s)", file=sys.stderr)
PY
      set -e
    else
      echo "WARN: Could not create temporary credentials to empty legacy bucket; skipping legacy bucket deletion." >&2
    fi

    set +e
    timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage bucket delete "$legacy_bucket_name" \
      --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none >/dev/null
    if [[ -n "$tmp_key_id" ]]; then
      timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials delete "$tmp_key_id" \
        --credentials-group-id "$legacy_group_id" \
        --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none >/dev/null
    fi
    del_group_out=$(timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials-group delete "$legacy_group_id" \
      --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none 2>&1)
    del_group_rc=$?
    if [[ "$del_group_rc" -ne 0 ]]; then
      if echo "$del_group_out" | grep -qi "active_access_keys"; then
        echo "Credentials group still has active keys; deleting remaining credentials and retrying..." >&2

        creds_json=$(timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials list \
          --credentials-group-id "$legacy_group_id" \
          --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --output-format json 2>/dev/null || true)

        python3 - "$creds_json" <<'PY' | while read -r kid; do
import json,sys
raw=sys.argv[1]
if not raw.strip():
  sys.exit(0)
doc=json.loads(raw)
for it in doc:
  if isinstance(it,dict) and it.get('keyId'):
    print(it['keyId'])
PY
          [[ -n "$kid" ]] || continue
          timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials delete "$kid" \
            --credentials-group-id "$legacy_group_id" \
            --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none >/dev/null
        done

        timeout "${STACKIT_CLI_TIMEOUT_SECONDS}s" stackit object-storage credentials-group delete "$legacy_group_id" \
          --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --assume-yes --output-format none >/dev/null
      else
        echo "$del_group_out" >&2
      fi
    fi
    set -e
  fi
fi

echo "OK" >&2

if [[ "$db_deleted" == "true" ]]; then
  # If we've torn everything down successfully, remove the local state file.
  rm -f "$STATE_FILE"
fi

if [[ "$STACKIT_DELETE_SKE_CLUSTER" == "true" && -n "$STACKIT_SKE_CLUSTER_NAME" ]]; then
  echo "Deleting SKE cluster '$STACKIT_SKE_CLUSTER_NAME' (requested)..." >&2
  "$SCRIPT_DIR/cluster_down.sh"
fi
