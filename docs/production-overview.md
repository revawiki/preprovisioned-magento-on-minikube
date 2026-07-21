# Production Overview

This chart is shaped for Minikube on a single laptop. Below: what's cut for
that, and what real production infra needs instead.

## Minikube-driven trade-offs

**In-cluster NFS server.** Minikube's default storage class can't do
ReadWriteMany, so an in-cluster NFS server fakes it for shared media and
static content.
→ **Production:** delete it, use the cloud's native RWX class (EFS,
Filestore, Azure Files).

**`generated/code` stays local per pod**, not on the shared volume. It's
fully rebuildable from the image itself, and sharing it over NFS caused
real file errors during upgrades.
→ **Production:** bake it into the image at build time instead.

**Single-node MariaDB and OpenSearch.** No HA, no replicas.
→ **Production:** managed DB with a replica, and a real multi-node search
cluster or managed search service.

**`mode: developer`, not `production`.** Production mode has a known bug
here: it silently breaks admin login with no error logged. Developer mode
avoids it and login works correctly.
→ **Production:** needs more investigation before switching back - see
`docs/troubleshooting.md`.

**`useHttps: true` behind ngrok.** ngrok handles HTTPS publicly but talks
plain HTTP to the cluster internally. The ingress and web server are
configured to trust ngrok's forwarded headers, so Magento still generates
correct HTTPS links and redirects.
→ **Production:** same idea, just with a real ingress + cert-manager + a
real domain instead of ngrok.

**No autoscaling by default.**
→ **Production:** enable the HPA, tune thresholds from real load-test
data.

**Cron sidecar runs per web replica.** Wasteful at 2+ replicas, but not
incorrect (Magento's own locking prevents double-runs).
→ **Production:** standalone cron Deployment instead.

## Security hardening needed before real traffic

- **Secrets** are plain Kubernetes `Secret` objects, not encrypted at rest
  by default. → Vault, cloud secrets manager, or Sealed Secrets.
- **`image: latest`**, no scanning. → Pinned digests + CI vulnerability
  scanning.
- **NetworkPolicy has no egress restrictions.** Default-deny is ingress
  only. → Explicit egress policies per component.
- **NFS server is the only privileged container** in the stack, removed
  entirely once a managed RWX volume replaces it.

## Operational gaps

- **No backups.** A lost PVC or `minikube delete` loses data by design
  here. → Managed DB backups + Velero/cloud snapshots.
- **No multi-AZ.** Everything runs on one node. → Spread across zones if
  the business case justifies it.
- **No observability stack yet.** → Prometheus + Grafana for metrics, a
  log aggregator, alerting on the health endpoint.
- **No CI/CD yet.** → GitHub Actions, with hostname/config from Actions
  Variables and secrets from Actions Secrets.

## Summary

| Area | This repo | Real production |
|---|---|---|
| Shared storage | In-cluster privileged NFS | Cloud-native RWX (EFS/Filestore/Azure Files) |
| Database | Single-pod MariaDB | Managed or multi-node HA |
| Search | Single-node OpenSearch | Managed or multi-node with replicas |
| Deploy mode | `developer` (workaround) | `production`, once fixed |
| Public HTTPS | ngrok tunnel | Ingress + cert-manager + real DNS |
| Autoscaling | Disabled | HPA tuned from load-test data |
| Cron | Sidecar per web replica | Standalone Deployment |
| Secrets | Plain k8s `Secret` | Vault / cloud secrets manager |
| Image | `latest` tag | Pinned digest + scanning |
| Network egress | Unrestricted | Explicit egress policies |
| Backups | None | Managed DB backups + Velero |
| Observability | None yet | Prometheus + Grafana + log aggregation |
| CI/CD | Manual `scripts/` | GitHub Actions |
