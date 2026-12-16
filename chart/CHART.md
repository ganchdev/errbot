# errbot Helm chart: design

> **Status:** Steps 1 and 2 are done: `Chart.yaml`, `values.yaml` and all templates exist, and they render and lint cleanly. Resources and health probes are included too. Nothing has been installed on the cluster yet.

A Helm chart is a folder of YAML **templates** plus a file of **values** that fill them in. `helm install` renders the templates with the values and sends the resulting Kubernetes objects to the cluster. The chart in this repo describes *what errbot needs*. Where it runs (hostname, disk size, which version) is decided by the node01 repo.

> **The real hostname is never in this repo.** errbot is public, so `ingress.host` defaults to `""` and only node01 (a private repo) sets it. `errbot.example.com` in this doc is an illustrative placeholder.

---

## 1. Layout of `chart/`

```
chart/
├── Chart.yaml            # identity: chart name, chart version, app version
├── values.yaml           # every knob, with defaults and comments
├── .helmignore           # files `helm package` leaves out
├── CHART.md              # this doc (also helmignored)
└── templates/            # Go templates that render to Kubernetes YAML
    ├── _helpers.tpl      # named snippets: names + labels. Renders nothing on its own
    ├── configmap.yaml    # ConfigMap: non-secret env vars (+ APP_HOST)
    ├── deployment.yaml   # one Deployment per entry in .Values.processes
    ├── service.yaml      # Service: web only
    ├── ingress.yaml      # Ingress: web only, Traefik + cert-manager TLS
    ├── pvc.yaml          # PersistentVolumeClaim: SQLite volume (a hook, kept on uninstall)
    └── migrate-job.yaml  # Job: `bin/rails db:prepare` before every install/upgrade
```

Files starting with `_` are not rendered as objects; they only hold reusable definitions. Every template starts with a short comment saying what it creates and why.

To see exactly what the chart produces without touching the cluster:
```sh
helm template errbot chart/ -n errbot --set ingress.host=errbot.example.com
```

---

## 2. Chart.yaml

| Field | Value | Meaning |
|---|---|---|
| `apiVersion` | `v2` | Helm 3 chart format. |
| `name` | `errbot` | Chart name. Also the default base for object names. |
| `type` | `application` | It deploys things (as opposed to a `library` chart of helpers only). |
| `version` | `0.1.0` | Version of the **chart**. Bump it when anything in `chart/` changes. |
| `appVersion` | `"1.3.0"` | Version of the **app**. The image tag defaults to it. |

