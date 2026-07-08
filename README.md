# Wazuh Homelab Deployment with Tailscale Access — 2026

Deploy Wazuh (indexer, master/worker managers, dashboard) on a local
Kubernetes cluster and reach the dashboard, agent enrollment, agent
reporting, and API over your tailnet.

---

## Architecture

```
  Your Tailnet
  ┌────────────────────────────────────────────────────────────────────┐
  │                                                                    │
  │   Any machine on your tailnet                                      │
  │  ┌─────────────────────────────────────────────────────────────┐   │
  │  │  Browser         → wazuh-dashboard:443  (HTTPS, valid cert) │   │
  │  │  Wazuh agent      → wazuh-master:1515   (authd registration)│   │
  │  │  Wazuh agent      → wazuh-workers:1514  (event reporting)   │   │
  │  │  API client       → wazuh-master:55000  (Wazuh API)         │   │
  │  └─────────────────────────────────────────────────────────────┘   │
  │           │                    │                    │              │
  │           ▼                    ▼                    ▼              │
  │  ┌──────────────────┐  ┌─────────────────┐  ┌─────────────────┐    │
  │  │ wazuh-dashboard  │  │  wazuh-master   │  │  wazuh-workers  │    │
  │  │ (Ingress, L7)    │  │  (Tailscale L3) │  │  (Tailscale L3) │    │
  │  └────────┬─────────┘  └───────┬─────────┘  └────────┬────────┘    │
  │           │ TLS re-terminated  │ DNAT straight to Service's own    │
  │           │ (Let's Encrypt)    │ ports (no proxying)               │
  │           ▼                    ▼                     ▼             │
  │  ┌──────────────────┐  ┌─────────────────┐  ┌──────────────────┐   │
  │  │ svc/dashboard    │  │  svc/wazuh      │  │ svc/wazuh-workers│   │
  │  │ :443             │  │ :55000 :1515    │  │ :1514            │   │
  │  └────────┬─────────┘  └───────┬─────────┘  └────────┬─────────┘   │
  │           │                    │                     │             │
  │           ▼                    ▼                     ▼             │
  │  ┌──────────────────┐  ┌─────────────────┐  ┌──────────────────┐   │
  │  │ Dashboard        │  │ wazuh-manager-  │  │ wazuh-manager-   │   │
  │  │ Deployment       │  │ master STS      │  │ worker STS       │   │
  │  └──────────────────┘  └────────┬────────┘  └─────────┬────────┘   │
  │                                 └──────────┬──────────┘            │
  │                                            ▼                       │
  │                                   ┌─────────────────┐              │
  │                                   │  wazuh-indexer  │              │
  │                                   │  STS            │              │
  │                                   └─────────────────┘              │
  │                                                                    │
  │                    Kubernetes Cluster (namespace: wazuh)           │
  └────────────────────────────────────────────────────────────────────┘
```

**How access works:**
- The **dashboard** is exposed through a Tailscale **Ingress**
  (`ingressClassName: tailscale`): the operator's proxy terminates TLS
  with a Let's Encrypt certificate for
  `wazuh-dashboard.<tailnet>.ts.net`, so browsers trust it without any
  self-signed-cert warning. On the internal hop the proxy speaks HTTPS to
  the dashboard pod's self-signed cert (unverified — fine, it never
  leaves the cluster). This requires MagicDNS **and** the tailnet
  **HTTPS Certificates** feature (Step 2d).
- The **agent/API Services** (`wazuh`, `wazuh-workers`) are annotated with
  `tailscale.com/expose: "true"` and a `tailscale.com/hostname`. This is
  Tailscale's Layer 3 exposure mechanism — it DNATs tailnet traffic
  straight to the Service's existing ports. An Ingress can't carry these:
  it only fronts HTTPS on 443, while Wazuh agents and the API speak raw
  TCP on `1514`/`1515`/`55000`.
- The Tailscale Kubernetes operator provisions one proxy pod per Ingress /
  exposed Service (in the `tailscale` namespace).

---

## MagicDNS Hostnames (after setup)

