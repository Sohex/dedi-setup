# Secrets (SOPS + age)

Real encrypted `*.sops.yaml` files are excluded from this public snapshot. To use this
repository against your own host:

1. Replace the placeholder age public keys in [`.sops.yaml`](../.sops.yaml) with your own
   recipient keys (workstation/YubiKey key, offline backup key, and the host key generated
   by `bootstrap.yml`).
2. Copy each `*.example.yaml` below to `*.sops.yaml`, fill in real values, and encrypt it:

```bash
sops --encrypt --in-place secrets/edge.sops.yaml
```

The pre-commit hook (`scripts/check-sops-encrypted.sh`) rejects any unencrypted `*.sops.yaml`
file. Example templates use the `.example.yaml` suffix so they are clearly placeholders.