**version vs appVersion.** They move independently. If you fix a typo in a template, bump `version` only. If you release errbot 1.3.0, bump `appVersion` (and `version`, since the chart's content changed).

**How appVersion drives the image tag.** The Deployment template will use
`image: {{ .Values.image.repository }}:{{ .Values.image.tag | default .Chart.AppVersion }}`.
So with `image.tag: ""` you get `ghcr.io/ganchdev/errbot:1.3.0`.

**It must be a real, immutable tag.** CI (`.github/workflows/ci.yml`) uses release-please. On each release it pushes two tags: `stable` and the bare version (`1.3.0`, no `v`). `1.3.0` is the latest entry in `CHANGELOG.md`. We never use `stable`. It moves, so two pods could run different code under the same name, and a rollback wouldn't really roll anything back.

---

## 3. values.yaml keys

**Owner:** *chart* = a fact about errbot, set here. *node01* = a fact about the cluster. It gets a placeholder default here, and node01's HelmChart file overrides it.

### Image
| Key | Default | Owner | What it does |
|---|---|---|---|
| `image.repository` | `ghcr.io/ganchdev/errbot` | chart | Where the image lives. |
| `image.tag` | `""` (= appVersion) | **node01** | Which version to run. Empty falls back to `appVersion`. |
| `image.pullPolicy` | `IfNotPresent` | chart | Pull only if the node lacks the tag. Safe with immutable tags. |

### Processes (map → one Deployment each)
| Key | Default | Owner | What it does |
|---|---|---|---|
| `processes.web.command` | `bundle exec puma -C config/puma.rb` | chart | Puma web server. |
| `processes.web.replicas` | `1` | chart | Pod count. |
| `processes.web.port` | `3000` | chart | Container port (Puma's `$PORT` default). Only `web` has one, so only `web` gets a Service and Ingress. |
| `processes.worker.command` | `./bin/jobs` | chart | Solid Queue supervisor: background and recurring jobs. |
| `processes.worker.replicas` | `2` | chart | Same as the VM's `quantity: 2`. |
| `processes.telegram.command` | `./bin/telegram` | chart | Telegram long-polling bot. |
| `processes.telegram.replicas` | `1` | chart | **Must stay 1.** Two pollers on one bot token fight. |
| `processes.telegram.strategy` | `Recreate` | chart | Deployment strategy type. Omitted = Kubernetes' default `RollingUpdate`. `Recreate` stops the old pod before starting the new one. |

| `processes.*.resources` | web `100m`/`256Mi`, limit `512Mi`; worker `100m`/`384Mi`, limit `768Mi`; telegram `50m`/`192Mi`, limit `384Mi` | chart | CPU/memory requests and a memory limit (see *Resources and probes* below). |
| `processes.web.probes` | startup, readiness, liveness on `GET /up` | chart | Health checks (see below). Only web has them. |

Any process may have `replicas: 0`: its Deployment still exists but runs no pods (used during the cutover). The template uses `hasKey` rather than `default 1`, because Helm's `default` treats `0` as empty and would turn it into 1.

Why a **map**: `deployment.yaml` does `{{ range $name, $proc := .Values.processes }}` and emits one Deployment per key. The key (`web`, `worker`, `telegram`) becomes the object name suffix and the `component` label. With a map, node01 can also override one field (`processes.worker.replicas: 1`) without restating the whole list.

**`command` becomes the container's `args`.** In Kubernetes, `command` replaces the image's ENTRYPOINT and `args` replaces its CMD. Rendering into `args` keeps `/rails/bin/docker-entrypoint` in front, as it was on the VM. (That entrypoint only runs `db:prepare` for `./bin/rails server`, so for our commands it just `exec`s them.)

### Migrations
| Key | Default | Owner | What it does |
|---|---|---|---|
| `migrate.enabled` | `true` | chart | Render the migration hook Job. |
| `migrate.command` | `./bin/rails db:prepare` | chart | Create missing DBs, load schemas, and run migrations on primary, cache, queue and cable. |
| `migrate.backoffLimit` | `1` | chart | Retries before the Job (and so the deploy) fails. |
| `migrate.resources` | `100m`/`256Mi`, limit `512Mi` | chart | Same idea as the processes' resources. |

`db:prepare` and not the VM's `db:migrate`, because a fresh volume has no cache/queue/cable databases. `db:migrate` would only replay `db/*_migrate` folders and would not load `db/{cache,queue,cable}_schema.rb`. `db:prepare` handles both a fresh volume and an existing one. ⚠️ See open question 1 (seeds).

### Environment and secrets
| Key | Default | Owner | What it does |
|---|---|---|---|
| `env` | `RAILS_ENV=production`, `RAILS_LOG_LEVEL=info` | chart | Plain env vars → a ConfigMap → `envFrom` on every container. |
| `existingSecret` | `errbot-secrets` | **node01** | Name of a Secret you create by hand. Loaded with `envFrom`. Keys: `SECRET_KEY_BASE`, `AUTHORIZED_USER_EMAIL`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `TELEGRAM_BOT_TOKEN`. |

`APP_HOST` is **not** in `env`. The ConfigMap template builds it as `https://{{ .Values.ingress.host }}`, so the hostname is typed once.

### Persistence
| Key | Default | Owner | What it does |
|---|---|---|---|
| `persistence.mountPath` | `/rails/storage` | chart | All 4 SQLite files and Active Storage uploads live in `storage/`. |
| `persistence.size` | `5Gi` | **node01** | Requested size. local-path doesn't enforce it. |
| `persistence.storageClass` | `""` (cluster default) | **node01** | `""` → `local-path` on node01. |
| `persistence.accessMode` | `ReadWriteOnce` | chart | "One **node** may mount it read-write". All pods are on node01, so they can all share it. |

### Pod security
| Key | Default | Owner | What it does |
|---|---|---|---|
| `podSecurityContext` | `runAsNonRoot`, uid/gid `1000`, `fsGroup: 1000` | chart | States the image's `rails` user (uid 1000) explicitly. |

### Ingress
| Key | Default | Owner | What it does |
|---|---|---|---|
| `ingress.enabled` | `true` | chart | Make the Ingress. |
| `ingress.className` | `traefik` | chart | k3s's built-in ingress controller. |
| `ingress.host` | `""` (must be set) | **node01** | Public hostname. Also feeds `APP_HOST`. Empty on purpose (public repo); the templates fail fast with Helm's `required` if node01 doesn't set it. |
| `ingress.clusterIssuer` | `letsencrypt-prod` | **node01** | cert-manager issuer (`letsencrypt-staging` while testing). |
| `ingress.tlsSecretName` | `""` → `errbot-tls` | chart | Where cert-manager stores the certificate. |

### Resources and probes
**Resources.** `requests` is what the scheduler reserves for a pod: it only places the pod on a node with that much free. `limits.memory` is the ceiling: above it the container is OOM-killed and restarted. There is **no CPU limit** on purpose. Ruby copes badly with CPU throttling, and on a single node a short burst hurts nobody. The numbers are first guesses: worker gets the most memory, because `bin/jobs` forks a supervisor, a worker, a dispatcher and a scheduler. Tune them after a few days with `kubectl top pods -n errbot` (k3s ships metrics-server).

**Probes** (web only, all `GET /up` on the named `http` port). `/up` is Rails' built-in `Rails::HealthController` (`config/routes.rb`). It returns 200 once the app has booted and doesn't touch the database. It inherits from `ActionController::Base`, so the app's login checks don't apply to it.

| Probe | Settings | If it fails |
|---|---|---|
| `startupProbe` | every 5s, up to 30 failures (150s) | Container restarted. The other two probes only start once this succeeds, so a slow boot isn't mistaken for a hang. |
| `readinessProbe` | every 10s, timeout 3s, 3 failures | Pod removed from the Service (no traffic), **not** restarted. Also gates rolling updates: the old pod keeps serving until the new one is ready. |
| `livenessProbe` | every 20s, timeout 5s, 3 failures (~1 min) | Container restarted. |

The kubelet calls the pod by IP. That works because `config.hosts` and `force_ssl` are off in `production.rb`; if either is ever turned on, `/up` must be excluded from it.

Worker and telegram serve no HTTP, so they have no probes. If their process exits, Kubernetes restarts the container anyway. The template copies only the keys `startupProbe`, `readinessProbe` and `livenessProbe` from `probes`, each as a plain Kubernetes probe spec.

---

## 4. Templates

### `_helpers.tpl`: names and labels
Defines snippets the other templates `include`:
- `errbot.fullname` → `errbot`. If the release name contains "errbot" it is used as-is, otherwise `<release>-errbot`.
- `errbot.labels` → the standard set, put on **every** object:
  ```yaml
  app.kubernetes.io/name: errbot
  app.kubernetes.io/instance: {{ .Release.Name }}
  app.kubernetes.io/part-of: errbot
  app.kubernetes.io/version: {{ appVersion }}
  app.kubernetes.io/managed-by: Helm
  helm.sh/chart: errbot-0.1.0
  ganch.dev/stack: rails
  ```
- `errbot.selectorLabels` → just `name` + `instance` + `component`. These are the labels Deployments and Services match on. They must never change after the first install, because a Deployment's selector is immutable. That's why `version` is not in them.
- `errbot.componentLabels` → `errbot.labels` + `app.kubernetes.io/component`: `web` | `worker` | `telegram` | `migrate`. Used on Deployments, pods, the Service, the Ingress (`web`) and the Job (`migrate`). The ConfigMap and PVC are shared by all components, so they get only `errbot.labels`.
- Smaller helpers: `errbot.image` (`repository:tag`, tag falling back to appVersion), `errbot.host` (`required` on `ingress.host`), `errbot.appHost` (`https://<host>`), and the shared pod pieces: security context, PVC volume and its mount. The Deployments and the Job use the same ones, so they can't drift apart.

### `configmap.yaml`: ConfigMap `errbot-env`
Every key of `.Values.env`, plus `APP_HOST: https://<ingress.host>`. Every template that reads the host goes through the `errbot.host` helper, i.e. `required "ingress.host must be set (node01 sets the real hostname; this public chart has no default)" .Values.ingress.host`. An unset host aborts `helm install`/`helm template` with that message, instead of rendering a broken `https://` URL or an Ingress with no host. (`helm lint` only reports it as `[INFO] Missing required value`, because lint deliberately tolerates `required`.) A **ConfigMap** holds non-secret config. A **Secret** holds the secret config and is base64-encoded and access-controlled. Containers load both with `envFrom`, so every key becomes an env var:
```yaml
envFrom:
  - configMapRef: { name: errbot-env }
  - secretRef:    { name: errbot-secrets }   # .Values.existingSecret
```
The Deployments get a `checksum/config` annotation (a hash of the ConfigMap), so changing an env value restarts the pods. Pods don't re-read env on their own.

### `deployment.yaml`: one Deployment per process
`range` over `.Values.processes` → `errbot-web`, `errbot-worker`, `errbot-telegram`. Each one has:
- `replicas`, the image, `args: <command>`, `envFrom` (above), and `podSecurityContext`.
- a volume from PVC `errbot-storage` mounted at `/rails/storage`.
- `containerPort` **only if** the process has a `port` (i.e. web).
- `strategy.type` from the process's `strategy` value, if set. Only telegram sets it (`Recreate`), so the template never hardcodes a process name.
- `replicas: 0` renders as 0.
- `resources` and the probes, if the process has them.
- `checksum/config` annotation on the pod template (see the ConfigMap above).

### `service.yaml`: Service `errbot-web` (web only)
A **Service** is a stable in-cluster address in front of changing pods. The template makes one ClusterIP Service for **every process with a `port`**, which today is only web. It selects pods with `component: web` and forwards port 80 → `targetPort: http`, the container port *named* `http` (3000). Workers and telegram receive no traffic, so they get no Service.

### `ingress.yaml`: Ingress `errbot` (web only)
An **Ingress** tells Traefik "requests for host X go to Service Y".
```yaml
metadata:
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-prod   # .Values.ingress.clusterIssuer
spec:
  ingressClassName: traefik
  rules:
    - host: errbot.example.com
      http: { paths: [{ path: /, pathType: Prefix, backend: { service: { name: errbot-web, port: { name: http } } } }] }
  tls:
    - hosts: [errbot.example.com]
      secretName: errbot-tls
```
cert-manager sees the annotation and the `tls` block, gets a Let's Encrypt certificate, and stores it in `errbot-tls` (`ingress.tlsSecretName`, default `<fullname>-tls`). Traefik then serves HTTPS with it. Only rendered if `ingress.enabled`. It `fail`s with a clear message if `processes.web` has no `port`, since there would be no Service to point at.

### `pvc.yaml`: PersistentVolumeClaim `errbot-storage` (a hook)
A **PVC** is a request for disk. local-path fulfils it with a directory on node01. It carries these annotations:
```yaml
helm.sh/hook: pre-install,pre-upgrade
helm.sh/hook-weight: "-10"
helm.sh/resource-policy: keep
```
- **Why a hook:** on the *first* install, Helm runs pre-install hooks **before** creating the normal objects. The migrate Job needs the volume, so the PVC must be a hook too, with a lower weight so it comes first.
- **Why `keep`:** hooks aren't owned by the release like normal objects, and we never want `helm uninstall` to delete the databases. `keep` makes Helm leave it alone. There is deliberately no `hook-delete-policy` on the PVC.
- **The "already exists" problem, and the `lookup` guard.** Helm creates hook objects with a plain *create*, not an update. A `pre-upgrade` hook for a PVC that already exists therefore fails the upgrade with `persistentvolumeclaims "errbot-storage" already exists`. And because of `keep`, a reinstall after `helm uninstall` would hit the same error even with `pre-install` alone. So the whole file is wrapped in
  ```
  {{- if not (lookup "v1" "PersistentVolumeClaim" .Release.Namespace "errbot-storage") }}
  ```
  `lookup` asks the cluster at render time whether the PVC exists. It renders the PVC only when it's missing: on the first install, a reinstall after uninstall, or an upgrade after someone deleted it. On every normal upgrade nothing is rendered, so there's nothing to collide with.
  - *Why not `pre-install` only?* It would work for the first install and upgrades, but it breaks reinstall-after-uninstall (the kept PVC collides), and it never recreates a lost PVC.
  - *Caveats:* `lookup` needs cluster access. In `helm template`, `helm lint` and client-side `--dry-run` it returns nothing, so offline renders always show the PVC. That's expected, not a bug. k3s's helm-controller runs Helm inside the cluster with permission to read PVCs, so the guard works there.

### `migrate-job.yaml`: Job `errbot-migrate` (a hook)
A **Job** runs a pod to completion once. This one runs `./bin/rails db:prepare` with the same image, env, security context and volume as the Deployments. Only rendered if `migrate.enabled`.
- **Env is inline**, not from the ConfigMap: each key of `.Values.env`, plus `APP_HOST`, written as `env:` entries. On the first install, hooks run before any normal object exists, so `errbot-env` isn't there yet. The Secret is loaded with `envFrom`, because it already exists (created outside the chart).
```yaml
helm.sh/hook: pre-install,pre-upgrade
helm.sh/hook-weight: "0"
helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded
```
- `before-hook-creation`: delete the previous run's Job before creating a new one (Job specs are immutable, so they can't be reused).
- `hook-succeeded`: clean up after success. On **failure** the Job stays, so you can `kubectl logs job/errbot-migrate`. Helm marks the release failed and **does not touch the Deployments**, so the old version keeps running.
- `restartPolicy: Never`, `backoffLimit` from values.

---

## 5. How the pieces connect

```
                 Internet
                    │ https://errbot.example.com
                    ▼
   Traefik ──(Ingress errbot, TLS from Secret errbot-tls ← cert-manager)
                    │
                    ▼
          Service errbot-web  ── selects pods labelled component=web
                    │
     ┌──────────────┼───────────────────────────────┐
     ▼              ▼                               ▼
 Deployment     Deployment                     Deployment
 errbot-web     errbot-worker (×2)             errbot-telegram (×1, Recreate)
     │              │                               │
     └──────── all mount PVC errbot-storage at /rails/storage ────┘
               all load ConfigMap errbot-env + Secret errbot-secrets
```

**Labels glue it together.** A Service has no list of pods. It holds a label *selector*, and any pod with matching labels gets traffic. The Ingress points at the Service by name. That's why selector labels must be stable and unique per component.

**One PVC, many pods.** SQLite is a file, so every process must see the same files. `ReadWriteOnce` allows that as long as all pods are on the same node, and on a single-node cluster they always are. SQLite's own locking handles concurrent writers (Rails 8 configures WAL mode).

**Hook ordering.**

| | First `helm install` | Every `helm upgrade` |
|---|---|---|
| 0 | *(Secret `errbot-secrets` already exists, created outside the chart)* | |
| 1 | `lookup` finds no PVC → PVC hook (weight −10) is created | `lookup` finds the PVC → not rendered, existing one untouched |
| 2 | migrate Job (weight 0) runs `db:prepare` and creates all 4 DBs | migrate Job runs pending migrations |
| 3 | Helm waits for the Job to succeed | same |
| 4 | ConfigMap, Deployments, Service, Ingress are created | Deployments roll to the new image |

Hooks run **before** the ConfigMap exists on first install. So the migrate Job can't `envFrom` the ConfigMap that time, which is why its env is inline. With `migrate.enabled=false`, step 2 and 3 are skipped.

**Cutover variant** (moving data from the VM): `migrate.enabled=false` and every `processes.*.replicas=0` renders the ConfigMap, the three Deployments at 0 replicas, the Service, the Ingress and the PVC, but no Job. See open question 2.

---

## 6. Old VM config → chart

| Old VM | Chart equivalent |
|---|---|
| `image: ghcr.io/ganchdev/errbot` | `image.repository` |
| `imageTag: stable` | `image.tag: ""` → `appVersion` (`1.3.0`). Immutable, set from node01 |
| `env.RAILS_ENV: production` | `env.RAILS_ENV` (also baked into the image) |
| `env.SECRET_KEY_BASE` | key in Secret `errbot-secrets` (`existingSecret`) |
| `env.AUTHORIZED_USER_EMAIL` | key in Secret `errbot-secrets` |
| `env.GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` | keys in Secret `errbot-secrets` |
| `env.APP_HOST: https://errbot.example.com` | built from `ingress.host` in the ConfigMap |
| `env.TELEGRAM_BOT_TOKEN` | key in Secret `errbot-secrets` |
| `mounts: /data/errbot/ → /rails/storage/` | PVC `errbot-storage` (`persistence.*`) at `persistence.mountPath` |
| `network: { mode: host }` | dropped. Pods get their own IP, and the Service and Ingress do the routing |
| `processes.web.command` | `processes.web.command` (→ container `args`) |
| `processes.web.env.RAILS_SERVE_STATIC_FILES: "1"` | dropped. Rails 8 ignores it (public files are served by default) |
| `processes.web.caddy.hostnames` | `ingress.host` + `ingress.clusterIssuer` (Traefik + cert-manager replace Caddy) |
| `processes.worker_main` (quantity 2) | `processes.worker` (`replicas: 2`) |
| `processes.telegram_worker` (quantity 1) | `processes.telegram` (`replicas: 1`, Recreate) |
| `tasks.migrate: rake db:migrate` | `migrate.command: bin/rails db:prepare` |
| `callbacks.preDeployment: [migrate]` | Helm `pre-install,pre-upgrade` hook on the migrate Job |

---

## 7. Open questions

1. ✅ **Resolved: seeds on a fresh volume.** `db:prepare` runs `db/seeds.rb` only when it *creates* the primary DB. The VM's data is copied onto the volume before the first real migration (see 2), so the DB already exists and nothing is seeded. Seeding on a fresh volume stays as-is on purpose: it's wanted for future new apps. **Caveat:** if errbot ever starts on an *empty* production volume, the seeds create a "Smoke Test App" project with the guessable ingest token **`one`**. Delete that project, or rotate its token, right away.
2. **Moving data from the VM, and file ownership.** The container runs as uid/gid **1000**. local-path creates the volume directory world-writable, so a fresh volume works. But files copied from `/data/errbot/` must be `chown -R 1000:1000` on node01. `fsGroup` has no effect on local-path (hostPath) volumes. The copy also needs the PVC's directory path, which is only known after the PVC exists. Agreed flow: `helm install` with `migrate.enabled=false` and all replicas at 0, copy and chown the data, then upgrade normally (that upgrade runs `db:prepare` against the copied DBs). The templates support this (see §5, cutover variant). **Gotcha for the cutover plan:** local-path binds lazily (`WaitForFirstConsumer`). With 0 replicas and no Job, nothing uses the PVC, so it stays `Pending` and **no directory exists on node01 yet**. The cutover needs a short-lived helper pod that mounts `errbot-storage`, both to make the volume exist and as a way to copy the data in (`kubectl cp`, or straight onto the host path once it's bound).
3. **appVersion `1.3.0`.** Confirm that `ghcr.io/ganchdev/errbot:1.3.0` exists. It's the latest CHANGELOG entry, and CI pushes bare-version tags.
4. **Rails behind a TLS-terminating proxy.** `config.assume_ssl` / `force_ssl` are off and `config.hosts` is unset in `production.rb`. It works as-is (OmniAuth uses `APP_HOST` for callback URLs), but `assume_ssl = true` would make Rails generate `https://` URLs correctly behind Traefik. That's an app change, so not part of this task.
5. **Image includes `chart/`.** The Dockerfile's `COPY . .` will now copy `chart/` into the image. It's harmless. Adding `/chart` to `.dockerignore` is optional tidying, and not done here.
6. **Two Solid Queue supervisors.** With `worker.replicas: 2`, both run the recurring-task scheduler. Solid Queue deduplicates recurring runs, so it's safe. It's simply what the VM did too. `JOB_CONCURRENCY` (default 1) could replace a second pod if you'd rather run fewer pods.
