#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib.sh"

require_cmd stackit
require_cmd kubectl
require_cmd python3

# Older releases call the deprecated database API and print different JSON.
stackit_version=$(stackit --version 2>/dev/null | awk '/^Version:/{print $2}')
if [[ "$(printf '%s\n' 0.80.0 "$stackit_version" | sort -V | head -n1)" != "0.80.0" ]]; then
  echo "ERROR: STACKIT CLI 0.80.0 or newer is required (found: ${stackit_version:-unknown})." >&2
  exit 2
fi

require_env STACKIT_PROJECT_ID
require_env STACKIT_REGION

# Optional: provision an SKE cluster (and kubeconfig) as part of "everything".
# Defaults are conservative; node machine type is capped at 4 vCPU / 16GB RAM.
STACKIT_CREATE_SKE_CLUSTER="${STACKIT_CREATE_SKE_CLUSTER:-false}"
STACKIT_SKE_CLUSTER_NAME="${STACKIT_SKE_CLUSTER_NAME:-}"
STACKIT_SKE_KUBECONFIG_LOGIN="${STACKIT_SKE_KUBECONFIG_LOGIN:-true}"

# Optional: build + push images to the registry before deploying.
# This does NOT create registry projects or robot credentials (STACKIT CLI does not expose those today).
STACKIT_BUILD_AND_PUSH_IMAGES="${STACKIT_BUILD_AND_PUSH_IMAGES:-true}"

# Database deployment mode:
# - managed: use STACKIT PostgresFlex (external managed PostgreSQL)
# - incluster: run PostGIS inside Kubernetes (StatefulSet + PVC)
STACKIT_DB_MODE="${STACKIT_DB_MODE:-managed}"

# Kustomize overlay to apply. If not explicitly set, choose based on DB mode.
STACKIT_OVERLAY_PATH="${STACKIT_OVERLAY_PATH:-}"
if [[ -z "$STACKIT_OVERLAY_PATH" ]]; then
  case "${STACKIT_DB_MODE,,}" in
    incluster)
      STACKIT_OVERLAY_PATH="$SCRIPT_DIR/../../k8s/overlays/stackit"
      ;;
    managed)
      STACKIT_OVERLAY_PATH="$SCRIPT_DIR/../../k8s/overlays/stackit-managed-postgres"
      ;;
    *)
      echo "ERROR: Unsupported STACKIT_DB_MODE='$STACKIT_DB_MODE' (expected: managed|incluster)." >&2
      exit 2
      ;;
  esac
fi

STACKIT_PG_NAME="${STACKIT_PG_NAME:-mapster-db}"
STACKIT_PG_CPU="${STACKIT_PG_CPU:-2}"
STACKIT_PG_RAM="${STACKIT_PG_RAM:-4}"
STACKIT_PG_STORAGE_SIZE="${STACKIT_PG_STORAGE_SIZE:-20}"
STACKIT_PG_STORAGE_CLASS="${STACKIT_PG_STORAGE_CLASS:-premium-perf2-stackit}"
STACKIT_PG_VERSION="${STACKIT_PG_VERSION:-16}"
# Replica (three nodes) or Single.
STACKIT_PG_NODE_TYPE="${STACKIT_PG_NODE_TYPE:-Replica}"
STACKIT_PG_RETENTION_DAYS="${STACKIT_PG_RETENTION_DAYS:-32}"
STACKIT_PG_BACKUP_SCHEDULE="${STACKIT_PG_BACKUP_SCHEDULE:-0 0 * * *}"

STACKIT_PG_ACL_CIDRS="${STACKIT_PG_ACL_CIDRS:-}"
MAPSTER_DB_USER="${MAPSTER_DB_USER:-mapster}"
MAPSTER_DB_NAME="${MAPSTER_DB_NAME:-mapster}"

# PostgresFlex user role. "createdb" is needed for clean-slate DB creation.
STACKIT_PG_USER_ROLE="${STACKIT_PG_USER_ROLE:-createdb}"

# Optional: bootstrap the database (create DB + extensions) so the import job can create tables.
STACKIT_PG_BOOTSTRAP_DB="${STACKIT_PG_BOOTSTRAP_DB:-true}"
STACKIT_PG_BOOTSTRAP_POSTGIS="${STACKIT_PG_BOOTSTRAP_POSTGIS:-true}"
# If true, fail fast when PostGIS cannot be enabled.
# Mapster requires PostGIS functions/types (MVT tiles, overlays, spatial indexing).
STACKIT_PG_REQUIRE_POSTGIS="${STACKIT_PG_REQUIRE_POSTGIS:-true}"
STACKIT_PG_BOOTSTRAP_IMAGE="${STACKIT_PG_BOOTSTRAP_IMAGE:-postgis/postgis:17-3.5}"

# Optional: provision STACKIT Object Storage (bucket + credentials) and create
# the Kubernetes secret used by the import job.
STACKIT_OBJECT_STORAGE_PROVISION="${STACKIT_OBJECT_STORAGE_PROVISION:-true}"
STACKIT_OBJECT_STORAGE_BUCKET_NAME="${STACKIT_OBJECT_STORAGE_BUCKET_NAME:-}"
STACKIT_OBJECT_STORAGE_CREDENTIALS_GROUP_NAME="${STACKIT_OBJECT_STORAGE_CREDENTIALS_GROUP_NAME:-}"

# Upload GPKG to object storage (recommended for clean-slate runs).
STACKIT_OBJECT_STORAGE_UPLOAD_GPKG="${STACKIT_OBJECT_STORAGE_UPLOAD_GPKG:-true}"
GPKG_LOCAL_PATH="${GPKG_LOCAL_PATH:-$SCRIPT_DIR/../../postgis/geodata/gadm_410-levels.gpkg}"
S3_KEY_DEFAULT="${S3_KEY_DEFAULT:-gadm_410-levels.gpkg}"

KUBE_NAMESPACE="${KUBE_NAMESPACE:-mapster}"
KUBE_DB_SECRET_NAME="${KUBE_DB_SECRET_NAME:-db-secret}"

KUBE_REGISTRY_SECRET_NAME="${KUBE_REGISTRY_SECRET_NAME:-regcred}"
KUBE_OBJECT_STORAGE_SECRET_NAME="${KUBE_OBJECT_STORAGE_SECRET_NAME:-object-storage-secret}"

