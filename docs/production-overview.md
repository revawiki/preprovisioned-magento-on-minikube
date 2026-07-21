# Production Overview

This chart is deliberately shaped for **Minikube on a single laptop**. Every
choice below trades production correctness for something that can be
demoed, torn down, and rebuilt in minutes on one machine with no cloud
account. This doc lists those trade-offs explicitly and what real production
infrastructure would use instead.

## What Minikube's constraints forced

### In-cluster NFS server instead of a managed RWX volume

`charts/magento/templates/nfs-server-deployment.yaml` runs an NFS server
**inside** the cluster (`itsthenetwork/nfs-server-alpine`, privileged,
`SYS_ADMIN` capability) purely so `pub/media`, `pub/static`, `var/`, and
`app/etc/{env,config}.php` can be a `ReadWriteMany` volume shared across web
replicas. Minikube's default storage class only provisions `ReadWriteOnce`
volumes, so without this there's no way to scale the web Deployment past one
replica and have every pod see the same media, static content, and config.

**Production replacement:** delete the NFS server entirely, point
`sharedStorage.storageClassName` at whatever the cloud provider's native RWX
class is — AWS EFS (`efs-sc`), GCP Filestore, Azure Files. No privileged
containers, no `SYS_ADMIN`, one less stateful thing to operate.

### `generated/code` is deliberately *not* on the shared volume

