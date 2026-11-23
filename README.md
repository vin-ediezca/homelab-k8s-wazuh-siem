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
├── .githooks/pre-commit                      ← blocks committed credentials
├── .github/workflows/secret-guard.yml        ← same check in CI
├── wazuh/
│   ├── kustomization.yml                     ← base resources, secrets, configmaps
│   ├── certs/
│   │   ├── indexer_cluster/generate_certs.sh ← indexer cluster certs
│   │   └── dashboard_http/generate_certs.sh  ← dashboard HTTPS cert
│   ├── secrets/generate_secrets.sh           ← credentials (gitignored *.env)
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

> The generated `*.pem` certificates and `wazuh/secrets/*.env` credentials
> are gitignored — every fresh clone must run the generation scripts in
> Steps 3 and 4 before deploying.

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
git config core.hooksPath .githooks   # enable the credential guard
```

The pre-commit hook in `.githooks/` refuses commits that would publish
credentials: Secret manifests with inline `data:`, force-added `.env` /
`.pem` / key files, private keys, and Tailscale keys. CI
(`.github/workflows/secret-guard.yml`) runs the same check on every push,
for clones that never enabled it.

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

## Step 4 — Generate credentials

Credentials never live in git. This script writes a random value for each
one into a gitignored `wazuh/secrets/*.env` file, and the
`secretGenerator` entries in `wazuh/kustomization.yml` turn those files
into Secrets at deploy time:

```bash
wazuh/secrets/generate_secrets.sh
```

| File (`wazuh/secrets/`) | Holds |
|---|---|
| `indexer-cred.env` | indexer `admin` user — also your dashboard browser login |
| `dashboard-cred.env` | internal `kibanaserver` user (dashboard ↔ indexer) |
| `wazuh-api-cred.env` | Wazuh API user `wazuh-wui` |
| `wazuh-authd-pass.env` | agent enrollment password |
| `wazuh-cluster-key.env` | manager cluster key (master ↔ workers) |

The script never overwrites an existing file and prints no secret. To
choose a value yourself, edit the file: the format is in the matching
`*.env.example`, and everything after the first `=` is taken literally
(no quotes).

> **Never commit the `.env` files.** Base64 in a Secret manifest is
> encoding, not encryption — an earlier version of this repo published
> its passwords that way. The `.env` files are gitignored, and the
> pre-commit hook from Step 1 blocks them if force-added, along with any
> Kubernetes `Secret` manifest that carries `data:`.

`admin` and `kibanaserver` need one more step once the indexer is
running — see [Step 6b](#6b--load-the-indexer-passwords).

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
> namespace and StorageClass are idempotent, and existing PVCs (and
> therefore indexer data and agent keys) are untouched. Generated Secrets
> (certs and credentials) are named after a hash of their content, so
> only the ones that changed trigger a rolling restart.

### 6b — Load the indexer passwords

`admin` and `kibanaserver` are checked against bcrypt hashes in the
indexer's security index, not against the Secrets. The index is seeded
from `wazuh/indexer_stack/wazuh-indexer/indexer_conf/internal_users.yml`
only on the very first start, so on a fresh install it holds the hashes
committed in this repo — and the dashboard and managers can't log in to
the indexer until you load hashes of *your* passwords from Step 4.

1. Wait for the indexer:

   ```bash
   kubectl rollout status sts/wazuh-indexer -n wazuh
   ```

2. Hash both passwords with the indexer's own tool. Each password is read
   from its `.env` file and sent over stdin, so only the hash is printed:

   ```bash
   hash_of() {
     sed -n 's/^password=//p' "wazuh/secrets/$1.env" |
       kubectl exec -i -n wazuh wazuh-indexer-0 -c wazuh-indexer -- bash -c \
         'read -r pw; JAVA_HOME=/usr/share/wazuh-indexer/jdk bash /usr/share/wazuh-indexer/plugins/opensearch-security/tools/hash.sh -p "$pw"'
   }
   echo "admin:        $(hash_of indexer-cred)"
   echo "kibanaserver: $(hash_of dashboard-cred)"
   ```

3. Paste each hash into the `hash:` field of that user in
   `internal_users.yml`. (The hashes are safe to commit: they're bcrypt
   of 32 random characters.)

4. Load the file into the security index. This is the step that actually
   changes the passwords — editing the file alone does nothing:

   ```bash
   kubectl exec -i -n wazuh wazuh-indexer-0 -c wazuh-indexer -- \
     bash -c 'cat > /tmp/internal_users.yml' \
     < wazuh/indexer_stack/wazuh-indexer/indexer_conf/internal_users.yml

   kubectl exec -n wazuh wazuh-indexer-0 -c wazuh-indexer -- bash -c '
     export JAVA_HOME=/usr/share/wazuh-indexer/jdk
     C=/usr/share/wazuh-indexer/config/certs
     bash /usr/share/wazuh-indexer/plugins/opensearch-security/tools/securityadmin.sh \
       -f /tmp/internal_users.yml -t internalusers \
       -icl -nhnv -h "$NODE_NAME" -p 9200 \
       -cacert $C/root-ca.pem -cert $C/admin.pem -key $C/admin-key.pem
     rm /tmp/internal_users.yml'
   ```

5. Re-apply so the ConfigMap matches, and restart the dashboard so it
   reconnects:

   ```bash
   kubectl apply -k envs/local-env/
   kubectl rollout restart deploy/wazuh-dashboard -n wazuh
   ```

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

---

## Step 8 — Access

- **Dashboard**: `https://wazuh-dashboard.<tailnet>.ts.net` — served with
  a publicly-trusted Let's Encrypt certificate, so no browser warning.
  (The very first request after deploying can take up to a minute while
  the certificate is issued.) Log in as `admin` with the password in
  `wazuh/secrets/indexer-cred.env`.
  Note: `dashboard-cred.env` is *not* the browser login; it holds the
  internal `kibanaserver` user.
- **Wazuh API**: `https://wazuh-master.<tailnet>.ts.net:55000`. Credentials
  (`wazuh-wui` user) are in `wazuh/secrets/wazuh-api-cred.env`.

---

## Step 9 — Enroll an agent

Any machine **on your tailnet** can enroll. Agent enrollment is
password-protected (`<use_password>yes</use_password>` in
`wazuh/wazuh_managers/wazuh_conf/master.conf`); the password is in
`wazuh/secrets/wazuh-authd-pass.env`:

```bash
sed -n 's/^authd\.pass=//p' wazuh/secrets/wazuh-authd-pass.env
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

## Rotating credentials

1. Delete the `.env` files you want to rotate from `wazuh/secrets/` and
   re-run `wazuh/secrets/generate_secrets.sh`.
2. If `indexer-cred` or `dashboard-cred` changed, do
   [Step 6b](#6b--load-the-indexer-passwords) items 2–4 now. From that
   moment the old passwords stop working, so go straight on to the apply.
3. Apply. Every workload that uses a changed Secret restarts with it:

   ```bash
   kubectl apply -k envs/local-env/
   kubectl rollout restart deploy/wazuh-dashboard -n wazuh
   ```

   The master re-applies the `wazuh-wui` API password on startup; the
   cluster key changes on master and workers together; already-enrolled
   agents keep working after an enrollment-password change (they use their
   own keys).
4. `kubectl apply` doesn't delete the superseded Secrets — they still hold
   the old values. List them, check, then delete:

   ```bash
   current=$(kubectl kustomize envs/local-env | kubectl get -f - -o name | grep '^secret/')
   kubectl get secrets -n wazuh -o name | grep -vxF "$current"
   ```

---

## Cleanup

See [cleanup.md](cleanup.md). In short: `kubectl delete -k envs/local-env/`.
Note that `envs/local-env/storage-class.yaml` uses `reclaimPolicy: Delete`,
so the PersistentVolumes (indexer data, agent keys) are deleted along with
their PVCs — there is nothing to clean up manually, but also **no data left
to recover**.