# Ingress controller provisioning (to make the UI reachable without manual steps).
STACKIT_INSTALL_INGRESS_NGINX="${STACKIT_INSTALL_INGRESS_NGINX:-true}"
# The last releases; the project is archived, so plan a replacement.
STACKIT_INGRESS_NGINX_VERSION="${STACKIT_INGRESS_NGINX_VERSION:-v1.15.1}"
STACKIT_INGRESS_NGINX_MANIFEST_URL="${STACKIT_INGRESS_NGINX_MANIFEST_URL:-https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-${STACKIT_INGRESS_NGINX_VERSION}/deploy/static/provider/cloud/deploy.yaml}"
INGRESS_NGINX_NAMESPACE="${INGRESS_NGINX_NAMESPACE:-ingress-nginx}"
INGRESS_NGINX_SERVICE_NAME="${INGRESS_NGINX_SERVICE_NAME:-ingress-nginx-controller}"

# If set, the Ingress host will be set to this value.
# If empty, we remove the host to make the Ingress catch-all (reachable via LB address directly).
# If set, the site is served over HTTPS under this name (see https.sh); otherwise on the bare address.
# Host, aliases and reserved IP are remembered in state.json.
MAPSTER_INGRESS_HOST="${MAPSTER_INGRESS_HOST:-$(state_get ingressHost 2>/dev/null || true)}"
MAPSTER_INGRESS_ALIASES="${MAPSTER_INGRESS_ALIASES:-$(state_get ingressAliases 2>/dev/null || true)}"
MAPSTER_TLS_ISSUER="${MAPSTER_TLS_ISSUER:-letsencrypt-prod}"
STACKIT_INGRESS_IP="${STACKIT_INGRESS_IP:-$(state_get ingressIp 2>/dev/null || true)}"
if [[ -n "$STACKIT_INGRESS_IP" ]]; then state_write ingressIp '"'"$STACKIT_INGRESS_IP"'"'; fi

if [[ "$STACKIT_BUILD_AND_PUSH_IMAGES" == "true" ]]; then
  require_cmd docker
  require_cmd awk

  # Allow credentials to be supplied once and then reused from state.json.
  registry_server="${REGISTRY_SERVER:-}"
  registry_username="${REGISTRY_USERNAME:-}"
  registry_password="${REGISTRY_PASSWORD:-}"
  if [[ -z "$registry_server" ]]; then registry_server=$(state_get registryServer 2>/dev/null || true); fi
  if [[ -z "$registry_username" ]]; then registry_username=$(state_get registryUsername 2>/dev/null || true); fi
  if [[ -z "$registry_password" ]]; then registry_password=$(state_get registryPassword 2>/dev/null || true); fi
  if [[ -z "$registry_server" || -z "$registry_username" || -z "$registry_password" ]]; then
    echo "STACKIT_BUILD_AND_PUSH_IMAGES=true requires REGISTRY_SERVER/REGISTRY_USERNAME/REGISTRY_PASSWORD (or existing values in state.json)." >&2
    echo "To deploy the images already in the registry, set STACKIT_BUILD_AND_PUSH_IMAGES=false." >&2
    exit 2
  fi

  state_write registryServer '"'"$registry_server"'"'
  state_write registryUsername '"'"$registry_username"'"'
  state_write registryPassword '"'"$registry_password"'"'

  echo "Logging into container registry: $registry_server" >&2
  # Avoid printing credentials.
  printf '%s' "$registry_password" | docker login "$registry_server" --username "$registry_username" --password-stdin >/dev/null

  echo "Building images (docker compose)..." >&2
  (cd "$SCRIPT_DIR/../.." && docker compose build api web import)

  echo "Tagging + pushing images to match overlay: $STACKIT_OVERLAY_PATH" >&2
  images_json=$(python3 - "$STACKIT_OVERLAY_PATH/kustomization.yaml" <<'PY'
import json
import re
import sys

path = sys.argv[1]
lines = open(path, 'r', encoding='utf-8').read().splitlines()
images = []
cur = None
for line in lines:
    m = re.match(r"^\s*-\s*name:\s*(\S+)\s*$", line)
    if m:
        cur = {'name': m.group(1)}
        images.append(cur)
        continue
    if cur is None:
        continue
    m = re.match(r"^\s*newName:\s*(\S+)\s*$", line)
    if m:
        cur['newName'] = m.group(1)
        continue
    m = re.match(r"^\s*newTag:\s*(\S+)\s*$", line)
    if m:
        cur['newTag'] = m.group(1)
        continue

print(json.dumps(images))
PY
)

  python3 - "$images_json" <<'PY' | while read -r local_img remote_img; do
import json, sys
imgs = json.loads(sys.argv[1])
for it in imgs:
    name = it.get('name')
    new_name = it.get('newName')
    new_tag = it.get('newTag')
    if not name or not new_name or not new_tag:
        continue
    print(f"{name}:latest {new_name}:{new_tag}")
PY
    echo "  push $remote_img" >&2
    docker tag "$local_img" "$remote_img"
    docker push "$remote_img"
  done
fi

echo "==> Step 1: Ensure Kubernetes access" >&2
echo "    - Ensure SKE cluster + kubeconfig (optional)" >&2
echo "    - Ensure ingress controller + external LoadBalancer (optional)" >&2
echo "" >&2

if [[ "$STACKIT_CREATE_SKE_CLUSTER" != "true" && -z "$STACKIT_SKE_CLUSTER_NAME" ]]; then
  # If the user didn't request cluster provisioning, at least verify kubectl connectivity.
  set +e
  kubectl cluster-info >/dev/null 2>&1
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    echo "kubectl is not connected to a cluster, and STACKIT_CREATE_SKE_CLUSTER is not enabled." >&2
    echo "For a full from-scratch run, set: STACKIT_CREATE_SKE_CLUSTER=true" >&2
    exit 2
  fi
fi

# Avoid kubectl defaulting to localhost:8080 (missing/empty kubeconfig).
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

if [[ "$STACKIT_CREATE_SKE_CLUSTER" == "true" || -n "$STACKIT_SKE_CLUSTER_NAME" ]]; then
  echo "==> Step 1a: Ensuring SKE cluster + kubeconfig..." >&2
  "$SCRIPT_DIR/cluster_up.sh"
  # cluster_up.sh writes kubeconfig to a known path; set it here because child env exports
  # cannot affect this script.
  if [[ -z "${KUBECONFIG:-}" ]]; then
    suffix=""
    if [[ "$STACKIT_SKE_KUBECONFIG_LOGIN" == "true" ]]; then
      suffix=".login"
    fi
    export KUBECONFIG="$SCRIPT_DIR/kubeconfig.${STACKIT_SKE_CLUSTER_NAME}${suffix}"
  fi
fi

