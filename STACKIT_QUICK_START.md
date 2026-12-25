# STACKIT Deployment Checklist - Quick Start
**Last Updated:** December 2026  
**Status:** Ready for Deployment ✅

## Pre-Flight Checklist (Before Deploying)

### Infrastructure ✅
- [ ] STACKIT Kubernetes cluster provisioned and accessible
- [ ] kubeconfig configured locally: `kubectl cluster-info`
- [ ] kubectl version 1.24+: `kubectl version --short`
- [ ] nginx-ingress-controller installed: `kubectl get pods -n ingress-nginx`
- [ ] Default storage class configured: `kubectl get storageclass`

### STACKIT Services ✅
- [ ] Container Registry available: `registry.onstackit.cloud`
- [ ] Object Storage (S3) provisioned and accessible
- [ ] DNS zone configured for your domain
- [ ] TLS certificate available (or cert-manager installed)
- [ ] (Optional) Managed PostgreSQL provisioned if using Option 2

### Local Tools ✅
- [ ] Docker installed and configured: `docker version`
- [ ] kubectl installed: `which kubectl`
- [ ] kustomize installed (optional): `which kustomize`
- [ ] git available for version control: `which git`
- [ ] Terminal access to mapster project: `/home/vman/Development/mapster/`

## Configuration Checklist

### Step 1: Update Domain Configuration
```bash
cd /home/vman/Development/mapster/mapster-cloud

# Update domain in kustomization.yaml
# From: mapster.info
# To: your-actual-domain.com
```
- [ ] Edit `k8s/overlays/stackit/kustomization.yaml`
- [ ] Update ingress host from `mapster.info` to your domain
- [ ] Or update `k8s/overlays/stackit-managed-postgres/kustomization.yaml` if using managed DB

### Step 2: Prepare Container Images
```bash
# Build and tag images
docker build -t registry.onstackit.cloud/mapster/mapster-cloud-api:0.1.1 ./api
docker build -t registry.onstackit.cloud/mapster/mapster-cloud-web:0.1.0 ./web
docker build -t registry.onstackit.cloud/mapster/mapster-cloud-import:0.1.0 ./import

# Log in to STACKIT registry
docker login registry.onstackit.cloud

# Push images
docker push registry.onstackit.cloud/mapster/mapster-cloud-api:0.1.1
docker push registry.onstackit.cloud/mapster/mapster-cloud-web:0.1.0
docker push registry.onstackit.cloud/mapster/mapster-cloud-import:0.1.0
```
- [ ] Images built successfully
- [ ] Images pushed to STACKIT registry
- [ ] Registry credentials saved securely

### Step 3: Create Kubernetes Namespace
```bash
kubectl create namespace mapster
kubectl config set-context --current --namespace=mapster
```
- [ ] Namespace created
- [ ] Current namespace set to mapster

### Step 4: Create Secrets

**Container Registry Secret:**
```bash
kubectl create secret docker-registry regcred \
  --docker-server=registry.onstackit.cloud \
  --docker-username=YOUR_USERNAME \
  --docker-password=YOUR_PASSWORD \
  --docker-email=your@email.com \
  -n mapster
```
- [ ] regcred secret created

**Database Secret (choose one):**

Option A - Self-Hosted PostgreSQL:
```bash
kubectl create secret generic postgis-secret \
  --from-literal=POSTGRES_USER=mapster \
  --from-literal=POSTGRES_PASSWORD=$(openssl rand -base64 32) \
  --from-literal=POSTGRES_DB=mapster \
  -n mapster
```
- [ ] postgis-secret created (if Option 1)

Option B - STACKIT-Managed PostgreSQL:
```bash
kubectl create secret generic db-secret \
  --from-literal=PGHOST=your-stackit-host \
  --from-literal=PGPORT=5432 \
  --from-literal=PGUSER=your_user \
  --from-literal=PGPASSWORD=$(openssl rand -base64 32) \
  --from-literal=PGDATABASE=mapster \
  --from-literal=JDBC_URL="jdbc:postgresql://your-stackit-host:5432/mapster" \
  -n mapster
```
- [ ] db-secret created (if Option 2)

**Object Storage Secret:**
```bash
kubectl create secret generic object-storage-secret \
  --from-literal=S3_ENDPOINT=https://your-s3.onstackit.cloud \
  --from-literal=S3_REGION=your-region \
  --from-literal=S3_BUCKET=mapster-data \
  --from-literal=S3_ACCESS_KEY=your-key \
  --from-literal=S3_SECRET_KEY=your-secret \
  -n mapster
```
- [ ] object-storage-secret created

## Deployment Checklist

### Pre-Deployment Validation
```bash
cd /home/vman/Development/mapster/mapster-cloud

# Validate kustomize build
kustomize build k8s/overlays/stackit/ > stackit-manifests.yaml
# Review stackit-manifests.yaml

# Dry-run deployment
kubectl apply -k k8s/overlays/stackit/ --dry-run=client -o yaml | head -50
```
- [ ] Kustomize build successful
- [ ] Manifests reviewed for correctness
- [ ] Dry-run completed without errors

### Deploy to STACKIT

**Option 1: Self-Hosted PostgreSQL**
```bash
kubectl apply -k k8s/overlays/stackit/
```
- [ ] Deployment applied
- [ ] All resources created

**Option 2: STACKIT-Managed PostgreSQL**
```bash
kubectl apply -k k8s/overlays/stackit-managed-postgres/
```
- [ ] Deployment applied
- [ ] All resources created

