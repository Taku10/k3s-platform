# K3s Platform

A self-hosted Kubernetes platform for deploying and managing personal projects on an OVH VPS.

K3s provides the Kubernetes cluster, Argo CD manages GitOps deployments, Traefik handles ingress, and cert-manager provisions TLS certificates.

## Stack

- K3s
- Argo CD
- Kargo
- Traefik
- cert-manager
- Prometheus
- Grafana
- Headlamp
- Kustomize
- GitHub Actions
- GitHub Container Registry

## Repository responsibility

This repository stores the desired state of applications and platform components running inside Kubernetes.

Linux host configuration, K3s installation and the initial Argo CD installation are maintained separately in [Taku10/ovh-infra](https://github.com/Taku10/ovh-infra). After Argo CD is running, this repository's root bootstrap Application registers the GitOps resources.

## Environments

Applications are separated with Kubernetes namespaces:

```text
k3s
├── argocd
├── monitoring
├── nonprod
└── prod
```

Nonproduction is used for validation before changes are promoted to production.

## Applications

### FairShare

FairShare uses a shared Kustomize base with production and nonproduction overlays:

```text
apps/fairshare/
├── base/
└── overlays/
    ├── nonprod/
    └── prod/
```

### Personal portfolio

The portfolio is deployed as a static Next.js export served by an unprivileged Nginx container:

```text
apps/portfolio/
├── base/
└── overlays/
    ├── nonprod/
    └── prod/
```

Endpoints:

- Production: `https://takunda.cloud`
- Nonproduction: `https://portfolio-nonprod.takunda.cloud`

Container images are published to GHCR using immutable full Git commit SHA tags.

### FruitKu

FruitKu is a containerized Next.js application deployed only to production for now:

```text
apps/fruitku/
├── base/
└── overlays/
    └── prod/
```

Endpoint: `https://fruitku.takunda.cloud`

The workload image is pinned by digest. Its server-only Stripe key is supplied through the `fruitku-runtime` Kubernetes Secret and is never stored in Git.

## Deployment flow

```text
Application source
       |
       v
GitHub Actions
       |
       v
GHCR image tagged with commit SHA
       |
       v
Kustomize environment overlay
       |
       v
Argo CD
       |
       v
K3s
```

## Bootstrap Argo CD applications

After Argo CD is installed, apply the root Application once:

```bash
kubectl apply -f argocd/bootstrap/root-application.yaml
```

The `platform-bootstrap` Application then manages the AppProjects and child Applications stored under `argocd/`. Future changes are synchronized from Git; child definitions do not need to be applied manually.

Verify the bootstrap:

```bash
kubectl get application platform-bootstrap -n argocd
kubectl get appprojects,applications -n argocd
```

## Networking

Public traffic follows this path:

```text
Internet
   |
   v
DNS
   |
   v
OVH VPS
   |
   v
Traefik
   |
   v
Kubernetes Service
   |
   v
Application Pod
```

TLS certificates are managed by cert-manager.

### Kargo dashboard

Open [Kargo](https://kargo.takunda.cloud) and sign in with your existing Kargo credentials.
The DNS A record for `kargo` must point to the Traefik public IP.
To restore the route after installing Kargo, run

```bash
kubectl apply -f ingress/kargo-ingress.yaml
kubectl -n kargo wait --for=condition=Ready certificate/kargo-tls --timeout=5m
curl -fsS https://kargo.takunda.cloud/ | grep '<title>Kargo</title>'
```

Traefik uses the Let's Encrypt certificate for browsers and validates the upstream
API against the CA in `kargo-api-cert`. The route only forwards to `kargo-api`.

## Documentation

- [Argo CD project and label conventions](docs/argocd-conventions.md)
- [FairShare delivery with Kargo](docs/kargo-fairshare.md)
- [Portfolio migration from Firebase Hosting to K3s](docs/migrations/portfolio-firebase-to-k3s.md)
- [Application monitoring](docs/monitoring.md)

## Current work

- Move Headlamp and monitoring installation into GitOps
- Add centralized logging
- Improve monitoring and alerting
- Add NetworkPolicies
- Improve secrets management
- Add backup and recovery procedures

## Goal

The goal is to build a small, production-minded platform for deploying multiple applications while developing practical experience with Kubernetes, GitOps, CI/CD, networking, monitoring and platform engineering.
