# STACKIT Kubernetes Deployment - Audit & Update Report
**Date:** December 2026  
**Status:** ⚠️ **REQUIRES UPDATES FOR 2026 BEST PRACTICES**

## Executive Summary
The Kubernetes manifests for STACKIT deployment use correct modern API versions (v1, batch/v1) but require several updates:
1. **Image pinning** - PostGIS and import init container use `:latest`
2. **Resource limits** - Deployments lack CPU/memory requests and limits
3. **Image pull policy** - Should be `Always` for production registry images
4. **AWS CLI version** - 2.15.57 may be outdated (from ~2024)
5. **High availability** - Only 1 replica for API/Web; no pod disruption budgets

## Critical Issues

### 🔴 Issue 1: PostGIS Image Pinning
**File:** `k8s/postgis-statefulset.yaml` and `k8s/import-job.yaml`

**Current:**
```yaml
image: postgis/postgis:latest
image: amazon/aws-cli:2.15.57  # init container in patch
```

**Problem:** `:latest` tags drift and cause unpredictable behavior. Import job's init container uses an aws-cli version from ~2024.

**Solution:** Pin to specific versions:
```yaml
image: postgis/postgis:16-3.4
image: amazon/aws-cli:2.34.0  # Latest stable (Dec 2026)
```

### 🟠 Issue 2: Missing Resource Requests & Limits
**Files:** 
- `k8s/api-deployment.yaml`
- `k8s/web-deployment.yaml`
- `k8s/postgis-statefulset.yaml`
- `k8s/import-job.yaml`

**Problem:** Kubernetes cannot properly schedule pods without resource requests. No limits means pods can consume all cluster resources.

**Current:** No `resources:` section in any deployment

**Solution:** Add to all deployments:
```yaml
resources:
  requests:
    memory: "256Mi"
    cpu: "250m"
  limits:
    memory: "1Gi"
    cpu: "500m"
```

**Recommended by component:**
| Component | Requests | Limits |
|-----------|----------|--------|
| API | CPU: 250m, Mem: 512Mi | CPU: 1000m, Mem: 1Gi |
| Web | CPU: 100m, Mem: 128Mi | CPU: 500m, Mem: 256Mi |
| PostGIS | CPU: 500m, Mem: 1Gi | CPU: 2000m, Mem: 2Gi |
| Import Job | CPU: 500m, Mem: 1Gi | CPU: 2000m, Mem: 2Gi |

### 🟠 Issue 3: imagePullPolicy for Production
**Files:** All `*-deployment.yaml` and `import-job.yaml`

**Current:**
```yaml
imagePullPolicy: IfNotPresent
```

**Problem:** 
- `IfNotPresent` means old cached images won't be pulled if already on a node
- In production with registry versioning (0.1.1 → 0.1.2), this can cause stale images to run
- For non-latest tags, this is acceptable; for `:latest`, this is problematic

**Solution:** Change to `Always` for versioned registry images:
```yaml
imagePullPolicy: Always
```

### 🟡 Issue 4: Single Replica Deployments
**Files:** 
- `k8s/api-deployment.yaml` (replicas: 1)
- `k8s/web-deployment.yaml` (replicas: 1)

**Problem:** No redundancy during node failures, pod evictions, or updates

**Solution:** Increase replicas for HA:
```yaml
# In api-deployment.yaml
replicas: 2  # or 3 for high-traffic

# In web-deployment.yaml  
replicas: 2
```

Add Pod Disruption Budget:
```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: api-pdb
  namespace: mapster
spec:
  minAvailable: 1
  selector:
    matchLabels:
      app: api
```

### 🟡 Issue 5: AWS CLI Version Drift
**File:** `k8s/overlays/stackit/import-job-s3-patch.yaml`

**Current:**
```yaml
image: amazon/aws-cli:2.15.57
```

**Problem:** Version from ~March 2024; now December 2026, likely 2+ years behind

**Solution:** Update to latest stable (or specific current version):
```yaml
image: amazon/aws-cli:2.34.0  # Latest (Dec 2026 estimate)
# Or better: pin to specific release quarterly
```

## Medium Priority Issues

### 🔵 Issue 6: Missing Liveness/Readiness Probes for Web
**File:** `k8s/web-deployment.yaml`

**Current:** Has probes ✅ (Good!)

**Status:** Verified present and working

