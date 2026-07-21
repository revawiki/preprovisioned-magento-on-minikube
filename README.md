# Magento Open Source on Minikube

This project was created as a technical assessment case study: deploy
Magento Open Source on Minikube, secure and operate its stateful
components (MariaDB, OpenSearch, Valkey), and expose the storefront and
admin panel to the public internet over HTTPS — reachable from a real
browser, not just `kubectl port-forward` or the Minikube IP.

**Status: core objective met and live-tested end-to-end** — storefront,
admin login, catalog with sample data, session persistence, and public
HTTPS access via ngrok all verified working. Observability and CI/CD are
explicitly deferred; see [Known Issues](#known-issues-limitations-and-assumptions)
and [docs/production-overview.md](docs/production-overview.md).

## Getting Started

These instructions will get the stack running on Minikube on your own
machine (or a fresh Linux box) for demo and testing purposes.
`scripts/` wraps every step below into a runnable script — the commands
are shown inline too, so you can see exactly what each script does before
running it.

### Prerequisites

None of these are scripted by this repo — a single install script can't
reliably cover Docker Desktop's GUI installer, a Bash script not running
natively in PowerShell, and WSL vs. native Linux all wanting different
install paths. Have these working, verified by the command shown, before
you continue.

1. Docker (Desktop on Windows/Mac, Engine on Linux) — used here: Desktop
   29.x / Engine 28.5.\
   [Docker Install](https://docs.docker.com/get-docker/) — verify with
   `docker info`

2. Minikube — used here: v1.38.1.\
   [Minikube Install](https://minikube.sigs.k8s.io/docs/start/) — verify
   with `minikube version`

3. kubectl — used here: 1.36.x.\
   [kubectl Install](https://kubernetes.io/docs/tasks/tools/) — verify
   with `kubectl version --client`

4. Helm — used here: 3.x.\
   [Helm Install](https://helm.sh/docs/intro/install/) — verify with
   `helm version`

5. ngrok — used here: v3.x. Only needed for public HTTPS access; the
   default local flow below doesn't require it.\
   [ngrok Download](https://ngrok.com/download) — verify with
   `ngrok version`

6. A free Magento Marketplace account (required by Adobe to pull Magento
   packages via Composer — nothing to do with this repo, every Magento
   install needs this).\
   [Create Access Keys](https://marketplace.magento.com/customer/accessKeys/)

#### Known gotcha: OpenSearch and `vm.max_map_count`

OpenSearch requires the host kernel's `vm.max_map_count` to be at least
`262144` (default is usually 65530) — it crash-loops below that.
`scripts/01-start-minikube.sh` sets this, but it's worth knowing about
directly:

```
$ minikube ssh -- sudo sysctl -w vm.max_map_count=262144
```

This is a **host-kernel-global** setting, not per-container and not
per-Minikube-node. On Docker Desktop's WSL2 backend specifically, it's
scoped to the whole WSL2 VM, so it does **not** persist across a VM/host
restart (`wsl --shutdown`, a full Docker Desktop restart, a Windows
reboot) — even though it does survive a plain `minikube delete` + `start`
on an already-running host. If OpenSearch crash-loops after a reboot,
re-run the command above first.\
Source: [OpenSearch — Important settings](https://docs.opensearch.org/docs/1.2/opensearch/install/important-settings/), [error log reference](https://opensearch.org/blog/error-logs/error-log-max-virtual-memory-areas-vm-max_map_count-is-too-low/).

### Installing and Running the Stack

1. Clone this repository into your machine.
   ```
   $ git clone <this-repo-url>
   $ cd magento-minikube
   ```

2. Start Minikube and enable the addons this chart needs.
   ```
   $ ./scripts/01-start-minikube.sh
   ```
   or manually:
   ```
   $ minikube start --driver=docker --cpus=4 --memory=6000mb --kubernetes-version=stable
   $ minikube addons enable ingress
   $ minikube addons enable metrics-server
   $ minikube ssh -- sudo sysctl -w vm.max_map_count=262144
   ```

3. Get your Magento Marketplace access keys (see Prerequisites above).
   Copy `.env.build.example` to `.env.build` and fill in the real keys —
   `.env.build` is gitignored, never commit it. This file is scoped to
   build-time credentials only, separate from the `.env` used later for
   runtime Secrets — the Marketplace keys aren't referenced by anything
   running in the cluster, so they don't belong in the same file as the
   ones that are.
   ```
   $ cp .env.build.example .env.build    # then edit .env.build with real keys
   $ ./scripts/02-build-image.sh
   ```
   This builds against Minikube's own Docker daemon (no registry push
   needed) and includes Magento's official sample data (products,
   categories, CMS content) so the storefront isn't empty on first login —
   see `docker/magento/Dockerfile`'s `sampledata:deploy` step. Expect this
   to take several minutes; it's a full `composer create-project` plus
   sample data media downloads.

   Prebuilt image available on Docker Hub if you'd rather skip building
   locally: `ragsfire/magento-minikube:latest`.

4. Create the namespace and the credentials Secret. Copy `.env.example`
   to `.env` and fill in real values first — `.env` is gitignored, never
   commit it.
   ```
   $ cp .env.example .env    # then edit .env with real passwords
   $ ./scripts/03-create-secrets.sh
   ```

5. Deploy the chart.
   ```
   $ ./scripts/04-deploy.sh
   ```
   First install takes a while — the setup Job runs `setup:install`,
   enables the sample data modules, static content deploy, and reindex all
   in one pass before any web pod is allowed to start serving (see
   `docker/magento/entrypoint.sh` and
   `charts/magento/templates/magento-setup-job.yaml`). `helm install --wait`
   does **not** track this Job's completion (it's a plain Job, not a Helm
   hook) — the web Deployment's own init container is what actually gates
   traffic; see [docs/troubleshooting.md](docs/troubleshooting.md) if
   you're unsure whether it's actually done.

6. Access it. The default `magento.hostname` is `localhost` — no ngrok
   account needed for local testing.
   ```
   $ ./scripts/05-tunnel-local.sh
   ```
   Leave that running in its own terminal (needs admin/elevated rights to
   bind port 80), then open `http://localhost/` for the storefront and
   `http://localhost/<admin path>` for the admin panel — the admin path is
   `magento.admin.path` in `charts/magento/values.yaml`, deliberately
   non-default per spec 3.6.

### Pre-steps for Public HTTPS Access

The local flow above is HTTP-only, matching a purely local demo. For a
real public HTTPS URL:

1. Sign up free at [ngrok](https://dashboard.ngrok.com/signup), then get
   your authtoken from
   [the ngrok dashboard](https://dashboard.ngrok.com/get-started/your-authtoken)
   — your own account, not something this repo handles. Copy
   `.env.ngrok.example` to `.env.ngrok` and fill it in — `.env.ngrok` is
   gitignored, never commit it — or run `ngrok config add-authtoken
   <your-token>` yourself once; either way it ends up in ngrok's own
   `ngrok.yml`, never in this repo.
2. Reserve a free static domain at
   [ngrok's domains page](https://dashboard.ngrok.com/domains) so the
   public URL survives tunnel restarts.
3. Point the deployment at it and start both tunnels (needs an
   admin/elevated terminal for `minikube tunnel`):
   ```
   $ ./scripts/06-tunnel-public.sh <your-name>.ngrok-free.app
   ```
   or manually:
   ```
   $ helm upgrade magento charts/magento -n magento \
       --set magento.hostname=<your-name>.ngrok-free.app \
       --set magento.useHttps=true \
       --wait
   $ minikube tunnel &
   $ ngrok http --url=https://<your-name>.ngrok-free.app 80
   ```
   `helm upgrade` re-runs the setup Job, which re-points Magento's stored
   base URL at the new hostname via `setup:store-config:set` (no data
   loss, no reinstall — see the entrypoint script's upgrade path).
   `magento.useHttps: true` makes Magento generate `https://` URLs and
   redirect `http` → `https`, matching what actually reaches the browser
   through ngrok — this only works because `scripts/01-start-minikube.sh`
   already configured the ingress controller to trust the
   `X-Forwarded-Proto` header ngrok sets; see
   [docs/troubleshooting.md](docs/troubleshooting.md) if you're setting
   this up on a cluster that skipped that step.

For CI/CD-driven deploys, the same `magento.hostname`/`magento.useHttps`
values are meant to come from GitHub Actions repo **Variables**
(`vars.MAGENTO_HOSTNAME`, non-sensitive, not `secrets.*`) rather than
being hardcoded — not yet wired up in this repo (see Known Issues below).
Same split applies to the Marketplace keys from step 3: in CI they'd come
from `secrets.MAGENTO_PUBLIC_KEY`/`secrets.MAGENTO_PRIVATE_KEY` (genuinely
sensitive, unlike the hostname) injected directly by the runner — `.env.build`
is a local-only convenience, never the CI path.

## Verifying the Deployment

```
$ kubectl get pods,svc,ingress,pvc -n magento
$ kubectl logs -n magento -f job/$(kubectl get jobs -n magento -l app.kubernetes.io/component=setup -o jsonpath='{.items[-1:].metadata.name}')
$ curl -o /dev/null -s -w "%{http_code}\n" http://localhost/
```

## Cleanup

```
$ ./scripts/cleanup.sh          # uninstalls the release, deletes the namespace, leaves Minikube running
$ ./scripts/cleanup.sh --full   # also runs 'minikube delete'
```
or manually:
```
$ helm uninstall magento -n magento
$ kubectl delete namespace magento
$ minikube delete    # only if you want to tear down the cluster entirely
```

## Known Issues, Limitations, and Assumptions

- **`magento.mode: developer`, not `production`.** `setup:di:compile`'s
  compiled interceptor map is missing a mapping for the admin login
  controller in this environment, which silently disables the plugin that
  processes login credentials — no errors logged anywhere, page renders
  fine, credentials are just never read. Root-caused down to the exact
  compiled data structure responsible; not yet resolved to run cleanly
  under `production` mode. Full diagnosis and reproduction steps in
  [docs/troubleshooting.md](docs/troubleshooting.md#admin-login-always-silently-fails-in-production-mode),
  production-mode implications in
  [docs/production-overview.md](docs/production-overview.md).
- **Single-node MariaDB/OpenSearch** — no HA, a deliberate Minikube-scope
  simplification. See production-overview.md for the managed-service
  replacement.
- **In-cluster NFS server runs privileged** (`SYS_ADMIN`, required by
  kernel NFS) — exists only to fake a managed RWX volume on Minikube;
  deleted entirely on real cloud infra in favor of EFS/Filestore/Azure
  Files.
- **CI/CD and observability dashboards are not yet in this repo** —
  explicitly deferred so the core deployment objective could ship first;
  see production-overview.md for the planned shape of both.
- **Cron sidecar runs per web replica** — at 2+ replicas that's multiple
  independent `cron:run` loops; Magento's own DB-row locking on
  `cron_schedule` prevents double-execution, but it's wasteful. Production
  fix: cron as its own `replicas: 1` Deployment, decoupled from the web
  tier's scaling.
- **No automated backups** for MariaDB or the shared PVC — a lost volume is
  unrecoverable data loss by design in this disposable demo setup.
- A full list of every bug hit and fixed while building this — Helm
  chart/adoption gotchas, Docker build failures, probe timeouts, static
  asset/`.htaccess` loss, the session-handler and DI-compile bugs above,
  and the diagnostic techniques used for each — is in
  [docs/troubleshooting.md](docs/troubleshooting.md).

#### Expected visual

_(screenshot of the storefront + admin panel, added once the stack is up)_

## Built With

* [Magento Open Source](https://business.adobe.com/products/magento/open-source.html) — the e-commerce application being deployed.
* [Minikube](https://minikube.sigs.k8s.io/) for the local Kubernetes cluster.
* [Helm](https://helm.sh/) for packaging the Kubernetes resources.
* [MariaDB](https://mariadb.org/) as the application database.
* [OpenSearch](https://opensearch.org/) as the catalog search engine.
* [Valkey](https://valkey.io/) for session storage, cache, and full-page cache — Adobe Commerce 2.4.9's supported backend (Redis was dropped after 2.4.7).
* [ngrok](https://ngrok.com/) for public HTTPS exposure without a static IP or domain.

## Credits

* [OpenSearch documentation](https://docs.opensearch.org/) for the `vm.max_map_count` requirement referenced above.
* [Adobe Commerce documentation](https://experienceleague.adobe.com/en/docs/commerce-operations) for the Valkey CLI flag reference and 2.4.9 system requirements.

##### Question/Inquiries
If you have any question regarding the repo, feel free to e-mail me at reva.wiki@gmail.com. Thank you.