Multi-replica Magento normally raises the question of what has to be
shared across web pods versus what can stay per-pod — `generated/code`
(Magento's auto-generated interceptor/proxy classes) initially was
symlinked onto the same NFS-backed PVC as everything else above, on the
assumption that "shared by default" was the safe choice. In practice it
caused real, reproducible failures: NFS's metadata-operation handling for
the rapid create/delete-many-small-files churn this directory sees during
`module:enable`/`setup:upgrade`/`deploy:mode:set` regularly produced
`rmdir(...): Directory not empty` and `file can't be deleted` errors,
aborting the setup Job partway through.

The fix was to stop sharing it, not to work around the NFS errors:
`generated/code` is **100% deterministic output of the image's own source
plus its DI configuration** — every pod running the same image produces
byte-identical generated classes. There's no correctness reason for two
replicas to share it, only a (wrong) assumption that they needed to. It
now lives in each container's local writable layer, regenerated
independently per pod. In `mode: developer` (this repo's current mode —
see below) that regeneration happens lazily and transparently on first
use of each class, with no explicit build step required; a fresh pod's
first few requests populate its own local `generated/code` and every
request after that is served from it exactly as before.

**Production replacement:** in `mode: production`, this same reasoning
argues for baking `generated/code` (from `setup:di:compile`) directly into
the image at build time instead of relying on runtime generation at all —
strictly faster cold starts, and removes the class of bug above entirely
by construction rather than by exclusion from a shared volume.

### Single-node MariaDB and OpenSearch, no HA

`mariadb-statefulset.yaml` and `opensearch-statefulset.yaml` both run
`replicas: 1`. There's no primary/replica MariaDB topology, no OpenSearch
cluster (single-node "cluster" with no shard replicas), and a node
restart takes the database down with it.

**Production replacement:**
- MariaDB → a managed service (AWS RDS/Aurora MySQL-compatible, GCP Cloud
  SQL) with a read replica and automated failover, or a properly-operated
  Galera/Group Replication cluster if it must stay self-hosted.
- OpenSearch → a managed OpenSearch/Elasticsearch service, or a real
  multi-node cluster with dedicated master nodes and replica shards — a
  single node means a full re-index from scratch on any data loss.

### `mode: developer`, not `mode: production`

See [docs/troubleshooting.md](troubleshooting.md#admin-login-always-silently-fails-in-production-mode)
for the full diagnosis. In short: `setup:di:compile`'s compiled
interceptor map didn't include a mapping for
`Magento\Backend\Controller\Adminhtml\Auth\Login`, which silently disabled
the plugin that processes admin login credentials, with zero errors logged
anywhere. `mode: developer` resolves plugins dynamically at runtime instead
of trusting that static map, and login works correctly under it.

**This is not acceptable for real production traffic.** Developer mode skips
most caching layers Magento relies on for acceptable page-load times under
load, and disables some production hardening (verbose error output is
possible if `display_errors` isn't independently locked down — this repo's
`error_reporting`/`log_errors`/`display_errors` ini settings, see
Dockerfile, stay conservative regardless of Magento's own mode).

**What real production needs before switching back:** re-run
`setup:di:compile` with `bin/magento module:enable --all` guaranteed to have
run first (confirmed done in this repo's `entrypoint.sh` already), test
against a **stock** Magento 2.4.9 install with no custom module set to
determine if the interceptor gap is specific to this project's modules
(sample data, disabled 2FA modules) or a broader PHP 8.3 compatibility issue,
and file/search Adobe's Magento GitHub issues for the specific class before
assuming it's novel. Budget real investigation time for this — it consumed
significant effort in this project without a confirmed root cause, only a
confirmed working workaround.

### `useHttps: true` behind ngrok, and what it took to make that safe

ngrok terminates TLS publicly and forwards **plain HTTP** to the tunnel
target — Magento's Apache container never has a real TLS connection of its
own. `useHttps: true` (needed so Magento generates `https://` asset URLs
instead of triggering mixed-content blocks, and redirects `http` → `https`
per the assessment's requirement) only works safely because two things
were made to trust the `X-Forwarded-Proto: https` header ngrok sets on
every request:
1. The ingress-nginx controller's `use-forwarded-headers: "true"` config
   (patched onto its ConfigMap by `scripts/01-start-minikube.sh`) — without
   it, nginx overwrites `X-Forwarded-Proto` with its own connection's
   scheme (`http`, since that's the real minikube-tunnel↔ingress hop),
   discarding what ngrok actually sent.
2. Apache's `SetEnvIf X-Forwarded-Proto https HTTPS=on` (baked into the
   image, `docker/magento/Dockerfile`) — this is what makes PHP's
   `$_SERVER['HTTPS']` correctly reflect "the original client request was
   HTTPS" so Magento doesn't think every request is insecure and loop
   redirecting.

Skipping either one produces a real, reproducible infinite redirect loop —
confirmed directly (`curl` with and without `X-Forwarded-Proto: https`
both looping to the same `Location`) before landing on this fix. ngrok's
own certificate is a genuinely trusted one (not self-signed), so once
this trust chain is correct there's no browser warning and no corner cut
on the TLS itself — the gap versus real production is the **tunnel**, not
the certificate.

**Production replacement:** a real ingress controller with
[cert-manager](https://cert-manager.io/) issuing certificates from Let's
Encrypt (or an internal CA) against a real DNS name, instead of an ngrok
reserved domain — the `use-forwarded-headers` / `SetEnvIf` trust chain
above stays exactly the same, since cert-manager + ingress-nginx sets
`X-Forwarded-Proto` the same way.

### No autoscaling enabled by default

`magento.autoscaling.enabled` is `false`. A single web replica is enough to
prove the stack works; it is not enough to survive a real traffic spike or a
node failure without downtime.

**Production replacement:** enable the HPA
(`magento.autoscaling.enabled: true`), tune
`targetCPUUtilizationPercentage` and `minReplicas`/`maxReplicas` against real
load-test numbers rather than defaults, and pair it with the PodDisruptionBudget
already defined (`magento.podDisruptionBudget.minAvailable`) so a node drain
during a deploy doesn't take the last replica down mid-request.

### Cron sidecar runs per web replica

`magento-deployment.yaml` runs `magento-cron` as a sidecar container in the
same pod as `magento-web`. At `replicaCount > 1` that's multiple independent
`cron:run` loops firing on the same schedule. Magento's own DB-row locking
on `cron_schedule` prevents the same job from double-executing, so this is
wasteful rather than incorrect — but it's still worth fixing.

**Production replacement:** a separate `magento-cron` Deployment with
`replicas: 1`, decoupled entirely from the web tier's autoscaling.

## Security posture that needs hardening before real traffic

### Secrets: plain Kubernetes `Secret`, not a secrets manager

`magento-secrets` is created via `kubectl create secret generic
--from-env-file=.env` — base64-encoded, not encrypted at rest by default
(depends on the cluster's etcd encryption config, which Minikube doesn't
enable), and never rotated automatically.

**Production replacement:** a real secrets manager — HashiCorp Vault with
the Vault Agent Injector or CSI driver, AWS Secrets Manager / GCP Secret
Manager via the External Secrets Operator, or at minimum Sealed Secrets so
the encrypted form can live in git. Marketplace build-time keys
(`.env.build`) similarly belong in CI secrets (GitHub Actions
`secrets.MAGENTO_PUBLIC_KEY`/`secrets.MAGENTO_PRIVATE_KEY`), never checked
into any repo — already true here, `.env.build` is gitignored, but worth
stating as the target for the CI/CD phase.

### No image scanning, no pinned digests

`magento.image.tag: "latest"` and `pullPolicy: IfNotPresent` — fine for
fast local iteration, wrong for anything that needs reproducible deploys or
supply-chain guarantees.

**Production replacement:** version-pinned tags (e.g. `2.4.9-<build-sha>`)
or immutable digests (`image@sha256:...`), an image scanner in CI (Trivy,
Grype, or the registry's native scanning) gating pushes, and
`pullPolicy: Always` or digest pinning to guarantee what's running matches
what was scanned.

### NetworkPolicy is default-deny but not fully least-privilege

`k8s-networkpolicy.yaml` implements default-deny ingress plus explicit
allow rules per component (ingress-controller → web, web → mariadb, web →
opensearch, web → valkey). There's no **egress** restriction — any pod can
reach the internet or other namespaces outbound.

**Production replacement:** add egress NetworkPolicies scoped to exactly
what each component needs (DNS, and nothing else for the DB/cache tier;
DNS + the payment gateway/tax API/etc. for the web tier), and consider a
service mesh (Istio/Linkerd) if mTLS between services becomes a
requirement.

### Running as root anywhere

The NFS server container requires `SYS_ADMIN` and effectively root-level
kernel access — inherent to running an in-cluster NFS server, which is
itself a Minikube-only workaround (see above). Every other container in
this chart runs as the non-root `www-data`/`mysql`/`opensearch` user its
base image ships with by default.

**Production replacement:** eliminating the NFS server (via a managed RWX
volume) removes the only privileged container in the entire stack.

## Operational gaps

### No backups

Nothing in this repo backs up MariaDB data or the shared PVC. A `minikube
delete` or a lost PVC is unrecoverable data loss by design — acceptable for
a disposable demo environment, not for anything real.

**Production replacement:** managed database backups (automatic with
RDS/Cloud SQL), and for the RWX volume, either the cloud provider's native
snapshotting (EFS backup, Filestore snapshots) or an in-cluster tool like
Velero for full namespace/PV backup and restore drills.

### No multi-AZ / multi-region

Everything here runs on one Minikube node, which is one VM on one machine.

**Production replacement:** spread StatefulSet replicas and web replicas
across availability zones via pod anti-affinity / topology spread
constraints, and evaluate multi-region only if the business requirement
justifies the added complexity (most don't, initially).

### No observability stack yet

Explicitly deferred — see the main [README](../README.md)'s Known Issues.
Metrics, log aggregation, and alerting are not part of this delivery.

**Production replacement (planned, not yet built):** Prometheus + Grafana
for metrics (the `metrics-server` addon enabled by
`scripts/01-start-minikube.sh` only powers `kubectl top` / the HPA, it is
not a Prometheus replacement), a log aggregator (Loki, or the cloud
provider's native log sink) reading the same stdout/stderr streams this
project already routes all logs to (see the PHP `error_log = /dev/stderr`
change and Apache's existing log symlinks), and alerting on the health
check endpoint plus the metrics above.

### No CI/CD yet

Explicitly deferred — see the main README's Known Issues. Everything in
`scripts/` is a manual step today; the target is GitHub Actions running the
same steps, with `magento.hostname`/`magento.useHttps` sourced from
Actions **Variables** and the Marketplace keys from Actions **Secrets**, per
the split already documented in the README's Deploy section.

## Summary table

| Area | This repo (Minikube) | Real production |
|---|---|---|
| Shared storage | In-cluster privileged NFS server | Cloud-native RWX (EFS/Filestore/Azure Files) |
| Database | Single-pod MariaDB StatefulSet | Managed service or multi-node HA cluster |
| Search | Single-node OpenSearch | Managed service or multi-node cluster w/ replicas |
| Deploy mode | `developer` (documented workaround) | `production`, once the DI-compile gap is root-caused |
| Public HTTPS | ngrok tunnel | Ingress + cert-manager + real DNS |
| Autoscaling | Disabled | HPA tuned from load-test data |
| Cron | Sidecar per web replica | Standalone `replicas: 1` Deployment |
| Secrets | Plain k8s `Secret` | Vault / cloud secrets manager / Sealed Secrets |
| Image | `latest` tag | Pinned digest + CI vulnerability scanning |
| Network egress | Unrestricted | Explicit egress NetworkPolicies |
| Backups | None | Managed DB backups + Velero/cloud snapshots |
| Observability | None yet | Prometheus + Grafana + log aggregation |
| CI/CD | Manual `scripts/` | GitHub Actions, secrets/vars split as documented |