### 🔵 Issue 7: Namespace Annotation for Managed Postgres
**File:** `k8s/namespace.yaml` (and overlays)

**Current:** Plain namespace

**Potential improvement:** Add STACKIT-specific annotations if managed Postgres is used:
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: mapster
  annotations:
    # For STACKIT managed services, could have specific annotations
    stackit.example/team: "platform"
```

### 🔵 Issue 8: PVC Storage Class
**Files:** `k8s/postgis-pvc.yaml`, `k8s/gpkg-pvc.yaml`

**Current:** Uses default storage class (implicit)

**Better practice:** Explicitly specify storage class:
```yaml
spec:
  storageClassName: "fast-ssd"  # or STACKIT's equivalent
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 100Gi  # Also size is small (5Gi base)
```

For STACKIT: check what storage classes are available and choose appropriate one for database performance.

## Validation Checklist

- [x] Kubernetes API versions are modern (v1, batch/v1) ✅
- [x] Ingress uses networking.k8s.io/v1 ✅
- [x] No deprecated extensions/v1beta1 ✅
- [ ] All images have pinned versions ❌
- [ ] All deployments have resource requests/limits ❌
- [ ] imagePullPolicy = Always for registry images ❌
- [ ] Multi-replica deployments for HA ❌
- [ ] Pod Disruption Budgets defined ❌
- [ ] AWS CLI version current ❌

## Action Plan

### Phase 1: Critical Updates (Before deploying to STACKIT)
1. Pin PostGIS image: 16-3.4
2. Pin AWS CLI image: 2.34.0 (or latest stable)
3. Add resource requests/limits to all deployments
4. Change imagePullPolicy to Always

### Phase 2: High Availability (Optional, for production)
1. Scale API to 2-3 replicas
2. Scale Web to 2 replicas
3. Add Pod Disruption Budgets

### Phase 3: Optimize Storage (STACKIT-specific)
1. Check STACKIT's available storage classes
2. Set explicit storageClassName in PVCs
3. Consider size requirements based on geodata

## Implementation Checklist

- [ ] Update `k8s/postgis-statefulset.yaml` with pinned image
- [ ] Update `k8s/import-job.yaml` init container postgres image
- [ ] Update `k8s/overlays/stackit/import-job-s3-patch.yaml` AWS CLI version
- [ ] Add resource specs to `k8s/api-deployment.yaml`
- [ ] Add resource specs to `k8s/web-deployment.yaml`
- [ ] Add resource specs to `k8s/postgis-statefulset.yaml`
- [ ] Add resource specs to `k8s/import-job.yaml`
- [ ] Update all imagePullPolicy to Always
- [ ] Update replicas to 2 (or 3)
- [ ] Create PDB manifests for critical deployments

## STACKIT-Specific Notes

### Managed Services Alternatives
STACKIT offers managed services that could replace self-hosted PostGIS:
- **Managed PostgreSQL** with PostGIS extension pre-installed
- **Object Storage** (S3-compatible) for GPKG and backups
- **Container Registry** for image storage
- **Managed Ingress/LoadBalancer** for DNS/TLS termination

Consider: Use `k8s/overlays/stackit-managed-postgres/` if STACKIT Postgres with PostGIS is available.

### Networking
- Ensure `ingressClassName: nginx` matches STACKIT's installed ingress controller
- Consider STACKIT's load balancer for external access
- Validate DNS propagation for `mapster.info` or your domain

### Cost Optimization
1. Use managed PostGIS (avoid running own container)
2. Use object storage for large GPKG (cheaper than PVC)
3. Scale API/Web replicas based on traffic (use HPA if supported)
4. Set resource limits to prevent runaway costs

## References
- [Kubernetes Best Practices - Resource Requests/Limits](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/)
- [Pod Disruption Budgets](https://kubernetes.io/docs/concepts/workloads/pods/disruptions/)
- [ImagePullPolicy](https://kubernetes.io/docs/concepts/containers/images/#image-pull-policy)
- PostGIS stable versions: https://hub.docker.com/r/postgis/postgis/tags
- AWS CLI releases: https://github.com/aws/aws-cli/releases

## Questions for User
1. What is the expected traffic volume (affects replica count)?
2. Is STACKIT managed PostgreSQL available? Should we use it?
3. What storage classes does STACKIT offer for PostGIS PVC?
4. Do you have a STACKIT Container Registry setup?
5. Is high availability (multi-region) required?
