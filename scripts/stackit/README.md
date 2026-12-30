# STACKIT CLI deployment scripts (IaC-by-script)

These scripts provision and tear down the STACKIT resources needed to run Mapster Cloud with a **managed PostgreSQL (PostgresFlex)**.

They are designed to support the “pods are ephemeral” model:

- Postgres data is **outside** Kubernetes.
- Kubernetes resources can be recreated freely.

## Prereqs

- `stackit` CLI 0.80.0 or newer, installed and authenticated.
- `kubectl` configured to point at your target cluster.
- `python3` available locally (used for lightweight JSON parsing).

The managed database is PostgreSQL 16 with three nodes by default; override with `STACKIT_PG_VERSION` and `STACKIT_PG_NODE_TYPE=Single`.

Optional but recommended:

- `docker` (only if you also build/push images as part of your workflow)

## Configure

Export required env vars (example):

```sh
export STACKIT_PROJECT_ID="eeadbd4a-148a-4005-b046-5362ef9ad86f"
export STACKIT_REGION="<STACKIT_REGION>"  # e.g. EU01 (Germany South) region identifier

# PostgresFlex instance settings
export STACKIT_PG_NAME="mapster-db"
export STACKIT_PG_CPU=2
export STACKIT_PG_RAM=4
export STACKIT_PG_STORAGE_SIZE=20

# Access control
# NOTE: PostgresFlex instance create requires ACLs.
# If you don't set STACKIT_PG_ACL_CIDRS, the script currently defaults to 0.0.0.0/0
# (convenient for dev, NOT recommended for production).
# For “internal only”, provide the CIDR(s) that represent your cluster egress / NAT / VPC ranges.
# export STACKIT_PG_ACL_CIDRS="<CIDR1>,<CIDR2>"  # comma-separated, e.g. "203.0.113.10/32"

# DB user
export MAPSTER_DB_USER="mapster"

# Kubernetes
export KUBE_NAMESPACE="mapster"
export KUBE_DB_SECRET_NAME="db-secret"

# Optional: have up.sh create the image pull secret (regcred) if missing
export REGISTRY_SERVER="registry.onstackit.cloud"
export REGISTRY_USERNAME="YOUR_USER"
export REGISTRY_PASSWORD="YOUR_PASSWORD"

# Optional: also build+push the images before deploying (requires docker).
# Note: the scripts can use the credentials to login and push images, but they
# cannot currently create the Container Registry project or robot creds for you.
export STACKIT_BUILD_AND_PUSH_IMAGES=true

# Optional: have up.sh create the object storage secret if missing
# By default, up.sh will:
# - enable Object Storage
# - create a NEW bucket + credentials group + credentials (clean-slate; no reuse)
# - upload your local GPKG to the bucket
# - create the Kubernetes secret (object-storage-secret)
#
# Required input for the upload is only the local file path:
export GPKG_LOCAL_PATH="$PWD/postgis/geodata/gadm_410-levels.gpkg"
#
# Optional overrides:
# export STACKIT_OBJECT_STORAGE_BUCKET_NAME="my-unique-bucket"
# export STACKIT_OBJECT_STORAGE_CREDENTIALS_GROUP_NAME="my-unique-creds-group"
# export S3_KEY="gadm_410-levels.gpkg"  # object key/path in the bucket
```

Tip: to find the exact region string, run:

```sh
stackit project describe "$STACKIT_PROJECT_ID" --output-format json
```

## Authentication (service account key)

Recommended for automation is a service account key file (keep it out of git).

Create the service account:

```sh
stackit service-account create --name mapster-sa --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --output-format json
```

The command returns an email like `...@sa.stackit.cloud`. Create a key for that email (this returns JSON that includes the private key once):

```sh
stackit service-account key create --email "<SA_EMAIL>" --project-id "$STACKIT_PROJECT_ID" --region "$STACKIT_REGION" --output-format json > service_account_key.json
chmod 600 service_account_key.json
```

Activate it for your shell:

```sh
export STACKIT_SERVICE_ACCOUNT_KEY_PATH="$PWD/service_account_key.json"
# If your UI generated a separate private key file too, you can (optionally) pass it explicitly:
# export STACKIT_PRIVATE_KEY_PATH="$PWD/private.key"
./scripts/stackit/auth.sh
```

Then run:

```sh
./scripts/stackit/preflight.sh
```

If `up.sh` cannot auto-detect the Postgres endpoint from `stackit postgresflex instance describe`, you can override:

```sh
export STACKIT_PG_HOST="your.db.endpoint"
export STACKIT_PG_PORT="5432"
```

## Bring everything up

```sh
./scripts/stackit/up.sh
```

### Optional: provision the Kubernetes cluster via CLI

If you want the scripts to also provision an SKE cluster (instead of doing it manually in the UI), set:

