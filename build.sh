#!/bin/sh
# Build combined tailscale binaries for all targets in config/targets.json.
#
# Required environment:
#   VERSION            upstream version without leading v (e.g. 1.106.5)
#   REVISION           build revision (e.g. 1)
#   UPSTREAM_DIR       checkout of tailscale/tailscale at v$VERSION
#   UPSTREAM_COMMIT    commit SHA of that checkout
#   SOURCE_DATE_EPOCH  commit time of that checkout (for reproducible tarballs)
# Optional:
#   OUT_DIR            output directory (default: dist)
set -eu

OUT_DIR="${OUT_DIR:-dist}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

TAGS="$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' config/build-tags.txt | paste -sd, -)"
echo "build tags: $TAGS"

# Emit one line per target: name goarch goarm gomips
python3 - <<'EOF' > /tmp/targets.txt
import json
for t in json.load(open("config/targets.json")):
    print(t["name"], t["goarch"], t.get("goarm", "-"), t.get("gomips", "-"))
EOF

while read -r name goarch goarm gomips; do
    echo "== building $name (GOARCH=$goarch)"
    work="$(mktemp -d)"
    pkg="tailscale-${VERSION}-r${REVISION}-${name}"
    mkdir -p "$work/$pkg"

    (
        cd "$UPSTREAM_DIR"
        CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" \
        GOARM="$( [ "$goarm" = "-" ] && echo "" || echo "$goarm" )" \
        GOMIPS="$( [ "$gomips" = "-" ] && echo "" || echo "$gomips" )" \
        GOFLAGS=-mod=readonly \
        go build -trimpath -buildvcs=false \
            -tags "$TAGS" \
            -ldflags "-s -w \
                -X tailscale.com/version.shortStamp=${VERSION} \
                -X tailscale.com/version.longStamp=${VERSION}-r${REVISION}" \
            -o "$work/$pkg/tailscale.combined" ./cmd/tailscaled
    )
    chmod 755 "$work/$pkg/tailscale.combined"
    cp "$UPSTREAM_DIR/LICENSE" "$work/$pkg/LICENSE"

    size="$(stat -c %s "$work/$pkg/tailscale.combined")"
    cat > "$work/$pkg/build-info.json" <<EOF
{
  "version": "${VERSION}",
  "revision": ${REVISION},
  "target": "${name}",
  "goarch": "${goarch}",
  "upstream_commit": "${UPSTREAM_COMMIT}",
  "go_version": "$(go version | awk '{print $3}')",
  "build_tags": "${TAGS}",
  "binary_size": ${size},
  "repository": "${GITHUB_REPOSITORY:-unknown}",
  "repository_commit": "${GITHUB_SHA:-unknown}",
  "workflow_run_id": "${GITHUB_RUN_ID:-unknown}"
}
EOF

    cat > "$work/$pkg/README.txt" <<EOF
Unofficial custom build of Tailscale ${VERSION}-r${REVISION} for OpenWrt (${name}).
Combined tailscale/tailscaled binary; invoke via symlinks named
"tailscale" and "tailscaled". See build-info.json for provenance.
Tailscale is a trademark of Tailscale Inc.; this build is not affiliated
with or endorsed by Tailscale Inc. or the OpenWrt project.
EOF

    file "$work/$pkg/tailscale.combined"
    go version -m "$work/$pkg/tailscale.combined" | head -5

    tar --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@${SOURCE_DATE_EPOCH}" \
        -cf - -C "$work" "$pkg" | gzip -n > "$OUT_DIR/${pkg}.tar.gz"
    rm -rf "$work"
    echo "== wrote $OUT_DIR/${pkg}.tar.gz"
done < /tmp/targets.txt

ls -l "$OUT_DIR"
