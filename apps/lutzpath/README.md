# LutzPath on single-node k3s

Traefik routes [the sign-in page](https://lutzpath-nonprod.takunda.cloud/account.html) to the Nginx ClusterIP in `nonprod`. Nginx adds Secure, HttpOnly and SameSite=Strict to the session cookie and proxies requests to four .NET APIs on pod loopback. Only port 8080 accepts traffic from other pods. This is a public hostname. Use test data.

## Access and checks

Point the `lutzpath-nonprod` A record under `takunda.cloud` at the cluster's public IPv4 address. Allow inbound HTTP and HTTPS. The `letsencrypt-prod` issuer uses HTTP-01. Wait for Ready before signing in through the public hostname.

```sh
kubectl -n nonprod get certificate lutzpath-nonprod-tls
kubectl -n nonprod get challenges
kubectl -n nonprod rollout status deployment/lutzpath
kubectl -n nonprod get pods,svc,pvc -l app.kubernetes.io/instance=lutzpath-nonprod
kubectl -n nonprod logs deployment/lutzpath -c jobs --tail=50
```

The [Grafana dashboard](https://grafana.takunda.cloud/d/lutzpath-nonprod) tracks availability, restarts, backup age, Traefik requests and latency, memory and CPU. Direct port forwards bypass Traefik metrics. For local access run the following on the machine running your browser, or forward the loopback port over SSH.

```sh
kubectl -n nonprod port-forward --address 127.0.0.1 svc/lutzpath 3100:80
```

Open [the local sign-in page](http://localhost:3100/account.html). Restart forwarding after a pod replacement. Cookies are shared across ports, so use a separate browser profile if Compose is running too.

## First deployment and releases

1. For a new cluster, provision the backup recipient below. Import the pinned application revision on the k3s node from the platform repository root with Docker access, sudo and a sibling app checkout.

   ```sh
   revision=$(awk -F'"' '/newTag: &revision/ {print $2}' apps/lutzpath/overlays/nonprod/kustomization.yaml)
   apps/lutzpath/import-images.sh ../lutz-path "$revision"
   kubectl kustomize apps/lutzpath/overlays/nonprod | grep 'image:'
   ```

   The initial deployment uses node-local images with IfNotPresent. Re-import if these images are evicted before the first promotion.

2. Merge the platform branch into main first. On a fresh bootstrap, apply `kubectl apply -f argocd/bootstrap/root-application.yaml`. Check `kubectl -n argocd get applications lutzpath-nonprod lutzpath-delivery monitoring-config`. Allow Argo CD to manage the workload after adoption.
3. Merge the application workflow into main. Successful checks enable publishing to GHCR on main. Each release uses one full app commit SHA. CI pushes the frontend last so that Kargo discovers a release only after the four API pushes succeed.
4. Check that Kargo can discover the frontend and that the node can pull all five images. Until the first publish or if the packages are private, GHCR may return DENIED. See below for private access.
5. Run `kubectl -n kargo port-forward svc/kargo-api 8080:443`. In the [Kargo UI](https://localhost:8080), select project `lutzpath`, choose the matching Freight and promote to `nonprod`. Promotion is manual. Expect a brief interruption while the single pod is replaced.

```sh
kubectl -n lutzpath get warehouses,freight,stages,promotions
kubectl -n argocd get application lutzpath-nonprod -o jsonpath='{.spec.source.kustomize.images}'
kubectl -n nonprod rollout status deployment/lutzpath
kubectl -n nonprod get deploy lutzpath -o jsonpath='{.spec.template.spec.containers[*].image}'
```

Kargo [updates the Argo CD Application](https://docs.kargo.io/user-guide/reference-docs/promotion-steps/argocd-update/) directly. The bootstrap preserves its Kustomize overrides. Git still controls the manifests on main. Recreating the child Application loses the overrides, so record the deployed SHA for recovery and re-promote it after rebuilding. For a schema-compatible rollback, promote the previous Freight.

### Private GHCR packages

Use a dedicated read-only package account with access to the five images. Keep credentials outside Git. Run the following in Bash with the correct kubectl context. The token goes to kubectl on stdin.

```bash
(
  set -euo pipefail
  read -rp 'Package reader username? ' reader
  read -rsp 'GitHub read:packages token? ' token
  echo
  printf %s "$token" | kubectl -n lutzpath create secret generic lutzpath-ghcr \
    --from-literal=repoURL=ghcr.io/taku10/lutzpath-frontend \
    --from-literal=username="$reader" --from-file=password=/dev/stdin \
    --dry-run=client -o yaml | kubectl apply --server-side -f -
  kubectl -n lutzpath label secret lutzpath-ghcr kargo.akuity.io/cred-type=image --overwrite
  auth=$(printf '%s:%s' "$reader" "$token" | base64 | tr -d '\n')
  printf '{"auths":{"ghcr.io":{"auth":"%s"}}}' "$auth" | \
    kubectl -n nonprod create secret generic lutzpath-ghcr \
      --type=kubernetes.io/dockerconfigjson --from-file=.dockerconfigjson=/dev/stdin \
      --dry-run=client -o yaml | kubectl apply --server-side -f -
)
```

For private pulls, add `imagePullSecrets: [{name: lutzpath-ghcr}]` under `spec.template.spec` in `apps/lutzpath/base/deployment.yaml` through Git before promoting. Keep this credential scoped to the LutzPath pod. Check the Kargo Warehouse again after it refreshes.

## Backups and recovery

Keep one replica and Recreate. SQLite migrations run at startup. The 5 GiB local-path claim holds four databases, uploaded documents and shared session keys. Compose data is separate. Employer discovery runs automatically. AI generation and Google Sheets sync require separate configuration.

On a new installation only, create a recovery key once. Keep the private key in protected storage outside the cluster. Only the public certificate is mounted into the backup pod. Reuse the original recipient when rebuilding.

```bash
(
  set -eu
  umask 077
  dir="$HOME/.local/share/lutzpath-recovery"
  mkdir -p "$dir"
  test ! -e "$dir/private.pem" && test ! -e "$dir/recipient.pem" || exit 1
  openssl req -x509 -newkey rsa:4096 -nodes -days 3650 -subj '/CN=LutzPath Backup/' \
    -keyout "$dir/private.pem" -out "$dir/recipient.pem"
  kubectl -n nonprod create configmap lutzpath-backup-recipient --from-file="$dir/recipient.pem"
)
```

At 03:15 UTC the CronJob takes online SQLite snapshots, runs integrity checks, and encrypts the databases, documents and keys with OpenSSL CMS and AES-256-GCM. Each database has its own snapshot time. Pause writes for a consistent cross-service migration checkpoint. The last seven successful archives, including manual runs, share a separate 10 GiB local-path PVC. Watch disk capacity as uploads grow. Both volumes are on the same node. Copy encrypted archives off-site and store the recovery key separately. Argo CD pruning is disabled for both claims. Deleting the namespace can still destroy them.

```sh
job=lutzpath-backup-$(date -u +%s)
kubectl -n nonprod create job "$job" --from=cronjob/lutzpath-backup
kubectl -n nonprod wait --for=condition=complete "job/$job" --timeout=31m
kubectl -n nonprod logs "job/$job"
```

On the node, locate the encrypted archives and copy the chosen one to protected storage.

```sh
pv=$(kubectl -n nonprod get pvc lutzpath-backups -o jsonpath='{.spec.volumeName}')
folder=$(kubectl get pv "$pv" -o jsonpath='{.spec.hostPath.path}{.spec.local.path}')
sudo ls -lh "$folder"
```

On a trusted recovery machine set `archive` to the copied file path. Decrypt in a private directory and only extract after authentication succeeds.

```sh
umask 077
restore=$(mktemp -d)
openssl cms -decrypt -binary -inform DER -in "${archive:?Choose a backup}" \
  -inkey "$HOME/.local/share/lutzpath-recovery/private.pem" -out "$restore/state.tar.gz" &&
  tar -xzf "$restore/state.tar.gz" -C "$restore"
```

Check all four databases with SQLite `PRAGMA integrity_check` and inspect the documents and keys before cutover. Pause app reconciliation and backups, stop the writer, preserve the existing state and restore the four service directories and `keys` to an empty volume with UID/GID 1654. Start the matching app revision and verify sign-in and document access before resuming reconciliation and backups. Securely dispose of plaintext recovery files afterwards.