if [[ "$STACKIT_INSTALL_INGRESS_NGINX" == "true" ]]; then
  echo "==> Step 1b: Ensuring ingress-nginx controller + LoadBalancer..." >&2
  if [[ -z "$STACKIT_INGRESS_IP" ]]; then
    kubectl apply -f "$STACKIT_INGRESS_NGINX_MANIFEST_URL" >/dev/null
  else
    # The reserved IP must be on the Service from the start, or a rebuilt cluster gets a new one.
    ingress_dir=$(mktemp -d)
    curl -fsSL "$STACKIT_INGRESS_NGINX_MANIFEST_URL" -o "$ingress_dir/ingress-nginx.yaml"
    cat > "$ingress_dir/kustomization.yaml" <<EOF
resources:
  - ingress-nginx.yaml
patches:
  - patch: |-
      apiVersion: v1
      kind: Service
      metadata:
        name: ingress-nginx-controller
        namespace: ingress-nginx
        annotations:
          lb.stackit.cloud/external-address: "$STACKIT_INGRESS_IP"
EOF
    kubectl apply -k "$ingress_dir" >/dev/null
    rm -rf "$ingress_dir"
  fi

  # Wait for controller deployment.
  kubectl -n "$INGRESS_NGINX_NAMESPACE" rollout status deployment/ingress-nginx-controller --timeout=10m

  # Wait for LoadBalancer address.
  STACKIT_INGRESS_NGINX_LB_WAIT_TIMEOUT_SECONDS="${STACKIT_INGRESS_NGINX_LB_WAIT_TIMEOUT_SECONDS:-900}"
  STACKIT_INGRESS_NGINX_LB_WAIT_RETRY_SECONDS="${STACKIT_INGRESS_NGINX_LB_WAIT_RETRY_SECONDS:-5}"
  elapsed=0
  while true; do
    ip=$(kubectl -n "$INGRESS_NGINX_NAMESPACE" get svc "$INGRESS_NGINX_SERVICE_NAME" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
    hostname=$(kubectl -n "$INGRESS_NGINX_NAMESPACE" get svc "$INGRESS_NGINX_SERVICE_NAME" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
    if [[ -n "$ip" || -n "$hostname" ]]; then
      echo "Ingress LoadBalancer ready: ${ip:-$hostname}" >&2
      break
    fi
    if (( elapsed >= STACKIT_INGRESS_NGINX_LB_WAIT_TIMEOUT_SECONDS )); then
      echo "WARN: Timed out waiting for ingress-nginx LoadBalancer address (waited ${elapsed}s)." >&2
      echo "The UI may still be reachable via port-forward, or the LB may appear shortly." >&2
      break
    fi
    sleep "$STACKIT_INGRESS_NGINX_LB_WAIT_RETRY_SECONDS"
    elapsed=$(( elapsed + STACKIT_INGRESS_NGINX_LB_WAIT_RETRY_SECONDS ))
  done
fi

echo "" >&2
if [[ "${STACKIT_DB_MODE,,}" == "managed" ]]; then
  echo "==> Step 2: Provision managed Postgres (PostgresFlex)" >&2
  echo "    - Create instance (if needed)" >&2
  echo "    - Create user (captures password once)" >&2
  echo "    - Create database + enable PostGIS (bootstrap; required by default)" >&2
  echo "" >&2
else
  echo "==> Step 2: Skipping PostgresFlex provisioning (STACKIT_DB_MODE=$STACKIT_DB_MODE)" >&2
  echo "    - Using in-cluster PostGIS from overlay: $STACKIT_OVERLAY_PATH" >&2
  echo "" >&2
fi

if [[ "${STACKIT_DB_MODE,,}" == "managed" ]]; then
if instance_id=$(state_get postgresInstanceId 2>/dev/null); then
  echo "Using existing instance from state: $instance_id" >&2
else
  if [[ -z "$STACKIT_PG_ACL_CIDRS" && -n "$STACKIT_SKE_CLUSTER_NAME" ]]; then
    # Addresses the cluster's nodes use for outbound traffic.
    cluster_json=$(stackit_json ske cluster describe "$STACKIT_SKE_CLUSTER_NAME" 2>/dev/null || true)
    STACKIT_PG_ACL_CIDRS=$(python3 -c 'import json,sys; print(",".join(json.load(sys.stdin)["status"]["egressAddressRanges"]))' <<<"$cluster_json" 2>/dev/null || true)
  fi
  if [[ -z "$STACKIT_PG_ACL_CIDRS" ]]; then
    echo "ERROR: set STACKIT_PG_ACL_CIDRS to your cluster's egress CIDR(s); the database is not opened to all addresses by default." >&2
    exit 2
  fi

  # Convert comma-separated CIDRs to repeated --acl flags
  acl_args=()
  IFS=',' read -r -a cidrs <<<"$STACKIT_PG_ACL_CIDRS"
  for c in "${cidrs[@]}"; do
    c_trimmed="${c//[[:space:]]/}"
    [[ -n "$c_trimmed" ]] || continue
    acl_args+=("--acl" "$c_trimmed")
  done

  flavors_json=$(stackit_json postgresflex flavor list)
  flavor_id=$(python3 - "$flavors_json" "$STACKIT_PG_CPU" "$STACKIT_PG_RAM" "$STACKIT_PG_NODE_TYPE" <<'PY'
import json, sys
flavors, cpu, ram, node_type = json.loads(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]), sys.argv[4].lower()
print(next((f['id'] for f in flavors
            if f['cpu'] == cpu and f['memory'] == ram and f['nodeType'].lower() == node_type), ''))
PY
)
  if [[ -z "$flavor_id" ]]; then
    echo "ERROR: no PostgresFlex flavor with $STACKIT_PG_CPU CPU, $STACKIT_PG_RAM GB RAM, type $STACKIT_PG_NODE_TYPE (see: stackit postgresflex flavor list)." >&2
    exit 2
  fi

  create_json=$(stackit_json postgresflex instance create \
    --name "$STACKIT_PG_NAME" \
    --flavor-id "$flavor_id" \
    --version "$STACKIT_PG_VERSION" \
    --retention-days "$STACKIT_PG_RETENTION_DAYS" \
    --backup-schedule "$STACKIT_PG_BACKUP_SCHEDULE" \
    --storage-size "$STACKIT_PG_STORAGE_SIZE" \
    --storage-class "$STACKIT_PG_STORAGE_CLASS" \
    "${acl_args[@]}")

  instance_id=$(json_find_first_string "$create_json" id instanceId instance_id)
  state_write createdAt '"'"$(date -Is)"'"'
  state_write projectId '"'"$STACKIT_PROJECT_ID"'"'
  state_write region '"'"$STACKIT_REGION"'"'
  state_write postgresInstanceId '"'"$instance_id"'"'
  state_write postgresInstanceCreateResponse "$create_json"
fi

echo "Waiting for PostgresFlex instance to become available..." >&2
STACKIT_PG_WAIT_TIMEOUT_SECONDS="${STACKIT_PG_WAIT_TIMEOUT_SECONDS:-1800}"
STACKIT_PG_WAIT_RETRY_SECONDS="${STACKIT_PG_WAIT_RETRY_SECONDS:-20}"
elapsed=0
while true; do
  set +e
  describe_json=$(stackit_json postgresflex instance describe "$instance_id" 2>/dev/null)
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    if (( elapsed >= STACKIT_PG_WAIT_TIMEOUT_SECONDS )); then
      echo "Timed out waiting for PostgresFlex instance describe to succeed (waited ${elapsed}s)." >&2
      exit 1
    fi
    sleep "$STACKIT_PG_WAIT_RETRY_SECONDS"
    elapsed=$(( elapsed + STACKIT_PG_WAIT_RETRY_SECONDS ))
    continue
  fi

  status=$(python3 - "$describe_json" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
print(doc.get('state') or '')
PY
)

  # API v3 states: PENDING, PROGRESSING, READY, FAILURE, UNKNOWN, TERMINATING.
  case "${status,,}" in
    ready)
      break
      ;;
    failure)
      echo "ERROR: PostgresFlex instance $instance_id reports FAILURE." >&2
      exit 1
      ;;
    "")
      ;;
    *)
      echo "  status=$status (waiting...)" >&2
      ;;
  esac

  if (( elapsed >= STACKIT_PG_WAIT_TIMEOUT_SECONDS )); then
    echo "Timed out waiting for PostgresFlex instance to become available (last status: $status)." >&2
    exit 1
  fi
  sleep "$STACKIT_PG_WAIT_RETRY_SECONDS"
  elapsed=$(( elapsed + STACKIT_PG_WAIT_RETRY_SECONDS ))
