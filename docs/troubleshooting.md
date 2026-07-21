# Troubleshooting

This doc walks through the five troubleshooting scenarios from the
assessment brief (Section 5), each with the systematic investigation path
and the exact commands for this project's specific topology. Where a
scenario was actually hit while building this stack (not staged), that's
called out explicitly with the real root cause and fix — the rest are
written as "if this happens, here's how you'd narrow it down," per the
brief's own instruction that not every scenario needs to be deliberately
reproduced, but the investigation method has to be concrete.

Two things about this project's architecture matter for reading all five
scenarios below:

- **Apache + mod_php, not nginx + PHP-FPM.** `docker/magento/Dockerfile`
  runs `php:8.3-apache`. The brief allows this ("serta PHP-FPM bila
  arsitektur Anda memisahkannya" — only if your architecture separates
  them) — there's no separate PHP-FPM process/pod to check the health of;
  Apache's own worker processes serve PHP directly. Anywhere the brief's
  phrasing assumes a PHP-FPM tier, read it as "the Apache/mod_php process
  inside `magento-web`."
- **The request path is:** client → ngrok (public TLS termination) →
  `minikube tunnel` (binds host 80/443 → the ingress controller's Service)
  → `ingress-nginx-controller` → `magento-web` Service (ClusterIP) →
  `magento-web` pod (Apache/mod_php on port 8080).

## Scenario 1 — HTTP 502

**Investigation path, hop by hop:**

1. **Tunnel/reverse proxy** — is `minikube tunnel` actually running, and is
   `ngrok http` actually connected? `ERR_NGROK_3200` ("endpoint offline")
   at the browser means the problem is here, before it ever reaches the
   cluster — nothing below this point matters yet. Confirm with:
   ```
   curl -H "Host: <your-domain>" http://localhost/
   ```
   If that works but the public URL doesn't, the cluster is healthy and
   the problem is the tunnel.

2. **Ingress** — is the Ingress resource pointed at the right Service/port?
   ```
   kubectl get ingress -n magento
   kubectl describe ingress magento -n magento
   ```

3. **Service → Pod (endpoints)** — does the Service actually have a
   backend? An empty `ENDPOINTS` list is what turns an otherwise-normal
   request into a 502/503 at the ingress layer:
   ```
   kubectl get endpoints -n magento magento-web
   ```

4. **Pod / web server** — is the pod actually `Running` and `Ready`, and is
   Apache listening on the port the Service expects?
   ```
   kubectl get pods -n magento -l app.kubernetes.io/component=web
   kubectl exec -n magento <pod> -c magento-web -- curl -s -o /dev/null -w "%{http_code}\n" http://localhost:8080/health_check.php
   ```

5. **Ingress controller logs** — the single most useful signal for
   distinguishing *why* it's a 502:
   ```
   kubectl logs -n ingress-nginx -l app.kubernetes.io/component=controller --tail=100
   ```
   - `connect() failed (111: Connection refused)` → wrong port, or nothing
     listening in the container yet (still starting).
   - `upstream timed out` → the app accepted the connection but never
     responded — a slow/hung PHP request, not a routing problem.
   - `upstream sent too big header while reading response header from
     upstream` → not a connectivity problem at all, see below.

**Real example hit in this project:** exactly the third case above.
Magento's admin responses (large `Content-Security-Policy-Report-Only`
header, several cookies) exceeded nginx-ingress's default 4k proxy buffer.
Diagnosed by reading the ingress controller's own log line verbatim rather
than guessing from the browser's generic 502 page. Fixed with ingress
annotations in `values.yaml`:
```yaml
nginx.ingress.kubernetes.io/proxy-buffer-size: "128k"
nginx.ingress.kubernetes.io/proxy-buffers-number: "4"
```

## Scenario 2 — HTTP 503

A 503 from nginx-ingress specifically means it reached the Service but
had **no healthy endpoint** to send the request to — this is a readiness
problem, not an application error.

**Investigation path:**

1. **Endpoints empty?** Same check as above — if `kubectl get endpoints -n
   magento magento-web` shows no addresses, every pod behind that Service
   is currently failing its readiness probe (or the Service's
   `selector` doesn't match any pod's labels — check both).

