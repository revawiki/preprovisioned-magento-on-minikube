# Magento Open Source on Minikube

This project was originally created for a technical assessment case study: deploy Magento Open Source on Minikube, apply viable security practices, operate its stateful components (MariaDB, OpenSearch, Valkey), and expose the storefront and admin panel publicly over HTTPS.

## Architecture

![Architecture diagram](docs/diagram/architecture-diagram.svg)

## Getting Started

These instructions will get the stack running on Minikube on your own machine (or a fresh Linux box) for demo and testing purposes. `scripts/` wraps every step below into a runnable script.

### Prerequisites

Verify each with the command shown before continuing - none of these are scripted by this repo.

1. Install Docker (Desktop on Windows/Mac, Engine on Linux) if it hasn't been installed on your machine and run it.\
   [Docker Install](https://docs.docker.com/get-docker/) - verify with `docker info`

2. Install Minikube.\
   [Minikube Install](https://minikube.sigs.k8s.io/docs/start/) - verify with `minikube version`

3. Install kubectl.\
   [kubectl Install](https://kubernetes.io/docs/tasks/tools/) - verify with `kubectl version --client`

4. Install Helm.\
   [Helm Install](https://helm.sh/docs/intro/install/) - verify with `helm version`

5. Install ngrok, only needed for public HTTPS access.\
   [ngrok Download](https://ngrok.com/download) - verify with `ngrok version`

6. Create a free [Magento Marketplace account](https://marketplace.magento.com/customer/accessKeys/) - every Magento install needs this to pull packages via Composer.

#### Known gotcha: OpenSearch and `vm.max_map_count`

OpenSearch needs the host kernel's `vm.max_map_count` at `262144`+ (default is usually ~65530) or it crash-loops. `scripts/01-start-minikube.sh` sets this, but it's host-kernel-global - on Docker Desktop's WSL2 backend it does **not** survive a WSL2/Docker Desktop/Windows restart, so re-run it if OpenSearch crash-loops after a reboot.
```
$ minikube ssh -- sudo sysctl -w vm.max_map_count=262144
```

### Installing and Running the Stack

1. **Clone the repository.**
   ```
   $ git clone <this-repo-url>
   $ cd magento-minikube
   ```

2. **Start Minikube and enable required addons.**
   ```
   $ ./scripts/01-start-minikube.sh
   ```

3. **Build the app image.** Copy `.env.build.example` to `.env.build`, then fill in your Magento Marketplace keys.
   ```
   $ cp .env.build.example .env.build
   $ nano .env.build   # fill in MAGENTO_PUBLIC_KEY / MAGENTO_PRIVATE_KEY
   $ ./scripts/02-build-image.sh
   ```
   Includes Magento's official sample data so the storefront isn't empty. Takes several minutes. Prebuilt image also available on Docker Hub: `ragsfire/magento-minikube:latest`.

4. **Create the namespace and secrets.** Copy `.env.kube.example` to `.env.kube`, then fill in real passwords.
   ```
   $ cp .env.kube.example .env.kube
   $ nano .env.kube   # fill in admin/db/valkey passwords
   $ ./scripts/03-create-secrets.sh
   ```

5. **Deploy the chart.**
   ```
   $ ./scripts/04-deploy.sh
   ```
   First install takes a while: the setup Job runs `setup:install`, static content deploy, and reindex before any web pod serves traffic.

6. **Access it locally.** Storefront at `http://localhost/`, admin at `http://localhost/<admin path>` (see `magento.admin.path` in `charts/magento/values.yaml`).
   ```
   $ ./scripts/05-tunnel-local.sh
   ```
   `values.yaml`'s committed `magento.hostname`/`useHttps` already point at a live ngrok domain - for pure local testing first, override both: `helm upgrade magento charts/magento -n magento --set magento.hostname=localhost --set magento.useHttps=false`.

### Public HTTPS Access

1. Sign up free at [ngrok](https://dashboard.ngrok.com/signup), get your authtoken, then copy `.env.ngrok.example` to `.env.ngrok` and fill it in.
   ```
   $ cp .env.ngrok.example .env.ngrok
   $ nano .env.ngrok   # fill in NGROK_AUTHTOKEN
   ```
2. Reserve a free static domain at [ngrok's domains page](https://dashboard.ngrok.com/domains).
3. Run this (needs an admin/elevated terminal):
   ```
   $ ./scripts/06-tunnel-public.sh <your-name>.ngrok-free.app
   ```
   This starts `minikube tunnel` and `ngrok http` together, points the release at your domain, and sets `useHttps=true`. HTTP requests redirect to HTTPS automatically.

#### Expected visual

Storefront and admin dashboard, live via the public ngrok URL:

![Storefront](docs/evidence/storefront.png)
![Admin dashboard](docs/evidence/admin-dashboard.png)

### Verifying the Deployment

```
$ kubectl get pods,svc,ingress,pvc -n magento
$ kubectl logs -n magento -f job/$(kubectl get jobs -n magento -l app.kubernetes.io/component=setup -o jsonpath='{.items[-1:].metadata.name}')
$ curl -o /dev/null -s -w "%{http_code}\n" http://localhost/
```

### Cleanup

```
$ ./scripts/cleanup.sh          # uninstalls the release, deletes the namespace
$ ./scripts/cleanup.sh --full   # also runs 'minikube delete'
```

## Extra Documentation

- Full troubleshooting walkthrough for the 5 assessment scenarios: [docs/troubleshooting.md](docs/troubleshooting.md).
- Production trade-offs: [docs/production-overview.md](docs/production-overview.md).

## Built With

* [Magento Open Source](https://business.adobe.com/products/magento/open-source.html) for the e-commerce application being deployed.
* [Minikube](https://minikube.sigs.k8s.io/) for the local Kubernetes cluster.
* [Helm](https://helm.sh/) for packaging the Kubernetes resources.
* [MariaDB](https://mariadb.org/) as the application database.
* [OpenSearch](https://opensearch.org/) as the catalog search engine.
* [Valkey](https://valkey.io/) for session storage, cache, and full-page cache.
* [ngrok](https://ngrok.com/) for public HTTPS exposure without a static IP or domain.

## Credits

* [OpenSearch documentation](https://docs.opensearch.org/) for the `vm.max_map_count` requirement.
* [Adobe Commerce documentation](https://experienceleague.adobe.com/en/docs/commerce-operations) for 2.4.9 system requirements and CLI reference.

##### Questions / Inquiries
If you have any question regarding the repo, feel free to e-mail me at reva.wiki@gmail.com. Thank you.