done

echo "==> Step 2b: Creating PostgresFlex user (captures password once)..." >&2
if user_id=$(state_get postgresUserId 2>/dev/null); then
  echo "Using existing user from state: $user_id" >&2

  # If the user already exists, ensure its role matches what this script needs.
  # Clean-slate runs need CREATEDB so we can create MAPSTER_DB_NAME.
  if [[ "$STACKIT_PG_USER_ROLE" == "createdb" ]]; then
    user_desc_json=$(stackit_json postgresflex user describe "$user_id" --instance-id "$instance_id")
    has_createdb=$(python3 - "$user_desc_json" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
roles = doc.get('roles') or []
print('true' if any(str(r).lower() == 'createdb' for r in roles) else 'false')
PY
)
    if [[ "$has_createdb" != "true" ]]; then
      echo "Updating PostgresFlex user roles to include createdb..." >&2
      stackit_cmd postgresflex user update "$user_id" --instance-id "$instance_id" --role login --role createdb --assume-yes >/dev/null
    fi
  fi
else
  # User creation can still fail transiently right after the instance becomes reachable.
  elapsed=0
  while true; do
    set +e
    tmp_err=$(mktemp)
    user_json=$(stackit_json postgresflex user create --instance-id "$instance_id" --username "$MAPSTER_DB_USER" --role "$STACKIT_PG_USER_ROLE" 2>"$tmp_err")
    rc=$?
    err=$(cat "$tmp_err" 2>/dev/null || true)
    rm -f "$tmp_err"
    set -e
    if [[ "$rc" -eq 0 ]]; then
      break
    fi
    if echo "$err" | grep -qi "instance not available yet"; then
      if (( elapsed >= STACKIT_PG_WAIT_TIMEOUT_SECONDS )); then
        echo "$err" >&2
        echo "Timed out waiting to create PostgresFlex user (waited ${elapsed}s)." >&2
        exit 1
      fi
      sleep "$STACKIT_PG_WAIT_RETRY_SECONDS"
      elapsed=$(( elapsed + STACKIT_PG_WAIT_RETRY_SECONDS ))
      continue
    fi
    echo "$err" >&2
    exit 1
  done
  # Saved first: the password cannot be retrieved again.
  state_write postgresUserCreateResponse "$user_json"
  user_id=$(json_find_first_string "$user_json" id userId user_id)
  state_write postgresUserId '"'"$user_id"'"'
fi

echo "" >&2
echo "==> Step 2c: Resolving DB endpoint" >&2
echo "" >&2

describe_json=$(stackit_json postgresflex instance describe "$instance_id")
state_write postgresInstanceDescribeResponse "$describe_json"

# Best-effort: Stackit output structure can change; try several key names.
host=""
if host=$(json_find_first_string "$describe_json" host hostname endpoint fqdn address 2>/dev/null); then
  :
fi
port="5432"
if port_tmp=$(json_find_first_string "$describe_json" port 2>/dev/null); then
  port="$port_tmp"
fi

# Some PostgresFlex instance describe responses don't include the public endpoint.
# If so, fall back to the stored user credential response (create/reset-password output)
# which does include host/port.
if [[ -z "$host" ]]; then
  user_create_json_fallback=$(state_get postgresUserCreateResponse 2>/dev/null || true)
  if [[ -n "$user_create_json_fallback" ]]; then
    if host_tmp=$(json_find_first_string "$user_create_json_fallback" host hostname endpoint fqdn address 2>/dev/null); then
      host="$host_tmp"
    fi
    if port_tmp=$(json_find_first_string "$user_create_json_fallback" port 2>/dev/null); then
      port="$port_tmp"
    fi
  fi
fi

# Manual override in case the JSON structure changes or requires a nested lookup.
host="${STACKIT_PG_HOST:-$host}"
port="${STACKIT_PG_PORT:-$port}"

if [[ -z "$host" ]]; then
  echo "Could not auto-detect Postgres endpoint from 'instance describe' output." >&2
  echo "Please set STACKIT_PG_HOST (and optionally STACKIT_PG_PORT) and re-run." >&2
  exit 2
fi

db_name="$MAPSTER_DB_NAME"
jdbc_url="jdbc:postgresql://$host:$port/$db_name"

state_write postgresHost '"'"$host"'"'
state_write postgresPort '"'"$port"'"'
state_write postgresDbName '"'"$db_name"'"'

# Extract password from user create response (password is only visible on creation).
user_create_json=$(state_get postgresUserCreateResponse 2>/dev/null || echo "")
password=""
if password=$(json_find_first_string "$user_create_json" password 2>/dev/null); then
  :
fi
if [[ -z "$password" ]]; then
  echo "Could not extract DB password from user create response in state." >&2
  echo "If the user already existed and you lost the password, run reset-password and update the k8s secret." >&2
  exit 2
fi

fi # STACKIT_DB_MODE==managed