2. **Why is the pod not ready?**
   ```
   kubectl describe pod -n magento <pod>
   ```
   Look at the `Readiness` probe results in the Events section — this
   project's readiness probe hits `GET /health_check.php`
   (`charts/magento/templates/magento-deployment.yaml`,
   `magento.probes.readiness` in `values.yaml`). That endpoint is
   **deliberately dumb** — it returns `200 OK` unconditionally
   (`docker/magento/health_check.php`) without checking DB or search
   engine connectivity. That's a conscious trade-off: a real DB hiccup
   marking every web pod simultaneously not-ready would take the whole
   site offline via 503s instead of degrading gracefully (Magento itself
   returns a 500 for DB-dependent pages while the rest of the site still
   serves). It also means **a 503 here is never caused by MariaDB or
   OpenSearch** in this deployment — those failures surface as Magento
   500s instead. If you need probe-level DB awareness, that's the
   trade-off to revisit deliberately, not by accident.

3. **Still starting, not actually broken?** The init container
   (`wait-for-setup`) blocks the main container from starting until the
   setup Job's marker file exists on the shared volume — a pod that's
   `0/2 Running` isn't unhealthy, it's waiting on first install. Check:
   ```
   kubectl get pods -n magento -l app.kubernetes.io/component=web
   kubectl logs -n magento <pod> -c wait-for-setup
   ```

4. **Magento's own maintenance mode** — a 503 can also come from Magento
   itself, not the probe/Service layer, if maintenance mode was left on
   (e.g. an interrupted deploy):
   ```
   kubectl exec -n magento <pod> -c magento-web -- php bin/magento maintenance:status
   ```

## Scenario 3 — Pod OOMKilled

**Recognizing it:**
```
kubectl get pod -n magento <pod> -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason}'
```
`OOMKilled` with exit code `137` confirms the kernel's cgroup OOM killer
ended the container for exceeding its memory **limit** — distinct from a
PHP-level `Fatal error: Allowed memory size exhausted`, which is
`memory_limit` (a PHP-internal cap) being hit and is recoverable per-request,
not a container kill.

**Reading what happened before the kill:**
```
kubectl logs -n magento <pod> -c magento-web --previous
kubectl describe pod -n magento <pod>
```
`--previous` is required — the current container's log buffer starts fresh
after the restart; whatever was happening at the moment of the kill only
exists in the previous container's log.

**Request vs. limit, and why it matters here specifically:**
`charts/magento/values.yaml` sets `magento.resources`:
```yaml
requests: { cpu: 250m, memory: 768Mi }
limits:   { cpu: "1",  memory: 1536Mi }
```
The **request** is what the scheduler uses to place the pod (guaranteed
floor); the **limit** is the hard ceiling the kernel enforces. A pod can
run comfortably above its request for a long time and still get OOMKilled
the moment it crosses the limit — request headroom doesn't protect against
that.

