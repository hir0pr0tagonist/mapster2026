#!/usr/bin/env bash
# Replaces the 'cost' demo prices in the managed database. Run after the boundary imports.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NS="${KUBE_NAMESPACE:-mapster}"

kubectl -n "$NS" create configmap demo-metrics-sql \
  --from-file=seed.sql="$SCRIPT_DIR/../../postgis/dev/generate_demo_metrics.sql" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" delete job demo-metrics --ignore-not-found

kubectl -n "$NS" apply -f - <<'EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: demo-metrics
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: psql
          image: postgres:16-alpine
          command: ["psql", "-v", "ON_ERROR_STOP=1", "-f", "/sql/seed.sql"]
          envFrom:
            - secretRef:
                name: db-secret
          resources:
            requests:
              cpu: "100m"
              memory: "128Mi"
            limits:
              cpu: "500m"
              memory: "256Mi"
          volumeMounts:
            - name: sql
              mountPath: /sql
              readOnly: true
      volumes:
        - name: sql
          configMap:
            name: demo-metrics-sql
EOF

echo "Started. Follow with: kubectl -n $NS logs -f job/demo-metrics"