### Verify Deployment
```bash
# Monitor deployment progress
kubectl rollout status deployment/api -n mapster
kubectl rollout status deployment/web -n mapster

# Check pod status
kubectl get pods -n mapster

# Expected output:
# api-xxxxx          2/2 Running
# web-xxxxx          2/2 Running
# postgis-0          1/1 Running   (or not if using managed DB)
# import-xxxxx       0/1 Completed (or running)
```
- [ ] API pod running and ready
- [ ] Web pod running and ready
- [ ] PostGIS pod running and ready (if Option 1)
- [ ] Import job completed successfully

## Application Verification Checklist

### Health Checks
```bash
# Check API health
kubectl port-forward -n mapster svc/api 8080:8080 &
curl http://localhost:8080/api/actuator/health

# Expected: {"status":"UP","components":{...}}
```
- [ ] API health endpoint responding
- [ ] Database connectivity confirmed
- [ ] All health checks passing

### Data Verification
```bash
# Check if data was imported
curl http://localhost:8080/api/overlays | jq '.[] | .name'

# Check vector tiles endpoint
curl http://localhost:8080/api/tiles/0/0/0.mvt
```
- [ ] Data endpoints responding
- [ ] Vector tiles available
- [ ] GeoJSON data accessible

### Frontend Access
```bash
# Once DNS is set up and ingress is ready
curl https://your-domain.com/

# Or use browser:
# https://your-domain.com/
```
- [ ] Frontend accessible via browser
- [ ] Maps loading correctly
- [ ] Zoom/pan interactions working

## Troubleshooting Quick Reference

| Issue | Command | Expected |
|-------|---------|----------|
| Pod not starting | `kubectl describe pod <name>` | Events show reason |
| Pod CrashLoopBackOff | `kubectl logs <pod>` | Error message shown |
| Connection refused | `kubectl get svc` | Service IP listed |
| Image pull failure | `kubectl describe pod <name>` | Check secret creation |
| Database init failing | `kubectl logs import-xxxxx` | Shows migration errors |

## Monitoring & Observability

### View Logs
```bash
# Real-time API logs
kubectl logs -f deployment/api -n mapster

# Real-time PostGIS logs
kubectl logs -f statefulset/postgis -n mapster

# View previous logs if pod crashed
kubectl logs deployment/api -n mapster --previous
```

### Monitor Resources
```bash
# View CPU/memory usage
kubectl top nodes -n mapster
kubectl top pods -n mapster

# Watch pod events
kubectl get events -n mapster --watch
```

### Check Metrics
```bash
# If Prometheus available
kubectl port-forward -n mapster svc/api 8080:8080 &
curl http://localhost:8080/api/actuator/prometheus
```

## Post-Deployment Tasks

### DNS & TLS
- [ ] Update DNS A record to point to Ingress IP
- [ ] Wait for DNS propagation (10 min - 48 hours)
- [ ] Verify TLS certificate is valid
- [ ] Test HTTPS access

### Backup & Recovery
- [ ] Enable automated database backups
- [ ] Test backup restoration procedure
- [ ] Document recovery steps
- [ ] Set up monitoring for backup failures

### Monitoring & Alerting
- [ ] Set up Prometheus scraping
- [ ] Configure alerting for critical metrics
- [ ] Set up centralized logging (if available)
- [ ] Configure notification channels

### Documentation
- [ ] Document deployment configuration
- [ ] Record custom domain and certificates
- [ ] Document backup procedures
- [ ] Create runbooks for common issues

## Rollback Procedure (If Needed)

```bash
# View deployment history
kubectl rollout history deployment/api -n mapster

# Rollback to previous version
kubectl rollout undo deployment/api -n mapster

# Verify rollback
kubectl rollout status deployment/api -n mapster
```

## Success Criteria

✅ **Deployment is successful when:**
- All pods running and ready (1/1 or 2/2)
- API health check returning 200 with UP status
- Database initialized and migrations completed
- Frontend accessible via domain
- Data endpoints returning valid GeoJSON
- No errors in pod logs
- Metrics being collected (if applicable)

## Need Help?

1. Check pod logs: `kubectl logs -f <pod-name> -n mapster`
2. Review events: `kubectl describe pod <pod-name> -n mapster`
3. Check manifests: Review STACKIT_AUDIT.md and STACKIT_DEPLOYMENT_GUIDE.md
4. Verify configuration: Check k8s/overlays/stackit/kustomization.yaml
5. Test connectivity: Use kubectl port-forward to test locally

## Quick Commands Reference

```bash
# Namespace operations
kubectl create namespace mapster
kubectl config set-context --current --namespace=mapster
kubectl get namespace

# Secret operations
kubectl create secret docker-registry regcred --docker-server=... -n mapster
kubectl create secret generic postgis-secret --from-literal=... -n mapster
kubectl get secrets -n mapster

# Deployment operations
kubectl apply -k k8s/overlays/stackit/
kubectl get pods -n mapster
kubectl logs -f deployment/api -n mapster
kubectl describe pod <pod-name> -n mapster

# Rollout operations
kubectl rollout status deployment/api -n mapster
kubectl rollout restart deployment/api -n mapster
kubectl rollout undo deployment/api -n mapster

# Port forwarding for testing
kubectl port-forward -n mapster svc/api 8080:8080 &
kubectl port-forward -n mapster svc/web 8081:80 &

# Cleanup (if needed)
kubectl delete -k k8s/overlays/stackit/ -n mapster
kubectl delete namespace mapster
```

---

**Last Checkpoint:** All updated manifests are in `/home/vman/Development/mapster/mapster-cloud/k8s/`

**Status:** ✅ **READY FOR DEPLOYMENT TO STACKIT**