**The PHP-FPM-worker-count equivalent for this project's mod_php setup:**
the brief specifically asks about "dampak jumlah PHP-FPM worker terhadap
penggunaan memory" (the effect of worker count on memory usage) — with
Apache prefork + mod_php (this project's setup, no separate FPM pool),
the equivalent lever is `MaxRequestWorkers`/`ServerLimit` in Apache's
prefork MPM config: each concurrent Apache worker embeds its own PHP
interpreter and can individually approach `memory_limit` (set to `2G` in
this image's `docker/magento/Dockerfile`, sized for `setup:di:compile`
and `sampledata:deploy` at build/install time, not tuned for steady-state
serving). **This is a real, currently-unaddressed tension worth surfacing
in review:** a handful of concurrent heavy requests (e.g. large admin grid
exports) could each approach 2G, and Apache's default prefork worker count
is high enough that several of them at once would blow well past the
1536Mi container limit long before any single request hits its own
`memory_limit` ceiling. Production fix: lower `memory_limit` for the
runtime web container specifically (separate from the CLI/install-time
value), and cap `MaxRequestWorkers` to a number where
`MaxRequestWorkers × realistic-per-worker-memory` stays under the
container limit with headroom.

## Scenario 4 — Database pod deleted

This is the one the brief requires demonstrating live in the demo session
(Section 3.4). MariaDB runs as a StatefulSet
(`charts/magento/templates/mariadb-statefulset.yaml`) specifically so this
recovers cleanly:

```
kubectl get pvc -n magento
kubectl delete pod magento-mariadb-0 -n magento
kubectl get pods -n magento -w
```

**Why this recovers instead of losing data:** a StatefulSet's
`volumeClaimTemplate` binds a stable PVC name (`data-magento-mariadb-0`)
to the ordinal `-0` pod identity. Deleting the pod only deletes the
compute; Kubernetes recreates a pod with the *same* identity, which
re-mounts the *same* PVC — the actual data lives on the PV backing that
claim, untouched by the pod's lifecycle. Confirm before/after with a row
count that would only be non-zero if data truly persisted:
```
kubectl exec -n magento magento-mariadb-0 -- mariadb -u root -p"$DB_ROOT_PASSWORD" \
  -e "SELECT COUNT(*) FROM magento.catalog_product_entity;"
```

**What to check if it *doesn't* recover cleanly:**
```
kubectl get pvc -n magento
kubectl get pv
kubectl describe pvc data-magento-mariadb-0 -n magento
```
A PVC stuck `Pending` after the pod recreates points at the storage class
or provisioner, not MariaDB itself — on this Minikube setup, MariaDB uses
the default `standard` storage class directly (not the NFS-backed one;
NFS here is scoped only to Magento's own RWX needs — media, static
content, generated code — see `docs/production-overview.md`), so a stuck
MariaDB PVC would point at Minikube's own default provisioner, not the
custom NFS server.

## Scenario 5 — Search engine unhealthy

```
kubectl exec -n magento magento-opensearch-0 -- curl -s "http://localhost:9200/_cluster/health?pretty"
```
or, matching the brief's exact suggested form, from any pod that can reach
the ClusterIP Service:
```
kubectl exec -n magento <any-pod> -- curl -s "http://magento-opensearch:9200/_cluster/health?pretty"
```
Status `green`/`yellow` is healthy for this single-node deployment (`yellow`
is *expected* here — see below); `red` means at least one primary shard is
unassigned.

```
kubectl logs -n magento magento-opensearch-0 --tail=100
kubectl describe pod -n magento magento-opensearch-0
```

**Impact on Magento specifically:** OpenSearch backs full-text catalog
search and the catalog search index (`Magento_OpenSearch`/`catalogsearch`
indexer). With it unhealthy, `php bin/magento indexer:reindex` for the
search-dependent indexers fails or hangs, and storefront search returns
errors or stale/empty results — but browsing by category and viewing
individual products still works, since that path is DB-backed, not
search-engine-backed. That distinction (search-only failure vs. total
outage) is itself a useful diagnostic signal.

**`yellow`, not `green`, is the expected steady state here, and that's
itself worth being able to explain:** this is a **single-node** OpenSearch
(`opensearch.persistence`/`replicas: 1` in `values.yaml`, no dedicated
master nodes) — a deliberate Minikube-scope simplification (see
`docs/production-overview.md`). OpenSearch's default index settings
request one replica shard per primary; with only one node, those replicas
can never be assigned anywhere, which OpenSearch correctly reports as
`yellow` (not `red` — the *primary* shards are all fine, data isn't at
risk from *this*, but there's no redundancy if the single node is lost).

**Real gotcha hit in this project, worth checking first:** OpenSearch
requires the host kernel's `vm.max_map_count` to be at least `262144`
(default ~65530) — below that it crash-loops on startup rather than
degrading, which would show as the pod never reaching `Running` at all
rather than a cluster-health problem:
```
minikube ssh -- sudo sysctl -w vm.max_map_count=262144
```
This is host-kernel-global, not per-pod or per-node-in-cluster, and on
Docker Desktop's WSL2 backend specifically it does **not** persist across
a WSL2/Docker Desktop/Windows restart — `scripts/01-start-minikube.sh`
sets it on every run for exactly this reason.

## Other real bugs hit while building this, for context

The five scenarios above are the graded ones. A number of other real,
non-staged bugs came up while getting this stack working in the first
place — Helm namespace-adoption errors, a Composer `|| true` masking a
real build failure, a Magento session-handler config value that silently
fell back to file-based sessions with zero errors logged, and a
production-mode Magento DI-compilation gap that silently disabled the
admin login plugin. None of them map to the five scenarios above, so
they're not duplicated here — `docs/production-overview.md`'s "known
limitations" framing covers the ones still open (particularly `mode:
developer` instead of `production`).