| Service | Tailscale hostname | Port(s) | Used by |
|---|---|---|---|
| Dashboard | `wazuh-dashboard.<tailnet>.ts.net` | `443` (HTTPS, Let's Encrypt) | you (browser) |
| Wazuh master | `wazuh-master.<tailnet>.ts.net` | `1515` (authd), `55000` (API) | agents (enrollment), API clients |
| Wazuh workers | `wazuh-workers.<tailnet>.ts.net` | `1514` | agents (event reporting) |

---

## Versions

| Component | Version |
|---|---|
| Wazuh indexer / manager / dashboard | `4.14.5` |
| Tailscale Kubernetes operator | `v1.98.4` (Helm chart `tailscale-operator-1.98.4`) |
| Kubernetes (tested) | `v1.33` |

> The Wazuh `4.14.5` images on Docker Hub are multi-arch (`amd64` +
> `arm64`), so this deployment runs on Raspberry Pi / ARM nodes as well as
> x86.

---

## File Layout

```
wazuh-kubernetes-homelab/
├── README.md                                 ← this file
├── cleanup.md                                ← teardown steps
├── wazuh/
│   ├── kustomization.yml                     ← base resources, secrets, configmaps
│   ├── certs/
│   │   ├── indexer_cluster/generate_certs.sh ← indexer cluster certs
│   │   └── dashboard_http/generate_certs.sh  ← dashboard HTTPS cert
│   ├── secrets/                              ← credentials (change the defaults!)
│   ├── wazuh_managers/                       ← master/worker STS + Services
│   └── indexer_stack/                        ← indexer STS, dashboard Deployment
└── envs/local-env/
    ├── kustomization.yml                     ← overlay: Ingress + patches below
    ├── storage-class.yaml                    ← provisioner for this cluster
    ├── indexer-resources.yaml                ← indexer STS: 1 replica, resource limits
    ├── wazuh-master-resources.yaml           ← master STS resource limits
    ├── wazuh-worker-resources.yaml           ← worker STS: 1 replica, resource limits
    ├── dashboard-tailscale.yaml              ← Tailscale Ingress for svc/dashboard
    ├── wazuh-master-tailscale.yaml           ← annotates svc/wazuh
    └── wazuh-workers-tailscale.yaml          ← annotates svc/wazuh-workers
```

> The generated `*.pem` certificates are gitignored — every fresh clone
> must run the generation scripts in Step 3 before deploying.

---

## Prerequisites

- Kubernetes cluster already deployed, with at least 2 CPU / 3Gi memory / 2Gi
  storage available for Wazuh (on top of whatever else the cluster runs).
- `kubectl` (with kustomize support, i.e. `kubectl apply -k`), `helm` 3.x,
  and `openssl` on the machine you deploy from.
- A Tailscale account with admin access to the tailnet (to edit ACLs and
  create an OAuth client).
- A default-capable StorageClass provisioner (e.g. `rancher.io/local-path`)
  — see Step 5.

---

## Step 1 — Clone this repository

```bash
git clone https://github.com/vin-ediezca/wazuh-kubernetes-homelab.git
cd wazuh-kubernetes-homelab
```

---

## Step 2 — Tailscale Kubernetes operator

> **Already running the operator** (e.g. for a monitoring stack)? Skip
> 2b–2d — but you still need **2a**: the Wazuh ports must be allowed in
> your ACL grants, or the dashboard will load while agent enrollment,
> reporting, and the API silently time out.

### 2a — Prepare the tailnet ACL

In the [Tailscale admin console → Access Controls](https://login.tailscale.com/admin/acls),
make sure the operator tags exist and the Wazuh ports are granted:

```jsonc
{
  "tagOwners": {
    "tag:k8s-operator": [],
    "tag:k8s":          ["tag:k8s-operator"],
  },
  "grants": [
    {
      "src": ["autogroup:member"],
      "dst": ["tag:k8s"],
      // 443   = dashboard (HTTPS)
      // 1514  = agent event reporting (workers)
      // 1515  = agent enrollment / authd (master)
      // 55000 = Wazuh API (master)
      "ip":  ["tcp:443", "tcp:1514", "tcp:1515", "tcp:55000"],
    },
  ],
}
```

> If your tailnet still uses the default "allow all" policy, no grant
> change is needed — only the `tagOwners` entries. If you previously
> added a grant limited to `tcp:443` (typical for an Ingress-only setup),
> extend it with `1514`, `1515`, and `55000` as above.

Machines running Wazuh agents must also be allowed by `src` — adjust
`autogroup:member` if your agents run on tagged (non-user) devices.

### 2b — Create an OAuth client

In [Settings → OAuth clients](https://login.tailscale.com/admin/settings/oauth),
generate a client with:

- **Devices → Core**: Read & Write, tag `tag:k8s`
- **Keys → Auth Keys**: Read & Write, tag `tag:k8s`

Copy the client ID and secret.

### 2c — Install the operator

```bash
helm repo add tailscale https://pkgs.tailscale.com/helmcharts
helm repo update
helm upgrade --install tailscale-operator tailscale/tailscale-operator \
  --namespace tailscale --create-namespace \
  --set-string oauth.clientId="<OAUTH_CLIENT_ID>" \
  --set-string oauth.clientSecret="<OAUTH_CLIENT_SECRET>" \
  --wait
```

The default install watches all namespaces, so it will pick up the `wazuh`
namespace without extra configuration.

### 2d — Enable MagicDNS + HTTPS certificates and verify

Under [DNS settings](https://login.tailscale.com/admin/dns), enable
**MagicDNS** (gives the proxies their `.ts.net` hostnames) and **HTTPS
Certificates** (lets the operator provision the Let's Encrypt certificate
served by the dashboard Ingress). Then confirm the operator is up:

```bash
kubectl get pods -n tailscale
```

```
NAME                        READY   STATUS    RESTARTS   AGE
operator-5854755d7c-r2fnj   1/1     Running   0          1m
```

---

## Step 3 — Generate SSL certificates

Generate certs for the indexer cluster:

```bash
wazuh/certs/indexer_cluster/generate_certs.sh
```

Generate the dashboard's HTTPS certificate (self-signed — required because
`server.ssl.enabled: true` in
`wazuh/indexer_stack/wazuh-dashboard/dashboard_conf/opensearch_dashboards.yml`;
your browser never sees this cert, since the Tailscale Ingress
re-terminates TLS with its Let's Encrypt one):

```bash
wazuh/certs/dashboard_http/generate_certs.sh
```

These are consumed by the `secretGenerator` entries `indexer-certs` and
`dashboard-certs` in `wazuh/kustomization.yml`. Kustomize appends a hash
of the cert content to the Secret names, so the workloads automatically
roll when certs change.

> **Re-deploying over an existing installation?** Regenerating certs
> creates a new CA. That's fine — the indexer, managers, and dashboard all
> receive the new CA together and restart in a rolling fashion — but expect
> a few minutes of downtime. Old hashed `-certs-*` Secrets are left
> behind; delete them if you want a tidy namespace.

---

## Step 4 — Change the default credentials

The Secrets in `wazuh/secrets/` contain base64-encoded passwords — and
base64 is **encoding, not encryption**: anyone who can read this
repository can read every password in it. Change them before first
deploy, and if you publish this repository, either keep the real secret
files out of git (gitignore them and commit templates instead) or rotate
every password afterwards. The agent enrollment password in particular
defaults to the literal string `password`.

Encode a new password:

```bash
echo -n '<NewPassword>' | base64
```

Paste the output into the `password` (or `authd.pass` / `key`) field of:

- `wazuh/secrets/wazuh-api-cred-secret.yaml` — Wazuh API user (`wazuh-wui`)
- `wazuh/secrets/wazuh-authd-pass-secret.yaml` — agent enrollment password
  (default: `password`)
- `wazuh/secrets/wazuh-cluster-key-secret.yaml` — manager cluster key
- `wazuh/secrets/indexer-cred-secret.yaml` — indexer `admin` user (also
  your dashboard browser login)
- `wazuh/secrets/dashboard-cred-secret.yaml` — internal `kibanaserver`
  user (dashboard ↔ indexer)

The **indexer users** (`admin`, `kibanaserver`) are special: their
passwords are validated against bcrypt hashes in
`wazuh/indexer_stack/wazuh-indexer/indexer_conf/internal_users.yml`, so
the hash there must be updated to match the secret. Generate the hash
inside the indexer image (after first deploy, or with `docker run`):

```bash
kubectl exec -it wazuh-indexer-0 -n wazuh -- /bin/bash
export JAVA_HOME=/usr/share/wazuh-indexer/jdk
bash /usr/share/wazuh-indexer/plugins/opensearch-security/tools/hash.sh
```

Paste the resulting hash into the matching user in `internal_users.yml`,
then re-apply and restart the consumers:

```bash
kubectl apply -k envs/local-env/
kubectl rollout restart deploy/wazuh-dashboard -n wazuh
kubectl delete pod -n wazuh wazuh-manager-master-0 wazuh-manager-worker-0
```

Full procedure: [Wazuh Kubernetes configuration docs](https://documentation.wazuh.com/current/deployment-options/deploying-with-kubernetes/kubernetes-conf.html).
If you skip this step, at least treat the deployment as
compromised-by-default and keep it tailnet-only.

---

## Step 5 — Match the StorageClass provisioner to your cluster

```bash
kubectl get sc
```

Edit `envs/local-env/storage-class.yaml` and set `provisioner:` to whatever
your `kubectl get sc` output shows (e.g. `rancher.io/local-path` for a
k3s/Rancher-provisioned cluster, `microk8s.io/hostpath` for microk8s).

---

## Step 6 — Deploy

```bash
kubectl apply -k envs/local-env/
```

This creates the `wazuh` namespace and all resources: the indexer
StatefulSet, master/worker manager StatefulSets, the dashboard Deployment,
their Services, the dashboard's Tailscale Ingress, and the Tailscale
exposure annotations on `wazuh` and `wazuh-workers`.

> Applying on top of an already-running Wazuh deployment is safe: the
> namespace, StorageClass, and plain Secrets are idempotent, and existing
> PVCs (and therefore indexer data and agent keys) are untouched. Only the
> regenerated cert Secrets trigger a rolling restart (see Step 3).

---

## Step 7 — Verify

```bash
kubectl get pods -n wazuh
```

```
NAME                               READY   STATUS    RESTARTS   AGE
wazuh-dashboard-68bff9c8dd-g8ffj   1/1     Running   0          5m
wazuh-indexer-0                    1/1     Running   0          5m
wazuh-manager-master-0             1/1     Running   0          5m
wazuh-manager-worker-0             1/1     Running   0          5m
```

Confirm the Tailscale proxy pods came up (one per Ingress / exposed
Service):

```bash
kubectl get pods -n tailscale
```

```
NAME                            READY   STATUS    RESTARTS   AGE
operator-5854755d7c-r2fnj       1/1     Running   0          7d
ts-dashboard-ingress-xxxxx-0    1/1     Running   0          5m
ts-wazuh-xxxxx-0                1/1     Running   0          5m
ts-wazuh-workers-xxxxx-0        1/1     Running   0          5m
```

Confirm the dashboard Ingress got its tailnet address:

```bash
kubectl get ingress -n wazuh
```

```
NAME                CLASS       HOSTS   ADDRESS                            PORTS     AGE
dashboard-ingress   tailscale   *       wazuh-dashboard.<tailnet>.ts.net   80, 443   5m
```

Confirm the hostnames of the L3-exposed Services were picked up
(`dashboard` shows `<none>` — it goes through the Ingress instead):

```bash
kubectl get svc -n wazuh \
  -o custom-columns=NAME:.metadata.name,HOSTNAME:'.metadata.annotations.tailscale\.com/hostname'
```

Also confirm in **Tailscale admin → Machines** that these devices appeared:
- `wazuh-dashboard`
- `wazuh-master`
- `wazuh-workers`

> The `EXTERNAL-IP` of the LoadBalancer Services stays `<pending>` — that's
> expected. Neither exposure mechanism populates the LoadBalancer status;
> access goes through the Tailscale proxy devices above.

---

## Step 8 — Access

- **Dashboard**: `https://wazuh-dashboard.<tailnet>.ts.net` — served with
  a publicly-trusted Let's Encrypt certificate, so no browser warning.
  (The very first request after deploying can take up to a minute while
  the certificate is issued.) Log in with the indexer
  `admin` user from `wazuh/secrets/indexer-cred-secret.yaml`
  (base64-decode the `password` value).
  Note: `dashboard-cred-secret.yaml` is *not* the browser login; it holds
  the internal `kibanaserver` user.
- **Wazuh API**: `https://wazuh-master.<tailnet>.ts.net:55000`. Credentials
  (`wazuh-wui` user) are in `wazuh/secrets/wazuh-api-cred-secret.yaml`.

---

## Step 9 — Enroll an agent

Any machine **on your tailnet** can enroll. Agent enrollment is
password-protected (`<use_password>yes</use_password>` in
`wazuh/wazuh_managers/wazuh_conf/master.conf`); the password is in
`wazuh/secrets/wazuh-authd-pass-secret.yaml`:

```bash
kubectl get secret wazuh-authd-pass -n wazuh \
  -o jsonpath='{.data.authd\.pass}' | base64 -d
```

(or read it from the running master, as the official docs do:
`kubectl exec -it wazuh-manager-master-0 -n wazuh -- cat /var/ossec/etc/authd.pass`)

All platforms take the same deployment variables:

- `WAZUH_MANAGER` → workers (`1514`, ongoing event reporting)
- `WAZUH_REGISTRATION_SERVER` → master (`1515`, one-time enrollment)
- `WAZUH_REGISTRATION_PASSWORD` → the authd password retrieved above
- `WAZUH_AGENT_NAME` → how the agent appears in the dashboard (optional;
  defaults to the machine's hostname)

> Agent packages below are pinned to `4.14.5` to match the deployed
> manager — an agent must never be **newer** than its manager. The
> [upstream install guide](https://documentation.wazuh.com/current/installation-guide/wazuh-agent/index.html)
> shows the latest `4.14.x`; keep `4.14.5` until you upgrade the cluster.

### Linux — deb (Debian / Ubuntu / Raspberry Pi OS)

```bash
curl -sO https://packages.wazuh.com/4.x/apt/pool/main/w/wazuh-agent/wazuh-agent_4.14.5-1_$(dpkg --print-architecture).deb

sudo WAZUH_MANAGER="wazuh-workers.<tailnet>.ts.net" \
     WAZUH_REGISTRATION_SERVER="wazuh-master.<tailnet>.ts.net" \
     WAZUH_REGISTRATION_PASSWORD="<authd password>" \
     WAZUH_AGENT_NAME="$(hostname)" \
     dpkg -i ./wazuh-agent_4.14.5-1_*.deb

sudo systemctl daemon-reload
sudo systemctl enable --now wazuh-agent
```

### Linux — rpm (RHEL / Alma / Rocky / Amazon Linux)

```bash
curl -sO https://packages.wazuh.com/4.x/yum/wazuh-agent-4.14.5-1.$(uname -m).rpm

sudo WAZUH_MANAGER="wazuh-workers.<tailnet>.ts.net" \
     WAZUH_REGISTRATION_SERVER="wazuh-master.<tailnet>.ts.net" \
     WAZUH_REGISTRATION_PASSWORD="<authd password>" \
     WAZUH_AGENT_NAME="$(hostname)" \
     rpm -ihv wazuh-agent-4.14.5-1.$(uname -m).rpm

sudo systemctl daemon-reload
sudo systemctl enable --now wazuh-agent
```

### Windows

In an elevated PowerShell (*Run as administrator*):

```powershell
Invoke-WebRequest -Uri https://packages.wazuh.com/4.x/windows/wazuh-agent-4.14.5-1.msi -OutFile $env:tmp\wazuh-agent.msi

msiexec.exe /i $env:tmp\wazuh-agent.msi /q `
  WAZUH_MANAGER="wazuh-workers.<tailnet>.ts.net" `
  WAZUH_REGISTRATION_SERVER="wazuh-master.<tailnet>.ts.net" `
  WAZUH_REGISTRATION_PASSWORD="<authd password>" `
  WAZUH_AGENT_NAME="$env:COMPUTERNAME"

Start-Service WazuhSvc
```

> `msiexec` returns immediately; if `Start-Service` reports the service
> doesn't exist yet, wait a few seconds for the installer to finish and
> retry. (From CMD instead: `NET START WazuhSvc`.)

### macOS

Deployment variables are read from `/tmp/wazuh_envs`, which must exist
**before** the installer runs:

```bash
# Apple silicon — use wazuh-agent-4.14.5-1.intel64.pkg on Intel Macs
curl -so wazuh-agent.pkg https://packages.wazuh.com/4.x/macos/wazuh-agent-4.14.5-1.arm64.pkg

echo "WAZUH_MANAGER='wazuh-workers.<tailnet>.ts.net' && WAZUH_REGISTRATION_SERVER='wazuh-master.<tailnet>.ts.net' && WAZUH_REGISTRATION_PASSWORD='<authd password>' && WAZUH_AGENT_NAME='$(hostname)'" > /tmp/wazuh_envs

sudo installer -pkg ./wazuh-agent.pkg -target /

sudo launchctl bootstrap system /Library/LaunchDaemons/com.wazuh.agent.plist
```

### Verify enrollment

The agent should appear as **Active** in the dashboard under
*Agents management* within a minute or two. Remember that the enrolling
machine must itself be on the tailnet **and** allowed as a `src` in the
Step 2a ACL grant.

> **Agents on the cluster nodes themselves** don't need the tailnet: a
> DaemonSet can enroll via the in-cluster Service names
> (`wazuh.wazuh.svc` / `wazuh-workers.wazuh.svc`). See
> [Wazuh agents on Kubernetes](https://documentation.wazuh.com/current/deployment-options/deploying-with-kubernetes/kubernetes-deployment.html)
> for the DaemonSet manifest pattern.

---

## Upgrading

This repo tracks upstream
[wazuh/wazuh-kubernetes](https://github.com/wazuh/wazuh-kubernetes)
(currently based on `v4.14.5`; upstream tags newer releases such as
`v4.14.6`). To upgrade: diff against the new upstream tag, bump the three
image tags (`wazuh/wazuh-indexer`, `wazuh/wazuh-manager`,
`wazuh/wazuh-dashboard`) plus the agent package version in Step 9, then
`kubectl apply -k envs/local-env/`. StatefulSets roll one pod at a time;
PVC data is preserved. Full procedure:
[Upgrade Wazuh installed in Kubernetes](https://documentation.wazuh.com/current/deployment-options/deploying-with-kubernetes/kubernetes-upgrade.html).

---

## TLS certificate renewal

The dashboard's Let's Encrypt certificate
(`wazuh-dashboard.<tailnet>.ts.net`) is valid for ~90 days, but **renewal
is automatic** — TLS is terminated by `tailscaled` inside the operator's
Ingress proxy pod, which re-fetches the certificate from Let's Encrypt
before it expires. There is no cron job or manual `tailscale cert` step in
this setup; it stays hands-off as long as the proxy pod in the `tailscale`
namespace is running and **HTTPS Certificates** remains enabled on the
tailnet (Step 2d).

To check the current expiry from any machine on the tailnet:

```bash
echo | openssl s_client -connect wazuh-dashboard.<tailnet>.ts.net:443 2>/dev/null \
  | openssl x509 -noout -dates
```

If the certificate ever does expire, auto-renewal has failed — usually an
unhealthy proxy pod or no outbound path to Let's Encrypt. Inspect and
bounce the proxy:

```bash
kubectl get pods -n tailscale
kubectl logs -n tailscale <ingress-proxy-pod> | grep -i cert
kubectl delete pod -n tailscale <ingress-proxy-pod>   # recreated with a fresh cert
```

> The certificate is fetched lazily on the first TLS connection, so right
> after a proxy pod restart the first request may be slow or fail while
> the ACME exchange completes — just retry.

Only the dashboard's public-facing certificate is on this 90-day cycle.
The certificates generated in Step 3 (indexer cluster and the dashboard
pod's internal HTTPS cert) are signed by your own root CA with multi-year
validity, and the manager Services are exposed at L3 (no TLS termination
by Tailscale), so none of them are affected.

---

## Cleanup

See [cleanup.md](cleanup.md). In short: `kubectl delete -k envs/local-env/`.
Note that `envs/local-env/storage-class.yaml` uses `reclaimPolicy: Delete`,
so the PersistentVolumes (indexer data, agent keys) are deleted along with
their PVCs — there is nothing to clean up manually, but also **no data left
to recover**.
