# dedi-setup

[![CI](https://github.com/Sohex/dedi-setup/actions/workflows/ci.yml/badge.svg)](https://github.com/Sohex/dedi-setup/actions/workflows/ci.yml)

Infrastructure-as-code for a single dedicated server. The git repo is the source of truth: a wiped
box rebuilds from it, and the running host **converges itself from `main`** — no manual deploy step.

One OVH dedicated box (Ubuntu 26.04, 2× 2 TB HDD: mdadm RAID1 + btrfs) is turned into a
reproducible host running self-hosted services — SSO auth, password manager, media streaming,
Matrix homeserver, Git forge, CI/CD runner, container registry, observability, and self-hosted
Renovate — with each workload isolated by user, namespace, and network.

> **Note:** This is a stripped, sanitized public snapshot (hence the lack of git history) and is
> **not intended to be used as-is**. Real SOPS-encrypted secret files, age recipient keys, SSH
> public keys, and host/tailnet IP addresses have been removed or replaced with placeholders. It is
> published for reference — see [`secrets/README.md`](secrets/README.md) if you want to adapt it
> for your own host.

## How it works

```
edit repo → PR → merge to main → ansible-pull (systemd timer, ~30 min) → box converges itself
```

The host runs `ansible-pull` on a timer: it pulls `main`, runs `ansible/playbooks/site.yml`, and
decrypts secrets with its own on-box age key. **Merged commits on `main` are what deploy** — there
is no push-to-deploy in steady state. Pre-converge btrfs snapshots make a bad change recoverable;
convergence failures alert via ntfy.

The model in three layers:

1. **Provisioning** (one-time) — a rescue-mode install script lays down the mdadm-RAID1 + btrfs
   layout and a bootable Ubuntu, then hands off to the one-time push bootstrap. A VM harness
   (`make converge-test`) exercises bootstrap → converge → idempotence end-to-end. (`provisioning/`)
2. **Base host roles** — `base`, `hardening`, `tailscale`, `podman`, `btrfs`, `convergence`,
   `backups`, `secrets`, `notify`, `devtools`, and `musefs` set up the OS, firewall,
   rootless-Podman substrate, and the self-convergence timer. (`ansible/roles/`)
3. **Container stacks** — each service group runs as rootless Podman **Quadlet** units under its
   own unprivileged user, deployed by the reusable `stacks` role. (`stacks/`)

## Architecture at a glance

```
              ┌─────────────────────────────────────────────┐
 edit → PR →  │ GitHub repo, branch main                    │
              └──────────────────┬──────────────────────────┘
                                 │ ansible-pull (systemd timer, ~30 min)
                                 ▼
┌─────────────────────────────────────────────────────────────────────┐
│ OVH dedicated box — Ubuntu 26.04                                    │
│                                                                     │
│  internet ─► :80/:443 edge Caddy ─► Authelia ─► public services     │
│              (only open ports)      (site, jellyfin, navidrome,     │
│                                      matrix, auth)                  │
│  tailnet ──► proxy Caddy on the Tailscale iface ─► private UIs      │
│              (metrics, logs, forge, registry, vault, …              │
│               — *.int.futro.dev)                                    │
│                                                                     │
│  rootless Podman stacks — Quadlet units, one unprivileged user each │
│    edge  dns  proxy  media  vault  observ  cicd  forge  matrix  …   │
│                                                                     │
│  storage   md0 (mdadm RAID1 + btrfs): / , /srv , container roots    │
│            /data (separate btrfs span): bulk media storage          │
└─────────────────────────────────────────────────────────────────────┘
```

- **Rootless Podman, one user per stack** — every stack (`edge`, `dns`, `proxy`, `media`, `vault`,
  `observ`, `cicd`, `forge`, `matrix`, `koito`, `exercise`, `renovate`) runs under a dedicated
  unprivileged user as systemd-supervised Quadlet units. No stack can reach another's runtime.
- **Two-tier ingress** — nftables default-deny (v4+v6); only 80/443 are public. A public Caddy
  (TLS → Authelia forward-auth) fronts share-worthy services at `service.futro.dev`; a second Caddy
  on the Tailscale interface fronts sensitive UIs at `service.int.futro.dev`. **SSH is
  Tailscale-only.** Certs for both come via DNS-01 (deSEC).
- **Two btrfs filesystems across two disks** — OS + service state live on an mdadm-RAID1 mirror
  (btrfs on `/dev/md0`; the box **boots degraded unattended** after a disk death). Bulk media lives
  on a separate btrfs span (`/data`). `/srv` is snapshotted + restic-backed to S3-compatible
  storage (Wasabi) with automated restore drills; `/data` deliberately isn't. qgroups stay off;
  headroom is enforced by alerts + per-app caps.
- **Observability** — Vector collects host and per-cgroup container metrics into VictoriaMetrics,
  with dashboards-as-code in Perses, threshold alerts via vmalert → ntfy, uptime checks via Gatus,
  log viewing via Grafito, and static access-log reports via GoAccess.
- **Secrets** — SOPS + age, committed encrypted in production, decrypted at converge into `0600`
  per-stack env files. A pre-commit hook rejects any plaintext `*.sops.yaml` file. Placeholder
  schemas live in `secrets/*.example.yaml`.
- **SQLite per service** — no shared DB SPOF; consistent pre-snapshot dumps and simple restic
  backups (plus Litestream continuous replication for Vaultwarden).

## Why this approach?

Deliberate trade-offs for a single-operator, single-box production host:

- **Pull-based convergence over push-deploy** — the box owns its state and heals drift on a timer;
  there is no workstation that must be up (or trusted) to deploy. Merging a PR *is* the deploy.
- **Rootless Podman + Quadlet over Compose or Kubernetes** — systemd is the supervisor (health
  checks, resource limits, dependencies) with no orchestrator overhead and no root daemon; a dozen
  stacks on one box don't need a control plane.
- **SOPS + age over an external secrets manager** — no KMS dependency, secrets versioned with the
  code that consumes them, and the box decrypts with its own key at converge.
- **mdadm RAID1 under btrfs over btrfs-raid1** — a degraded mirror still boots unattended, which
  btrfs-raid1 can't promise; btrfs on top keeps snapshots, compression, and send/receive.
- **Pre-converge snapshots over a staging environment** — every converge snapshots `@`/`@srv`
  first; a bad change is a rollback, not an outage post-mortem.

## Getting started

```bash
make setup     # install pre-commit + pre-push hooks and ansible collections (run once)
make lint      # gitleaks, ansible-lint, yamllint, renovate-config-validator, sops-encrypted check
make syntax    # ansible syntax check of site.yml + bootstrap.yml
make validate-stack STACK=dns   # fast no-VM static check (lint + render + quadlet dry-run)
```

Work on a branch and open a PR. A client-side `pre-push` hook (installed by `make setup`) runs
`make lint` before any push to `main`; CI (`.github/workflows/ci.yml`) runs the same checks plus
`caddy adapt` validation on every push/PR.

### Secrets

See [`secrets/README.md`](secrets/README.md) for the list of secret schemas and setup steps.

```bash
make secrets-edit FILE=secrets/edge.sops.yaml   # decrypt → edit → re-encrypt (sops)
make secrets-rekey                              # re-encrypt all secrets to current recipients
```

### Convergence & testing

```bash
make bootstrap                # one-time push bootstrap from a workstation
make converge-push HOST=dedi  # push site.yml to the inventory target
make converge-test            # boot a VM, bootstrap+converge, assert, check idempotence
make converge-test-stack STACK=observ   # scoped VM converge against a checkpoint
```

## Layout

```
provisioning/   rescue-mode installer (mdadm RAID1 + btrfs recipe) and QEMU/KVM VM test harness
ansible/        inventory, playbooks (bootstrap.yml, site.yml), roles, and host-assertion suite
stacks/         per-stack Quadlet units (.container/.pod/.network) + Jinja-templated config
secrets/        *.example.yaml templates + README (real *.sops.yaml excluded)
scripts/        static stack validator, SOPS encryption guard, and git hooks
Makefile        setup / lint / syntax / validate-stack / converge / secrets entrypoints
```