kubectl get ns "$KUBE_NAMESPACE" >/dev/null 2>&1 || kubectl create ns "$KUBE_NAMESPACE"

echo "==> Step 3: Ensure Kubernetes secrets" >&2
echo "    - Image pull secret ($KUBE_REGISTRY_SECRET_NAME)" >&2
echo "    - Object storage secret ($KUBE_OBJECT_STORAGE_SECRET_NAME)" >&2
if [[ "${STACKIT_DB_MODE,,}" == "managed" ]]; then
  echo "    - Database secret ($KUBE_DB_SECRET_NAME)" >&2
fi
echo "" >&2

# Ensure supporting secrets exist (image pull + GPKG download).
if ! kubectl -n "$KUBE_NAMESPACE" get secret "$KUBE_REGISTRY_SECRET_NAME" >/dev/null 2>&1; then
  registry_server="${REGISTRY_SERVER:-}"
  registry_username="${REGISTRY_USERNAME:-}"
  registry_password="${REGISTRY_PASSWORD:-}"

  # Allow reuse of previously supplied credentials (e.g., when STACKIT_BUILD_AND_PUSH_IMAGES ran).
  if [[ -z "$registry_server" ]]; then registry_server=$(state_get registryServer 2>/dev/null || true); fi
  if [[ -z "$registry_username" ]]; then registry_username=$(state_get registryUsername 2>/dev/null || true); fi
  if [[ -z "$registry_password" ]]; then registry_password=$(state_get registryPassword 2>/dev/null || true); fi

  # Default registry server (can be overridden via env var).
  if [[ -z "$registry_server" ]]; then
    registry_server="registry.onstackit.cloud"
  fi

  if [[ -n "$registry_username" && -n "$registry_password" ]]; then
    kubectl -n "$KUBE_NAMESPACE" create secret docker-registry "$KUBE_REGISTRY_SECRET_NAME" \
      --docker-server="$registry_server" \
      --docker-username="$registry_username" \
      --docker-password="$registry_password"
  else
    # Best-effort: try to create a dockerconfigjson secret from an existing Docker login.
    docker_cfg_json="${DOCKER_CONFIG_JSON:-$HOME/.docker/config.json}"
    if command -v docker >/dev/null 2>&1 && [[ -f "$docker_cfg_json" ]]; then
      tmp_dockerconfig=$(mktemp)
      set +e
      python3 - "$registry_server" "$docker_cfg_json" >"$tmp_dockerconfig" <<'PY'
import base64
import json
import sys

registry = sys.argv[1]
cfg_path = sys.argv[2]

try:
    cfg = json.loads(open(cfg_path, 'r', encoding='utf-8').read())
except Exception:
    sys.exit(2)

auths = cfg.get('auths') or {}

def normalize(key: str) -> str:
    if key.startswith('https://'):
        return key[len('https://'):]
    if key.startswith('http://'):
        return key[len('http://'):]
    return key

match = None
for k, v in auths.items():
    if normalize(k).rstrip('/') == registry.rstrip('/') or normalize(k).split('/')[0] == registry.rstrip('/'):
        match = v
        break

if not isinstance(match, dict):
    sys.exit(3)

out = {'auths': {registry: {}}}
dst = out['auths'][registry]

if 'auth' in match and match['auth']:
    dst['auth'] = match['auth']
elif match.get('username') and match.get('password'):
    raw = f"{match['username']}:{match['password']}".encode('utf-8')
    dst['auth'] = base64.b64encode(raw).decode('ascii')
elif match.get('identitytoken'):
    dst['identitytoken'] = match['identitytoken']
else:
    sys.exit(4)

print(json.dumps(out))
PY
      rc=$?
      set -e

      if [[ "$rc" -eq 0 ]]; then
        kubectl -n "$KUBE_NAMESPACE" create secret generic "$KUBE_REGISTRY_SECRET_NAME" \
          --type=kubernetes.io/dockerconfigjson \
          --from-file=.dockerconfigjson="$tmp_dockerconfig"
      else
        rm -f "$tmp_dockerconfig" || true
        echo "Missing image pull secret '$KUBE_REGISTRY_SECRET_NAME' in namespace '$KUBE_NAMESPACE'." >&2
        echo "Could not derive Docker credentials from $docker_cfg_json." >&2
        echo "Either create the secret manually, or export these env vars and re-run:" >&2
        echo "  REGISTRY_SERVER=$registry_server REGISTRY_USERNAME=... REGISTRY_PASSWORD=..." >&2
        exit 2
      fi
      rm -f "$tmp_dockerconfig" || true
    else
      echo "Missing image pull secret '$KUBE_REGISTRY_SECRET_NAME' in namespace '$KUBE_NAMESPACE'." >&2
      echo "Either create the secret manually, or export these env vars and re-run:" >&2
      echo "  REGISTRY_SERVER=$registry_server REGISTRY_USERNAME=... REGISTRY_PASSWORD=..." >&2
      echo "Alternatively, ensure you are logged in locally (so $docker_cfg_json contains an auth entry for $registry_server)." >&2
      exit 2
    fi
  fi
fi

