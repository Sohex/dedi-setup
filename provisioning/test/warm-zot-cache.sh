#!/usr/bin/env bash
# Sync the host zot pull-through cache to the repo's current image pins, so
# converge-test VM pulls come from local disk (no rate limits, fast).
#
# Warms via registry-API manifest GETs, not podman pulls: a manifest request makes
# zot sync the full image (manifest + blobs) into ITS store on demand, without the
# blobs ever transiting local podman storage. Already-cached pins are served from
# zot's disk without touching upstream, so re-runs are cheap — run this after every
# image-pin bump. zot's retention policy prunes tags not pulled within its window.
#
# Digest-pinned refs (name:tag@sha256:...) sync via the TAG (digest-only requests
# cannot trigger zot's on-demand sync), then verify the pinned digest is actually
# what got cached — a mismatch means the pin is stale against the upstream tag.
#
# Sources of truth scanned:
#   ansible/inventory/group_vars/all.yml   *_image: pins (docker.io / ghcr.io / lscr.io)
#   stacks/*/images/*/Containerfile        FROM base layers
#
# Env: ZOT (default 100.64.0.10:5050 — the host's tailnet-published zot)
# Args: optional zot-path refs (e.g. dockerhub/library/python:3.14-alpine) to warm ONLY
#       those — for quota-cheap retries of previously-failed pins. zot revalidates
#       upstream on every manifest request (even cached tags) and Docker Hub counts
#       those as pulls, so a full warm costs ~30 quota units per run: don't loop it.
set -euo pipefail

here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
ZOT="${ZOT:-100.64.0.10:5050}"
ACCEPT='Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json'

# Map registry refs to zot's pull-through prefixes (docker.io single-name images
# need the implicit library/ namespace made explicit).
if [ $# -gt 0 ]; then
  refs="$*"
else
  refs=$(
  {
    grep -hoE '(docker\.io|ghcr\.io|lscr\.io)/[A-Za-z0-9._/:@-]+' "$repo/ansible/inventory/group_vars/all.yml"
    grep -h "^FROM " "$repo"/stacks/*/images/*/Containerfile 2>/dev/null | awk '{print $2}'
  } | sort -u | grep -v '^localhost/' | while read -r img; do
    reg="${img%%/*}" rest="${img#*/}"
    case "$reg" in
      docker.io) pfx=dockerhub; case "$rest" in */*) ;; *) rest="library/$rest" ;; esac ;;
      ghcr.io) pfx=ghcr ;;
      lscr.io) pfx=lscr ;;
      *) continue ;;
    esac
    echo "$pfx/$rest"
  done
  )
fi

# GET (not HEAD) a manifest so zot's on-demand sync fires on a miss. Slow on a cold
# sync of a big image — that's zot pulling blobs from upstream.
fetch_manifest() { # <repo-path> <tag-or-digest>
  curl -fsS -m 600 -o /dev/null -H "$ACCEPT" "http://$ZOT/v2/$1/manifests/$2" 2>/dev/null
}

ok=0 fail=0 failed_refs=()
for ref in $refs; do
  digest=""
  case "$ref" in *@sha256:*) digest="sha256:${ref##*@sha256:}" ;; esac
  tagref="${ref%@sha256:*}"
  path="${tagref%:*}" tag="${tagref##*:}"
  if fetch_manifest "$path" "$tag" && { [ -z "$digest" ] || fetch_manifest "$path" "$digest"; }; then
    ok=$((ok + 1))
  else
    fail=$((fail + 1))
    failed_refs+=("$ref")
  fi
done

echo "synced $ok pin(s), $fail failed"
if [ "$fail" -gt 0 ]; then
  printf 'FAILED: %s\n' "${failed_refs[@]}" >&2
  echo "note: a failed digest after a successful tag means the pin is stale vs the upstream tag;" >&2
  echo "      repeated whole-ref failures usually mean the upstream rate limit — retry later." >&2
  exit 1
fi
