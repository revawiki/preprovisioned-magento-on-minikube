# Troubleshooting

Systematic investigation steps and relevant commands for the five scenarios
in the assessment brief. Request path: client → ngrok (public TLS) →
`minikube tunnel` → ingress-nginx → `magento-web` Service → `magento-web`
pod (Apache + mod_php, no separate PHP-FPM tier).

## Scenario 1: HTTP 502

1. Tunnel/proxy: is `minikube tunnel` and `ngrok http` actually running?
   ```
   curl -H "Host: <your-domain>" http://localhost/
   ```
   Works locally but not publicly → problem is the tunnel, not the cluster.

2. Ingress:
   ```
   kubectl get ingress -n magento
   kubectl describe ingress magento -n magento
   ```

3. Service → Pod endpoints (empty = no healthy backend):
   ```
   kubectl get endpoints -n magento magento-web
   ```

4. Pod / web server:
   ```
   kubectl get pods -n magento -l app.kubernetes.io/component=web
   kubectl exec -n magento <pod> -c magento-web -- curl -s -o /dev/null -w "%{http_code}\n" http://localhost:8080/health_check.php
   ```

5. Ingress controller logs: distinguishes the actual cause:
   ```
   kubectl logs -n ingress-nginx -l app.kubernetes.io/component=controller --tail=100
   ```
   - `connect() failed (Connection refused)` → wrong port, or app not
     listening yet.
   - `upstream timed out` → app accepted but never responded.
   - `upstream sent too big header` → response headers exceed the proxy
     buffer, not a connectivity issue at all.

## Scenario 2: HTTP 503

A 503 from nginx-ingress means it reached the Service but had no healthy
endpoint. That's a readiness problem, not an application error.

1. Endpoints empty?
   ```
   kubectl get endpoints -n magento magento-web
   ```
2. Why not ready:
   ```
   kubectl describe pod -n magento <pod>
   ```
   Check the readiness probe results in Events.
3. Still starting? The `wait-for-setup` init container blocks the main
   container until the setup Job's marker exists:
   ```
   kubectl logs -n magento <pod> -c wait-for-setup
   ```
4. Magento maintenance mode:
   ```
   kubectl exec -n magento <pod> -c magento-web -- php bin/magento maintenance:status
   ```
5. Database or search engine down: check DB/search connectivity directly
   (see Scenarios 4 and 5); a 503 at the ingress layer won't come from
   this on its own, but a degraded app can still fail readiness.

## Scenario 3: Pod OOMKilled

Recognize it:
```
kubectl get pod -n magento <pod> -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason}'
```
`OOMKilled` + exit code `137` = container exceeded its memory **limit**.

Read what happened before the kill (current container's logs start fresh
after restart):
```
kubectl logs -n magento <pod> -c magento-web --previous
kubectl describe pod -n magento <pod>
```

**Request vs. limit:** request is what the pod is guaranteed; limit is the
hard cap. A pod can run fine for a while and still get OOMKilled the
moment it crosses the limit.

**Worker count matters too:** each concurrent PHP worker uses its own
memory. Too many busy workers at once can exceed the container's memory
limit even if no single request is doing anything wrong.

## Scenario 4: Database pod deleted

Required to demonstrate live in the demo session:
```
kubectl get pvc -n magento
kubectl delete pod magento-mariadb-0 -n magento
kubectl get pods -n magento -w
```

MariaDB runs as a StatefulSet with its own persistent volume. Deleting the
pod only deletes the running container; the new pod comes back with the
same volume attached, so the data is still there. Confirm:
```
kubectl exec -n magento magento-mariadb-0 -- mariadb -u root -p"$DB_ROOT_PASSWORD" \
  -e "SELECT COUNT(*) FROM magento.catalog_product_entity;"
```

If it doesn't recover cleanly, check the PVC/PV, not MariaDB itself:
```
kubectl get pvc -n magento
kubectl get pv
kubectl describe pvc data-magento-mariadb-0 -n magento
```

## Scenario 5: Search engine unhealthy

```
kubectl exec -n magento magento-opensearch-0 -- curl -s "http://localhost:9200/_cluster/health?pretty"
```
`green`/`yellow` is healthy here (`yellow` is expected on a single node -
there's nowhere to put a replica shard, but the data itself is fine).
`red` means real trouble.

```
kubectl logs -n magento magento-opensearch-0 --tail=100
kubectl describe pod -n magento magento-opensearch-0
```

**Impact on Magento:** catalog search and the search indexer depend on
OpenSearch; browsing by category and viewing individual products don't
(DB-backed, not search-backed) - useful for narrowing down whether it's
actually a search-engine problem or something else.

**Check first:** OpenSearch requires the host kernel's `vm.max_map_count`
≥ `262144` or it crash-loops on startup rather than degrading gracefully -
that shows up as the pod never reaching `Running`, not as a cluster
health issue:
```
minikube ssh -- sudo sysctl -w vm.max_map_count=262144
```