if ! kubectl -n "$KUBE_NAMESPACE" get secret "$KUBE_OBJECT_STORAGE_SECRET_NAME" >/dev/null 2>&1; then
  if [[ "$STACKIT_OBJECT_STORAGE_PROVISION" == "true" ]]; then
    echo "==> Step 4: Provision object storage (S3-compatible)" >&2
    echo "    - Create bucket + credentials" >&2
    echo "    - Upload local geodata file (GPKG)" >&2
    echo "" >&2
    echo "Ensuring STACKIT Object Storage bucket + credentials (for '$KUBE_OBJECT_STORAGE_SECRET_NAME')..." >&2

    # Enable Object Storage for the project (idempotent).
    stackit_json object-storage enable >/dev/null || true

    # Bucket: do NOT assume any existing resources. We create a fresh bucket name by default.
    # Reruns are idempotent because the name is stored in state.json.
    bucket_name=""
    bucket_created="false"
    bucket_state=""
    bucket_created_state=""
    if bucket_state=$(state_get objectStorageBucketName 2>/dev/null); then
      bucket_created_state=$(state_get objectStorageBucketCreated 2>/dev/null || true)
    fi

    if [[ -n "$bucket_state" && "$bucket_created_state" == "true" ]]; then
      bucket_name="$bucket_state"
    else
      if [[ -n "${S3_BUCKET:-}" ]]; then
        bucket_name="$S3_BUCKET"
      elif [[ -n "$STACKIT_OBJECT_STORAGE_BUCKET_NAME" ]]; then
        bucket_name="$STACKIT_OBJECT_STORAGE_BUCKET_NAME"
      else
        bucket_name="mapster-$(now_utc_compact)-$(rand_hex)"
      fi

      buckets_json=$(stackit_json object-storage bucket list)
      bucket_exists=$(python3 - "$buckets_json" "$bucket_name" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
name = sys.argv[2]
print('true' if any(b.get('name') == name for b in doc if isinstance(b, dict)) else 'false')
PY
)

      if [[ "$bucket_exists" == "true" ]]; then
        # If the user explicitly set the name, don't silently pick another.
        if [[ -n "${S3_BUCKET:-}" || -n "$STACKIT_OBJECT_STORAGE_BUCKET_NAME" ]]; then
          echo "ERROR: Object Storage bucket '$bucket_name' already exists, but this script is configured for clean-slate provisioning." >&2
          echo "Pick a different bucket name (set S3_BUCKET or STACKIT_OBJECT_STORAGE_BUCKET_NAME) or delete the existing bucket." >&2
          exit 2
        fi
        # Otherwise, generate a different name.
        bucket_name="mapster-$(now_utc_compact)-$(rand_hex)"
      fi

      stackit_json object-storage bucket create "$bucket_name" >/dev/null
      bucket_created="true"

      state_write objectStorageBucketName '"'"$bucket_name"'"'
      state_write objectStorageBucketCreated '"'"$bucket_created"'"'
    fi

    # Credentials group: do NOT reuse by name. Create a fresh group name by default.
    cred_group_id=""
    cred_group_name=""
    cred_group_id_state=""
    group_created_state=""
    if cred_group_id_state=$(state_get objectStorageCredentialsGroupId 2>/dev/null); then
      group_created_state=$(state_get objectStorageCredentialsGroupCreated 2>/dev/null || true)
    fi

    if [[ -n "$cred_group_id_state" && "$group_created_state" == "true" ]]; then
      cred_group_id="$cred_group_id_state"
      cred_group_name=$(state_get objectStorageCredentialsGroupName 2>/dev/null || true)
    else
      if [[ -n "$STACKIT_OBJECT_STORAGE_CREDENTIALS_GROUP_NAME" ]]; then
        cred_group_name="$STACKIT_OBJECT_STORAGE_CREDENTIALS_GROUP_NAME"
      else
          ts="$(now_utc_compact)"
          rnd="$(rand_hex)"
          # STACKIT enforces a 32-char max displayName for credentials groups.
          # Keep this comfortably under the limit while still being unique.
          cred_group_name="mapster-os-${ts:2:10}-${rnd:0:4}"
      fi

      # If the user pinned the group name and it exists already, fail fast.
      if [[ -n "$STACKIT_OBJECT_STORAGE_CREDENTIALS_GROUP_NAME" ]]; then
        groups_json=$(stackit_json object-storage credentials-group list)
        existing_id=$(python3 - "$groups_json" "$cred_group_name" <<'PY'
import json, sys
doc = json.loads(sys.argv[1])
name = sys.argv[2]
for g in doc:
    if isinstance(g, dict) and g.get('displayName') == name:
        print(g.get('credentialsGroupId') or '')
        break
PY
)
        if [[ -n "$existing_id" ]]; then
          echo "ERROR: Object Storage credentials group '$cred_group_name' already exists, but this script is configured for clean-slate provisioning." >&2
          echo "Pick a different STACKIT_OBJECT_STORAGE_CREDENTIALS_GROUP_NAME or delete the existing group." >&2
          exit 2
        fi
      fi

      create_group_json=$(stackit_json object-storage credentials-group create --name "$cred_group_name")
      cred_group_id=$(json_find_first_string "$create_group_json" credentialsGroupId credentials_group_id id)

      state_write objectStorageCredentialsGroupId '"'"$cred_group_id"'"'
      state_write objectStorageCredentialsGroupName '"'"$cred_group_name"'"'
      state_write objectStorageCredentialsGroupCreated '"true"'
    fi

    # Credentials: only shown once, so persist them in state.json.
    access_key_id=""
    secret_access_key=""
    cred_key_id=""

    access_key_id=$(state_get objectStorageAccessKeyId 2>/dev/null || true)
    secret_access_key=$(state_get objectStorageSecretAccessKey 2>/dev/null || true)
    cred_key_id=$(state_get objectStorageCredentialsKeyId 2>/dev/null || true)

    if [[ -z "$access_key_id" || -z "$secret_access_key" ]]; then
      # Create a new credential (safe: do NOT echo the JSON because it contains secrets).
      create_cred_json=$(stackit_json object-storage credentials create --credentials-group-id "$cred_group_id")
      state_write objectStorageCredentialsCreateResponse "$create_cred_json"

      set +e
      access_key_id=$(json_find_first_string "$create_cred_json" accessKeyId access_key_id accessKey access_key 2>/dev/null)
      secret_access_key=$(json_find_first_string "$create_cred_json" secretAccessKey secret_access_key secretKey secret_key 2>/dev/null)
      set -e

      if [[ -z "$access_key_id" || -z "$secret_access_key" ]]; then
        echo "ERROR: Could not extract Object Storage access key/secret from STACKIT CLI response." >&2
        echo "The credentials are only shown once, and the CLI output schema may have changed." >&2
        echo "Hint: re-run with STACKIT_OBJECT_STORAGE_PROVISION=false and provide AWS_* / S3_* env vars, or inspect state.json." >&2
        exit 2
      fi
      # Some responses include a key identifier needed for deletion.
      if cred_key_id_tmp=$(json_find_first_string "$create_cred_json" keyId key_id id 2>/dev/null); then
        cred_key_id="$cred_key_id_tmp"
      fi

      state_write objectStorageAccessKeyId '"'"$access_key_id"'"'
      state_write objectStorageSecretAccessKey '"'"$secret_access_key"'"'
      if [[ -n "$cred_key_id" ]]; then
        state_write objectStorageCredentialsKeyId '"'"$cred_key_id"'"'
      fi
      state_write objectStorageCredentialsCreatedByScript '"true"'
    fi

    # Build secret values (allow env overrides for key/endpoint/region).
    s3_endpoint="${S3_ENDPOINT:-https://object.storage.${STACKIT_REGION}.onstackit.cloud}"
    aws_region="${AWS_DEFAULT_REGION:-$STACKIT_REGION}"
    s3_key="${S3_KEY:-$S3_KEY_DEFAULT}"

    state_write objectStorageEndpoint '"'"$s3_endpoint"'"'
    state_write objectStorageAwsRegion '"'"$aws_region"'"'
    state_write objectStorageKey '"'"$s3_key"'"'

    # Upload the local GPKG so the in-cluster import job can download it.
    if [[ "$STACKIT_OBJECT_STORAGE_UPLOAD_GPKG" == "true" ]]; then
      echo "==> Step 4b: Uploading local geodata to object storage" >&2
      echo "    Local: $GPKG_LOCAL_PATH" >&2
      echo "    Remote: s3://${bucket_name}/${s3_key}" >&2
      echo "" >&2
      if [[ ! -f "$GPKG_LOCAL_PATH" ]]; then
        echo "ERROR: Expected GPKG at '$GPKG_LOCAL_PATH' but it was not found." >&2
        echo "Set GPKG_LOCAL_PATH to your local gadm_410-levels.gpkg and re-run." >&2
        exit 2
      fi
      echo "Uploading GPKG to s3://${bucket_name}/${s3_key} (this can take a while)..." >&2
      py_boto3=$(python_with_module boto3)
      "$py_boto3" - "$GPKG_LOCAL_PATH" "$s3_endpoint" "$aws_region" "$access_key_id" "$secret_access_key" "$bucket_name" "$s3_key" <<'PY'
