#!/usr/bin/env bash
# Serves the site over HTTPS under MAPSTER_INGRESS_HOST with a Let's Encrypt certificate.
# Running it accepts the Let's Encrypt subscriber agreement. DNS must already point at the ingress.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib.sh"

require_cmd kubectl
require_cmd python3

KUBE_NAMESPACE="${KUBE_NAMESPACE:-mapster}"
MAPSTER_INGRESS_HOST="${MAPSTER_INGRESS_HOST:-$(state_get ingressHost 2>/dev/null || true)}"
MAPSTER_INGRESS_ALIASES="${MAPSTER_INGRESS_ALIASES:-$(state_get ingressAliases 2>/dev/null || true)}"
# Use letsencrypt-staging to try things out without hitting the production rate limits.
MAPSTER_TLS_ISSUER="${MAPSTER_TLS_ISSUER:-letsencrypt-prod}"
CERT_MANAGER_VERSION="${CERT_MANAGER_VERSION:-v1.22.0}"
STACKIT_OVERLAY_PATH="${STACKIT_OVERLAY_PATH:-$SCRIPT_DIR/../../k8s/overlays/stackit-managed-postgres}"

if [[ -z "$MAPSTER_INGRESS_HOST" ]]; then
  echo "ERROR: set MAPSTER_INGRESS_HOST (e.g. example.org)." >&2
  exit 2
fi

candidate="$SCRIPT_DIR/kubeconfig.${STACKIT_SKE_CLUSTER_NAME:-mapster}.login"
if [[ -z "${KUBECONFIG:-}" && -f "$candidate" ]]; then
  export KUBECONFIG="$candidate"
fi

state_write ingressHost '"'"$MAPSTER_INGRESS_HOST"'"'
state_write ingressAliases '"'"$MAPSTER_INGRESS_ALIASES"'"'

echo "Installing cert-manager $CERT_MANAGER_VERSION..." >&2
kubectl apply -f "https://github.com/cert-manager/cert-manager/releases/download/${CERT_MANAGER_VERSION}/cert-manager.yaml" >/dev/null
for deployment in cert-manager cert-manager-cainjector cert-manager-webhook; do
  kubectl -n cert-manager rollout status "deployment/$deployment" --timeout=5m >&2
done

# HSTS for these hosts only: other subdomains of the domain may not offer HTTPS.
kubectl -n ingress-nginx patch configmap ingress-nginx-controller --type=merge \
  -p '{"data":{"hsts-include-subdomains":"false"}}' >&2

issuers() {
  local name server
  for name in letsencrypt-staging letsencrypt-prod; do
    server="https://acme-v02.api.letsencrypt.org/directory"
    [[ "$name" == "letsencrypt-staging" ]] && server="https://acme-staging-v02.api.letsencrypt.org/directory"
    cat <<EOF
---
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: $name
spec:
  acme:
    server: $server
    privateKeySecretRef:
      name: $name-account-key
    solvers:
      - http01:
          ingress:
            ingressClassName: nginx
EOF
  done
}

# The webhook can refuse requests for a short while after it reports ready.
for attempt in $(seq 1 12); do
  if issuers | kubectl apply -f - >&2; then break; fi
  [[ "$attempt" -lt 12 ]] || exit 1
  sleep 10
done

kubectl create -k "$STACKIT_OVERLAY_PATH" --dry-run=client -o json |
  python3 "$SCRIPT_DIR/ingress_hosts.py" --only-ingress \
    "$MAPSTER_INGRESS_HOST" "$MAPSTER_INGRESS_ALIASES" "$MAPSTER_TLS_ISSUER" |
  kubectl apply -f - >&2

echo "Waiting for the certificate..." >&2
# The Secret names its issuer, so a certificate from a previously used issuer does not count.
issued_by=""
for attempt in $(seq 1 120); do
  issued_by=$(kubectl -n "$KUBE_NAMESPACE" get secret mapster-tls \
    -o jsonpath='{.metadata.annotations.cert-manager\.io/issuer-name}' 2>/dev/null || true)
  [[ "$issued_by" == "$MAPSTER_TLS_ISSUER" ]] && break
  sleep 5
done
if [[ "$issued_by" != "$MAPSTER_TLS_ISSUER" ]]; then
  echo "ERROR: no certificate yet. See: kubectl -n $KUBE_NAMESPACE describe certificate,order,challenge" >&2
  exit 1
fi

echo "OK: https://$MAPSTER_INGRESS_HOST/ ($MAPSTER_TLS_ISSUER)" >&2
