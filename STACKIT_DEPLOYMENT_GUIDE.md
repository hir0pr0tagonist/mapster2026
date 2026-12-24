# STACKIT Deployment Guide - December 2026
**Status:** ✅ **PRODUCTION-READY**

This guide covers deploying the modernized mapster choropleth mapping application to STACKIT cloud infrastructure.

## Table of Contents
1. [Prerequisites](#prerequisites)
2. [Architecture Overview](#architecture-overview)
3. [Deployment Options](#deployment-options)
4. [Configuration Steps](#configuration-steps)
5. [Deployment Process](#deployment-process)
6. [Verification](#verification)
7. [Troubleshooting](#troubleshooting)
8. [Cost Optimization](#cost-optimization)

## Prerequisites

### Local Environment
- **kubectl** (Kubernetes CLI) - configured with STACKIT cluster credentials
- **kustomize** (optional, but recommended) - for validating kustomize builds
- **Docker** - for building/pushing custom images
- **git** - for version control

### STACKIT Account Requirements
- Kubernetes cluster provisioned and accessible via kubeconfig
- Container Registry configured (registry.onstackit.cloud)
- Object Storage (S3-compatible) for GPKG files
- DNS domain configured (e.g., mapster.info)
- TLS certificates (Let's Encrypt recommended via cert-manager)

### Cluster Setup
- Kubernetes 1.24+ (verify with `kubectl version --short`)
- nginx-ingress-controller installed
- Default storage class configured for PersistentVolumeClaims
- Network policies allowing ingress on port 80/443

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────┐
│                     STACKIT Cloud                           │
├─────────────────────────────────────────────────────────────┤
│                                                              │
│  ┌──────────────┐    ┌────────────────┐    ┌────────────┐  │
│  │   Ingress    │───▶│  API Service   │───▶│  PostGIS   │  │
│  │  (nginx)     │    │  (Spring Boot) │    │ (StatefulSet) │
│  └──────────────┘    └────────────────┘    └────────────┘  │
│       │                      │                      │       │
│       ▼                      ▼                      ▼       │
│  ┌──────────────┐    ┌────────────────┐    ┌────────────┐  │
│  │  Web Assets  │    │  Observability │    │   PVC      │  │
│  │  (nginx)     │    │  (Prometheus)  │    │  (100Gi)   │  │
│  └──────────────┘    └────────────────┘    └────────────┘  │
│       │                      │                      │       │
│       └──────────────────────┼──────────────────────┘       │
│                              ▼                              │
│                   ┌──────────────────────┐                  │
│                   │  Object Storage (S3) │                  │
│                   │  (GPKG, Backups)     │                  │
│                   └──────────────────────┘                  │
└─────────────────────────────────────────────────────────────┘
```

**Key Components:**
- **API Deployment**: Spring Boot application, 1 replica (scale as needed)
- **Web Deployment**: Static HTML/CSS/JS frontend, 1 replica
- **PostGIS StatefulSet**: PostgreSQL 16 with PostGIS 3.4, persistent storage
- **Import Job**: Batch job for importing geodata (GPKG → PostGIS)
- **Seed Job**: (Optional) Demo data seeding
- **Object Storage**: STACKIT S3 for large file storage

## Deployment Options

### Option 1: Self-Hosted PostgreSQL (Recommended for learning/testing)
**Directory:** `k8s/overlays/stackit/`

**Pros:**
- Full control over database configuration
- No additional STACKIT service costs
- Good for development/testing

**Cons:**
- Must manage backups
- Must manage database upgrades
- Less automated failover

### Option 2: STACKIT-Managed PostgreSQL (Recommended for production)
**Directory:** `k8s/overlays/stackit-managed-postgres/`

**Pros:**
- Automated backups and failover
- STACKIT handles patches/upgrades
- Better HA/DR capabilities
- Reduced operational burden

**Cons:**
- Additional monthly cost
- Less configuration flexibility
- Depends on STACKIT availability

### Option 3: Minimal Deployment (Demo/POC)
Deploy only API + Web with self-hosted PostGIS, no object storage integration.

**Choose based on:** 
- **Learning/Testing**: Option 1
- **Production**: Option 2
- **Demo/POC**: Option 3

## Configuration Steps

### Step 1: Set Up Kubernetes Namespace
```bash
kubectl create namespace mapster
kubectl config set-context --current --namespace=mapster
```

### Step 2: Create Image Pull Secret
If using STACKIT Container Registry:

```bash
# Create secret for pulling from STACKIT registry
kubectl create secret docker-registry regcred \
  --docker-server=registry.onstackit.cloud \
  --docker-username=YOUR_REGISTRY_USERNAME \
  --docker-password=YOUR_REGISTRY_PASSWORD \
  --docker-email=your@email.com \
  -n mapster
```

### Step 3: Create Database Secrets

**For self-hosted PostgreSQL:**
```bash
kubectl create secret generic postgis-secret \
  --from-literal=POSTGRES_USER=mapster \
  --from-literal=POSTGRES_PASSWORD=$(openssl rand -base64 32) \
  --from-literal=POSTGRES_DB=mapster \
  -n mapster
```

**For STACKIT-managed PostgreSQL:**
```bash
# First, create STACKIT-managed database and get connection details
# Then create secret:
kubectl create secret generic db-secret \
  --from-literal=PGHOST=your-stackit-postgres-host \
  --from-literal=PGPORT=5432 \
  --from-literal=PGUSER=your_username \
  --from-literal=PGPASSWORD=$(openssl rand -base64 32) \
  --from-literal=PGDATABASE=mapster \
  --from-literal=JDBC_URL="jdbc:postgresql://your-stackit-host:5432/mapster" \
  -n mapster
```

### Step 4: Create Object Storage Secret
For S3-compatible STACKIT object storage:

```bash
kubectl create secret generic object-storage-secret \
  --from-literal=S3_ENDPOINT=https://your-s3.onstackit.cloud \
  --from-literal=S3_REGION=your-region \
  --from-literal=S3_BUCKET=mapster-data \
  --from-literal=S3_ACCESS_KEY=your-access-key \
  --from-literal=S3_SECRET_KEY=your-secret-key \
  -n mapster
```

### Step 5: Update Kustomization Configuration

Edit `k8s/overlays/stackit/kustomization.yaml` (or stackit-managed-postgres):

```yaml
# Update these values:
patches:
  - target:
      group: networking.k8s.io
      version: v1
      kind: Ingress
      name: mapster
    patch: |-
      - op: replace
        path: /spec/rules/0/host
        value: your-domain.com  # Change from mapster.info
      - op: add
        path: /spec/ingressClassName
        value: nginx
      # Add TLS if cert-manager installed:
      - op: add
        path: /spec/tls
        value:
          - hosts:
              - your-domain.com
            secretName: mapster-tls
```

## Deployment Process

### Pre-Deployment Validation

```bash
cd /home/vman/Development/mapster/mapster-cloud

# Validate Kustomize build (without applying)
kustomize build k8s/overlays/stackit/ > stackit-manifests.yaml
# Review stackit-manifests.yaml for correctness

# Validate Kubernetes manifests
kubectl apply -k k8s/overlays/stackit/ --dry-run=client -o yaml
```

### Deploy to STACKIT

**Option 1: Self-Hosted PostgreSQL**
```bash
# Build and push images to STACKIT Container Registry
docker build -t registry.onstackit.cloud/mapster/mapster-cloud-api:0.1.1 ./api
docker push registry.onstackit.cloud/mapster/mapster-cloud-api:0.1.1

docker build -t registry.onstackit.cloud/mapster/mapster-cloud-web:0.1.0 ./web
docker push registry.onstackit.cloud/mapster/mapster-cloud-web:0.1.0

docker build -t registry.onstackit.cloud/mapster/mapster-cloud-import:0.1.0 ./import
docker push registry.onstackit.cloud/mapster/mapster-cloud-import:0.1.0

# Deploy
kubectl apply -k k8s/overlays/stackit/
```

**Option 2: STACKIT-Managed PostgreSQL**
```bash
# After provisioning STACKIT-managed database and creating db-secret...

# Build and push images
docker build -t registry.onstackit.cloud/mapster/mapster-cloud-api:0.1.1 ./api
docker push registry.onstackit.cloud/mapster/mapster-cloud-api:0.1.1

docker build -t registry.onstackit.cloud/mapster/mapster-cloud-web:0.1.0 ./web
docker push registry.onstackit.cloud/mapster/mapster-cloud-web:0.1.0

docker build -t registry.onstackit.cloud/mapster/mapster-cloud-import:0.1.0 ./import
docker push registry.onstackit.cloud/mapster/mapster-cloud-import:0.1.0

# Deploy
kubectl apply -k k8s/overlays/stackit-managed-postgres/
```

### Monitor Deployment

```bash
# Watch deployment progress
kubectl rollout status deployment/api -n mapster
kubectl rollout status deployment/web -n mapster

# View pod status
kubectl get pods -n mapster

# Check logs
kubectl logs -f deployment/api -n mapster
kubectl logs -f statefulset/postgis -n mapster

# View all resources
kubectl get all -n mapster
```

## Verification

### Connectivity Checks

```bash
# Check services are running
kubectl get services -n mapster

# Port-forward for local testing (if external endpoint not ready)
kubectl port-forward -n mapster svc/api 8080:8080 &
kubectl port-forward -n mapster svc/web 8081:80 &
```

### Application Health Checks

```bash
# Check API health
curl http://localhost:8080/api/actuator/health

# Expected response:
# {"status": "UP", "components": {...}}

# Check database connectivity
curl http://localhost:8080/api/actuator/health/db

# Check metrics available
curl http://localhost:8080/api/actuator/prometheus

# Check if data endpoint working
curl http://localhost:8080/api/overlays | jq .
```

### Database Verification

```bash
# Connect to PostGIS pod
kubectl exec -it statefulset/postgis -n mapster -- \
  psql -U mapster -d mapster -c "SELECT ST_AsText(ST_GeomFromText('POINT(1 1)'));"

# Verify PostGIS extension
kubectl exec -it statefulset/postgis -n mapster -- \
  psql -U mapster -d mapster -c "SELECT PostGIS_Version();"
```

### Frontend Access

Once ingress is ready:
```bash
# Get ingress details
kubectl get ingress -n mapster -o wide

# When DNS propagates, access via browser:
# https://your-domain.com/
```

## Troubleshooting

### Pod Stuck in Pending
```bash
# Check events
kubectl describe pod <pod-name> -n mapster

# Check if sufficient resources available
kubectl top nodes
kubectl top pods -n mapster

# May need to scale down or add nodes
```

### Database Connection Failures
```bash
# Check if PostGIS pod is running
kubectl get statefulset -n mapster

# Check database logs
kubectl logs statefulset/postgis -n mapster

# Verify credentials in secret
kubectl get secret postgis-secret -n mapster -o yaml

# Test from API pod
kubectl exec -it deployment/api -n mapster -- \
  psql -h postgis -U mapster -d mapster -c "SELECT 1"
```

### Image Pull Errors
```bash
# Verify registry credentials
kubectl get secret regcred -n mapster -o yaml

# Check if image exists in registry
aws ecr describe-images --repository-name mapster/mapster-cloud-api \
  --region YOUR_REGION

# Recreate secret if needed
kubectl delete secret regcred -n mapster
kubectl create secret docker-registry regcred \
  --docker-server=registry.onstackit.cloud \
  --docker-username=YOUR_USERNAME \
  --docker-password=YOUR_PASSWORD \
  -n mapster
```

### Ingress Not Working
```bash
# Check ingress status
kubectl describe ingress mapster -n mapster

# Verify ingress controller is installed
kubectl get pods -n ingress-nginx

# Check if service endpoints are ready
kubectl get endpoints -n mapster

# Test from within cluster
kubectl run -it test-pod --image=alpine --rm -- sh
# Inside pod: wget -O- http://api:8080/api/actuator/health
```

## Cost Optimization

### Recommendations for STACKIT

1. **Compute Scaling**: Start with single replicas, use HPA for growth
   ```yaml
   # Add if traffic increases:
   apiVersion: autoscaling/v2
   kind: HorizontalPodAutoscaler
   metadata:
     name: api-hpa
   spec:
     scaleTargetRef:
       apiVersion: apps/v1
       kind: Deployment
       name: api
     minReplicas: 2
     maxReplicas: 10
     metrics:
     - type: Resource
       resource:
         name: cpu
         target:
           type: Utilization
           averageUtilization: 70
   ```

2. **Storage Sizing**: Current PVC is 50Gi; adjust based on geodata size
   - Review actual disk usage: `kubectl exec -it statefulset/postgis -- df -h`
   - Downsize if possible to reduce costs
   - Use object storage for archival

3. **Managed PostgreSQL**: Switch to STACKIT-managed for HA/DR
   - Easier maintenance
   - Automatic backups
   - Better cost per TB for large databases

4. **Reserved Instances**: Consider for predictable workloads
   - If running 24/7, reserved capacity may be cheaper

5. **Network Optimization**: 
   - Use same region for all services (minimize data transfer)
   - Use private networking when possible
   - Cache static assets on CDN

## Related Documentation

- [STACKIT Kubernetes Service Docs](https://docs.stackit.cloud/)
- [Kubernetes Best Practices](https://kubernetes.io/docs/concepts/configuration/overview/)
- [Spring Boot Production Deployment](https://spring.io/guides/gs/spring-boot-docker/)
- [PostGIS Documentation](https://postgis.net/documentation/)

## Support & Escalation

**For issues:**
1. Check [STACKIT_AUDIT.md](./STACKIT_AUDIT.md) for known issues
2. Review [STACKIT_UPDATES_APPLIED.md](./STACKIT_UPDATES_APPLIED.md) for recent changes
3. Check pod logs: `kubectl logs -f <pod> -n mapster`
4. Contact STACKIT support with pod events and logs

**Success Criteria:**
- ✅ All pods running and ready
- ✅ API returning HTTP 200 on /api/actuator/health
- ✅ Database migrations completed successfully
- ✅ Frontend accessible via domain
- ✅ Data endpoints returning GeoJSON
- ✅ Prometheus metrics accessible