```sh
export STACKIT_CREATE_SKE_CLUSTER=true
export STACKIT_SKE_CLUSTER_NAME="mapster"

# Defaults are capped to match your request: max 4 vCPU / 16GB RAM per node
export STACKIT_SKE_MAX_CPU=4
export STACKIT_SKE_MAX_RAM_GB=16
export STACKIT_SKE_NODE_COUNT=2

# Optional: override machine type explicitly if auto-pick fails
# export STACKIT_SKE_MACHINE_TYPE="<machine-type>"
```

This uses [scripts/stackit/cluster_up.sh](scripts/stackit/cluster_up.sh) under the hood and writes a kubeconfig to:

- [scripts/stackit/kubeconfig.<cluster>](scripts/stackit)

You can run it standalone too:

```sh
./scripts/stackit/cluster_up.sh
```

This will:

1) Create a PostgresFlex instance.
2) Create a PostgresFlex user (password captured once).
3) Create/update a Kubernetes Secret (`db-secret`) with connection info.
4) Deploy Mapster using the managed-db overlay: `k8s/overlays/stackit-managed-postgres`.

Defaults to be aware of:

- Images are built and pushed on every run (needs registry credentials). Set `STACKIT_BUILD_AND_PUSH_IMAGES=false` to deploy what is already in the registry.
- A new database accepts only the cluster's egress addresses. If they cannot be read from SKE, set `STACKIT_PG_ACL_CIDRS`.
- Boundaries already loaded are not imported again (`FORCE_IMPORT=true` overrides).

## Domain and HTTPS

1. Reserve the load balancer's current address, so that it survives a redeploy:

```sh
ip=$(kubectl -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
kubectl -n ingress-nginx annotate svc ingress-nginx-controller "lb.stackit.cloud/external-address=$ip"
```

2. At the DNS provider, point the domain's `A` record (and `www` as a `CNAME`) to that address.
3. Once the name resolves, run:

```sh
MAPSTER_INGRESS_HOST=mapster.info MAPSTER_INGRESS_ALIASES=www.mapster.info scripts/stackit/https.sh
```

[scripts/stackit/https.sh](scripts/stackit/https.sh) installs cert-manager and requests a Let's Encrypt certificate, which is renewed automatically. Running it accepts the Let's Encrypt subscriber agreement. Use `MAPSTER_TLS_ISSUER=letsencrypt-staging` for trial runs.

The names are remembered in `state.json`, and `up.sh` applies them on later runs. To keep the address on a rebuilt cluster, pass `STACKIT_INGRESS_IP=<address>` to `up.sh` once. With a name set, the site no longer answers on the bare address.

A reserved address stays in the project after the cluster is deleted and may be billed. Release it with `stackit public-ip list` and `stackit public-ip delete`, then remove `ingressIp` from `state.json`.

## After the first deployment

`/api/admin`, `/api/ingest` and `/api/actuator` are deliberately not reachable through the ingress. Use a tunnel, after the import job has finished:

```sh
# run from mapster-cloud/, in both terminals
export KUBECONFIG="$PWD/scripts/stackit/kubeconfig.mapster.login"

kubectl -n mapster port-forward svc/api 8090:8080

# in a second terminal
export MAPSTER_ADMIN_TOKEN="$(kubectl -n mapster get secret mapster-admin -o jsonpath='{.data.token}' | base64 -d)"
scripts/import_boundaries.py boundaries/berlin-bezirke.json postgis/import/berlin_bezirke_bezirksgrenzen.geojson --publish --api http://localhost:8090/api
scripts/import_boundaries.py boundaries/berlin-ortsteile.json postgis/import/berlin_orsteile.geojson --publish --api http://localhost:8090/api

# demo prices (replaces all 'cost' rows)
scripts/stackit/seed_demo_data.sh
```

## Tear everything down

```sh
./scripts/stackit/down.sh
```

To also delete the SKE cluster (only if you explicitly want that):

```sh
export STACKIT_SKE_CLUSTER_NAME="mapster"
export STACKIT_DELETE_SKE_CLUSTER=true
./scripts/stackit/down.sh
```

Or run the cluster teardown directly:

```sh
./scripts/stackit/cluster_down.sh
```

## Preflight

To get as close as possible to a “dry run” (auth + SKE enablement check + machine-type discovery + kubectl connectivity):

```sh
./scripts/stackit/preflight.sh
```

This will:

- Verify you are authenticated with the STACKIT CLI.
- Attempt `stackit ske enable` and fail fast with a permissions/identity hint if it returns 403/unauthorized.
- Verify SKE is reachable (`ske describe`).
- List machine types within the configured node cap (`STACKIT_SKE_MAX_CPU` / `STACKIT_SKE_MAX_RAM_GB`).
- Optionally check whether `kubectl` is connected to a cluster.

It does not create or delete any cloud resources.

## State file

Scripts write state to:

- `scripts/stackit/state.json`

It stores instance/user IDs and the resolved endpoint (when available).

Important: it can also store secrets (DB password, Object Storage access keys). Keep it out of git and restrict its permissions.
