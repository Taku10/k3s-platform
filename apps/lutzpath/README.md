# LutzPath on single-node k3s

LutzPath runs in the existing `nonprod` namespace. Its only Service is a private ClusterIP for Nginx. There is no Ingress, NodePort or external load balancer. The web container proxies to four .NET APIs over pod loopback. The ingress network policy allows only TCP 8080 to the pod from other pods.

## Open the web app

Run this from a machine with kubectl access to the cluster and leave it running.

```sh
kubectl -n nonprod port-forward --address 127.0.0.1 svc/lutzpath 3100:80
```

Open [the sign-in page](http://127.0.0.1:3100/account.html). Restart forwarding after the pod is replaced. If working remotely, use an SSH tunnel or IDE port forwarding to this loopback port. Use different hostnames for the Compose and Kubernetes sessions since cookies are shared across ports.

## Images and rollout

The build script exports the tracked application source from one exact Git revision and imports all five images into the node's containerd image store. It requires local Docker access and sudo for the k3s import. Run on the node from the platform repository root with the app checked out alongside it.

```sh
revision=$(git -C ../lutz-path rev-parse HEAD)
apps/lutzpath/import-images.sh ../lutz-path "$revision"
kubectl kustomize apps/lutzpath/overlays/nonprod | grep 'image:'
```

Set the shared revision in `overlays/nonprod/kustomization.yaml` to that full SHA. Import before promoting the manifest. The overlay uses `imagePullPolicy: Never`. Re-import if the node is rebuilt, an image is evicted, or the previous revision is missing before a rollback. Multi-node deployment would need distribution of the images and a storage migration.

Before GitOps adoption, seed the workload once with `kubectl apply -k apps/lutzpath/overlays/nonprod`. After the platform changes reach main, refresh the bootstrap allowlist by running `kubectl apply -f argocd/bootstrap/root-application.yaml` once. The bootstrap Application can then register the project and the child Application. Manage subsequent changes through Git and check the rollout.

```sh
kubectl -n argocd get application lutzpath-nonprod
kubectl -n nonprod rollout status deployment/lutzpath
kubectl -n nonprod get pods,svc,pvc -l app.kubernetes.io/name=lutzpath
kubectl -n nonprod logs deployment/lutzpath -c jobs --tail=50
```

## Data and recovery

Keep one replica and the Recreate strategy. SQLite migrations run on startup. The 5 GiB local-path claim contains separate service directories for databases and uploaded documents plus shared session keys. This installation starts empty and has no access to Docker Compose volumes. Employer discovery runs automatically. AI generation and Google Sheets sync remain unconfigured.

The claim survives pod replacement. Argo CD pruning and deletion are disabled on the claim. Deleting the PVC manually or deleting the namespace can destroy the data. Local storage does not protect against node loss. Before upgrading, arrange a maintenance window, pause automatic reconciliation, stop the writer and take an encrypted off-node backup of the entire volume including documents and key files. Restore the complete backup with the matching app version if a schema rollback is necessary.
