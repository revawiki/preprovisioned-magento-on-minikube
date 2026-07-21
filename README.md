# Magento Open Source on Minikube

Technical assessment case study: deploy Magento Open Source on Minikube,
secure and operate its stateful components (MariaDB, OpenSearch, Valkey),
and expose the storefront and admin panel publicly over HTTPS.

## Architecture

![Architecture diagram](docs/diagram/architecture-diagram.svg)

## Prerequisites

Verify each with the command shown before continuing: none of these are
scripted by this repo.

1. Docker (Desktop on Windows/Mac, Engine on Linux): `docker info`
2. Minikube: `minikube version`
3. kubectl: `kubectl version --client`
4. Helm: `helm version`
5. ngrok (only for public HTTPS access): `ngrok version`
6. A free [Magento Marketplace account](https://marketplace.magento.com/customer/accessKeys/) - every Magento install needs this to pull packages via Composer.

#### Known gotcha: OpenSearch and `vm.max_map_count`

OpenSearch needs the host kernel's `vm.max_map_count` at `262144`+ (default
is usually ~65530) or it crash-loops. `scripts/01-start-minikube.sh` sets
this, but it's host-kernel-global - on Docker Desktop's WSL2 backend it
does **not** survive a WSL2/Docker Desktop/Windows restart, so re-run it
if OpenSearch crash-loops after a reboot:
```
$ minikube ssh -- sudo sysctl -w vm.max_map_count=262144
```

## Installing and Running the Stack

`scripts/` wraps every step below into a runnable script.

1. Clone this repo.

2. Start Minikube and enable required addons:
   ```
   $ ./scripts/01-start-minikube.sh
   ```

3. Copy `.env.build.example` → `.env.build`, fill in your Marketplace keys
   (gitignored, never commit it), then build the image:
   ```
   $ ./scripts/02-build-image.sh
   ```
   Includes Magento's official sample data so the storefront isn't empty.
   Takes several minutes. Prebuilt image available on Docker Hub:
   `ragsfire/magento-minikube:latest`.

4. Copy `.env.kube.example` → `.env.kube`, fill in real passwords
   (gitignored), then create the namespace and secrets:
   ```
   $ ./scripts/03-create-secrets.sh
   ```

5. Deploy:
   ```
   $ ./scripts/04-deploy.sh
   ```
   First install takes a while: the setup Job runs `setup:install`,
   static content deploy, and reindex before any web pod serves traffic.

6. Access locally at `http://localhost/` (storefront) and
   `http://localhost/<admin path>` (admin, see `magento.admin.path` in
   `charts/magento/values.yaml`):
   ```
   $ ./scripts/05-tunnel-local.sh
   ```
   `values.yaml`'s committed `magento.hostname`/`useHttps` already point at
   a live ngrok domain - for pure local testing first, override both:
   `helm upgrade magento charts/magento -n magento --set magento.hostname=localhost --set magento.useHttps=false`.

## Public HTTPS Access

1. Sign up free at [ngrok](https://dashboard.ngrok.com/signup), copy
   `.env.ngrok.example` → `.env.ngrok`, fill in your authtoken (gitignored).
2. Reserve a free static domain at [ngrok's domains page](https://dashboard.ngrok.com/domains).
3. Run (needs an admin/elevated terminal):
   ```
   $ ./scripts/06-tunnel-public.sh <your-name>.ngrok-free.app
   ```
   This starts `minikube tunnel` + `ngrok http` together, points the
   release at your domain, and sets `useHttps=true`. HTTP requests
   redirect to HTTPS automatically.

#### Evidence

Storefront and admin dashboard, live via the public ngrok URL:

![Storefront](docs/evidence/storefront.png)
![Admin dashboard](docs/evidence/admin-dashboard.png)

## Verifying the Deployment

```
$ kubectl get pods,svc,ingress,pvc -n magento
$ kubectl logs -n magento -f job/$(kubectl get jobs -n magento -l app.kubernetes.io/component=setup -o jsonpath='{.items[-1:].metadata.name}')
$ curl -o /dev/null -s -w "%{http_code}\n" http://localhost/
```

## Cleanup

```
$ ./scripts/cleanup.sh          # uninstalls the release, deletes the namespace
$ ./scripts/cleanup.sh --full   # also runs 'minikube delete'
```

## Known Issues, Limitations, and Assumptions

- **`magento.mode: developer`, not `production`.** Production mode has a
  bug here that silently breaks admin login. Worked around, not yet fully
  fixed - see [docs/production-overview.md](docs/production-overview.md).
- **Single-node MariaDB/OpenSearch**, no HA, a deliberate Minikube-scope
  simplification.
- **In-cluster NFS server runs privileged**, exists only to fake a
  managed RWX volume on Minikube; replaced by AWS EFS/GCP Filestore/Azure Files
  on real cloud infra.
- **Cron sidecar runs per web replica**, wasteful but not incorrect at
  2+ replicas (Magento's own DB locking prevents double-execution).
  Production fix: standalone `replicas: 1` cron Deployment.
- **No automated backups** for MariaDB or the shared PVC.
- Full troubleshooting walkthrough (the assessment's 5 scenarios):
  [docs/troubleshooting.md](docs/troubleshooting.md). Production
  trade-offs: [docs/production-overview.md](docs/production-overview.md).

## Built With

* [Magento Open Source](https://business.adobe.com/products/magento/open-source.html)
* [Minikube](https://minikube.sigs.k8s.io/)
* [Helm](https://helm.sh/)
* [MariaDB](https://mariadb.org/)
* [OpenSearch](https://opensearch.org/)
* [Valkey](https://valkey.io/) - session storage, cache, full-page cache (Adobe Commerce 2.4.9's supported backend since Redis was dropped after 2.4.7)
* [ngrok](https://ngrok.com/) - public HTTPS exposure

##### Questions
reva.wiki@gmail.com