import os
import sys
import boto3

path, endpoint, region, access_key, secret_key, bucket, key = sys.argv[1:]
size = os.path.getsize(path)
print(f"GPKG size: {size} bytes", file=sys.stderr)

s3 = boto3.client(
    "s3",
    endpoint_url=endpoint,
    region_name=region,
    aws_access_key_id=access_key,
    aws_secret_access_key=secret_key,
)

# This will automatically use multipart upload for large files.
s3.upload_file(path, bucket, key)
print("Upload complete", file=sys.stderr)
PY
    fi

    kubectl -n "$KUBE_NAMESPACE" create secret generic "$KUBE_OBJECT_STORAGE_SECRET_NAME" \
      --from-literal=AWS_ACCESS_KEY_ID="$access_key_id" \
      --from-literal=AWS_SECRET_ACCESS_KEY="$secret_access_key" \
      --from-literal=AWS_DEFAULT_REGION="$aws_region" \
      --from-literal=S3_ENDPOINT="$s3_endpoint" \
      --from-literal=S3_BUCKET="$bucket_name" \
      --from-literal=S3_KEY="$s3_key"
  else
    missing=()
    for v in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION S3_ENDPOINT S3_BUCKET S3_KEY; do
      [[ -n "${!v:-}" ]] || missing+=("$v")
    done
    if (( ${#missing[@]} )); then
      echo "Missing object storage secret '$KUBE_OBJECT_STORAGE_SECRET_NAME' in namespace '$KUBE_NAMESPACE'." >&2
      echo "Either create it manually, or export these env vars and re-run:" >&2
      printf '  %s\n' "${missing[@]}" >&2
      exit 2
    fi
    kubectl -n "$KUBE_NAMESPACE" create secret generic "$KUBE_OBJECT_STORAGE_SECRET_NAME" \
      --from-literal=AWS_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" \
      --from-literal=AWS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY" \
      --from-literal=AWS_DEFAULT_REGION="$AWS_DEFAULT_REGION" \
      --from-literal=S3_ENDPOINT="$S3_ENDPOINT" \
      --from-literal=S3_BUCKET="$S3_BUCKET" \
      --from-literal=S3_KEY="$S3_KEY"
  fi
fi

if [[ "${STACKIT_DB_MODE,,}" == "managed" ]]; then
  kubectl -n "$KUBE_NAMESPACE" delete secret "$KUBE_DB_SECRET_NAME" >/dev/null 2>&1 || true
  kubectl -n "$KUBE_NAMESPACE" create secret generic "$KUBE_DB_SECRET_NAME" \
    --from-literal=PGHOST="$host" \
    --from-literal=PGPORT="$port" \
    --from-literal=PGDATABASE="$db_name" \
    --from-literal=PGUSER="$MAPSTER_DB_USER" \
    --from-literal=PGPASSWORD="$password" \
    --from-literal=JDBC_URL="$jdbc_url"
fi

if [[ "${STACKIT_DB_MODE,,}" == "managed" && "$STACKIT_PG_BOOTSTRAP_DB" == "true" ]]; then
  echo "" >&2
  echo "==> Step 5: DB bootstrap (create DB + enable PostGIS)" >&2
  echo "    Note: Most tables are created by the import job; this step ensures the DB exists and PostGIS is available." >&2
  echo "" >&2
  echo "Bootstrapping DB (create '$db_name' if missing)..." >&2

  # We run psql inside the cluster because local environments may not have psql installed.
  # This is idempotent and safe to rerun.
  kubectl -n "$KUBE_NAMESPACE" delete pod pg-bootstrap >/dev/null 2>&1 || true
  set +e
  # shellcheck disable=SC2016,SC1078,SC1079,SC2026,SC2086
  kubectl -n "$KUBE_NAMESPACE" run pg-bootstrap \
    --restart=Never \
    --rm \
    -i \
    --image="$STACKIT_PG_BOOTSTRAP_IMAGE" \
    --env="PGHOST=$host" \
    --env="PGPORT=$port" \
    --env="PGUSER=$MAPSTER_DB_USER" \
    --env="PGPASSWORD=$password" \
    --env="PGSSLMODE=require" \
    --env="TARGET_DB=$db_name" \
    --env="BOOTSTRAP_POSTGIS=$STACKIT_PG_BOOTSTRAP_POSTGIS" \
    --env="REQUIRE_POSTGIS=$STACKIT_PG_REQUIRE_POSTGIS" \
    --command -- sh -ceu '
      echo "Checking/creating database: $TARGET_DB" >&2
      # Use SQL dollar-quoting to avoid single-quote escaping inside this single-quoted script.
      exists=$(psql -d postgres -v ON_ERROR_STOP=1 -Atc "select 1 from pg_database where datname = \$\$${TARGET_DB}\$\$" || true)
      if [ "${exists}" = "1" ]; then
        echo "Database already exists: ${TARGET_DB}" >&2
        echo "Best-effort: ensuring database owner is ${PGUSER}" >&2
        set +e
        psql -d postgres -v ON_ERROR_STOP=1 -c "ALTER DATABASE \"${TARGET_DB}\" OWNER TO \"${PGUSER}\";" >/dev/null 2>&1
        set -e
      else
        echo "Creating database: ${TARGET_DB} (owner: ${PGUSER})" >&2
        psql -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"${TARGET_DB}\" OWNER \"${PGUSER}\";"
      fi

      if [ "${BOOTSTRAP_POSTGIS}" = "true" ]; then
        echo "Checking PostGIS availability..." >&2
        avail=$(psql -d "$TARGET_DB" -v ON_ERROR_STOP=1 -Atc "SELECT 1 FROM pg_available_extensions WHERE name = \$\$postgis\$\$" || true)
        if [ "$avail" != "1" ]; then
          echo "ERROR: PostGIS extension is not available on this PostgreSQL server." >&2
          echo "This usually means the managed service does not ship PostGIS (or it is disabled for this plan/region)." >&2
          if [ "${REQUIRE_POSTGIS}" = "true" ]; then
            echo "Mapster requires PostGIS; aborting." >&2
            exit 10
          fi
        fi

        echo "Enabling PostGIS extensions..." >&2
        set +e
        psql -d "$TARGET_DB" -v ON_ERROR_STOP=1 <<"SQL"
CREATE EXTENSION IF NOT EXISTS postgis;
CREATE EXTENSION IF NOT EXISTS postgis_topology;
SQL
        rc=$?
        set -e
        if [ "$rc" -ne 0 ]; then
          echo "ERROR: Could not enable PostGIS extensions (rc=$rc)." >&2
          echo "Common causes:" >&2
          echo "  - Connected user is not the database owner" >&2
          echo "  - Managed service forbids PostGIS (often manifests as: Must be superuser to create this extension)" >&2
          echo "Note: STACKIT marketing/docs for PostgreSQL may differ from PostgresFlex capabilities." >&2
          if [ "${REQUIRE_POSTGIS}" = "true" ]; then
            echo "Mapster requires PostGIS; aborting." >&2
            exit 11
          else
            echo "WARNING: Continuing without PostGIS; Mapster will likely not function correctly." >&2
          fi
        fi
      fi

      # Managed Postgres often revokes CREATE on schema public by default.
      # The import job writes tables into public.*, so ensure the DB owner can create there.
      echo "Best-effort: ensuring schema privileges on public..." >&2
      set +e
      psql -d "$TARGET_DB" -v ON_ERROR_STOP=1 -v db_owner="$PGUSER" <<"SQL"
ALTER SCHEMA public OWNER TO :"db_owner";
GRANT USAGE, CREATE ON SCHEMA public TO :"db_owner";
SQL
      rc=$?
      set -e
      if [ "$rc" -ne 0 ]; then
        echo "WARNING: Could not adjust public schema privileges (rc=$rc). Import may still fail with permission denied for schema public." >&2
      fi
    '
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    echo "ERROR: Postgres bootstrap failed (rc=$rc)." >&2
    echo "Most likely cause: the PostgresFlex user lacks CREATEDB (or the instance disallows creating databases)." >&2
    echo "Fix options:" >&2
    echo "  - Recreate the PostgresFlex user with STACKIT_PG_USER_ROLE=createdb (clean-slate: run down.sh then up.sh)." >&2
    echo "  - Or set MAPSTER_DB_NAME=postgres and STACKIT_PG_BOOTSTRAP_DB=false to use an existing DB (may still require schema privileges)." >&2
    if [[ "$rc" -eq 10 || "$rc" -eq 11 ]]; then
      echo "" >&2
      echo "Next steps:" >&2
      echo "  - If PostgresFlex truly supports PostGIS for your plan, verify you're using the DB owner and that PostGIS is available." >&2
      echo "  - Otherwise, switch to in-cluster PostGIS by setting: STACKIT_DB_MODE=incluster" >&2
      echo "    (and re-run; this uses overlay: $SCRIPT_DIR/../../k8s/overlays/stackit)" >&2
    fi
    exit 2
  fi
fi

echo "" >&2
echo "==> Step 6: Deploy Mapster workloads (API, Web, Jobs, Ingress)" >&2
echo "" >&2
# Token for the import and ingest endpoints; kept across redeploys.
if ! kubectl -n "$KUBE_NAMESPACE" get secret mapster-admin >/dev/null 2>&1; then
  python3 -c 'import secrets; print(secrets.token_hex(32), end="")' |
    kubectl -n "$KUBE_NAMESPACE" create secret generic mapster-admin --from-file=token=/dev/stdin
fi

# Jobs cannot be updated in place; the import itself skips boundaries that are already loaded.
if [[ -z "$(kubectl -n "$KUBE_NAMESPACE" get job import-admin-areas -o jsonpath='{.status.active}' 2>/dev/null)" ]]; then
  kubectl -n "$KUBE_NAMESPACE" delete job import-admin-areas --ignore-not-found
fi

kubectl create -k "$STACKIT_OVERLAY_PATH" --dry-run=client -o json |
  python3 "$SCRIPT_DIR/ingress_hosts.py" "$MAPSTER_INGRESS_HOST" "$MAPSTER_INGRESS_ALIASES" \
    "${MAPSTER_INGRESS_HOST:+$MAPSTER_TLS_ISSUER}" |
  kubectl apply -f -

# An unchanged version tag would otherwise leave the old pods running.
if [[ "$STACKIT_BUILD_AND_PUSH_IMAGES" == "true" ]]; then
  kubectl -n "$KUBE_NAMESPACE" rollout restart deployment/api deployment/web
fi

if [[ -n "$MAPSTER_INGRESS_HOST" ]]; then
  export MAPSTER_INGRESS_HOST MAPSTER_INGRESS_ALIASES MAPSTER_TLS_ISSUER KUBE_NAMESPACE STACKIT_OVERLAY_PATH
  "$SCRIPT_DIR/https.sh"
fi

if [[ "$STACKIT_INSTALL_INGRESS_NGINX" == "true" ]]; then
  ip=$(kubectl -n "$INGRESS_NGINX_NAMESPACE" get svc "$INGRESS_NGINX_SERVICE_NAME" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
  hostname=$(kubectl -n "$INGRESS_NGINX_NAMESPACE" get svc "$INGRESS_NGINX_SERVICE_NAME" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
  addr="${ip:-$hostname}"
  if [[ -n "$addr" ]]; then
    echo "Ingress address: $addr" >&2
    if [[ -n "$MAPSTER_INGRESS_HOST" ]]; then
      echo "UI URL: https://$MAPSTER_INGRESS_HOST/" >&2
    else
      echo "UI URL: http://$addr/" >&2
    fi
  fi
fi

echo "" >&2
echo "==> Next checks (optional)" >&2
echo "  - Watch import: kubectl -n $KUBE_NAMESPACE logs -f job/import-admin-areas" >&2
echo "  - Demo prices (after the import has finished): scripts/stackit/seed_demo_data.sh" >&2
echo "" >&2

if [[ "${STACKIT_DB_MODE,,}" == "managed" ]]; then
  echo "OK: provisioned instance=$instance_id, user=$user_id, host=$host, db=$db_name" >&2
else
  echo "OK: deployed with STACKIT_DB_MODE=$STACKIT_DB_MODE (in-cluster PostGIS)" >&2
fi
