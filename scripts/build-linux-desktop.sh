#!/bin/sh
# Build the unprivileged desktop controller. Do not install it or change networking.
set -eu
cd "$(dirname "$0")/.."
expected=$(awk '/^go / { print $2 }' go.mod)
[ "$(go env GOVERSION)" = "go$expected" ] || { echo "requires Go $expected" >&2; exit 1; }
arch=$(go env GOARCH)
case "$arch" in amd64|arm64) ;; *) echo "unsupported arch $arch" >&2; exit 1;; esac
out="build/linux-desktop/$arch"
mkdir -p "$out"
CGO_ENABLED=1 GOOS=linux GOARCH="$arch" go build -trimpath -ldflags '-s -w' -o "$out/xdial-desktop" ./cmd/xdial-desktop
cp packaging/linux/xdial-desktop.desktop "$out/"
(
	cd "$out"
	shasum -a 256 xdial-desktop xdial-desktop.desktop > SHA256SUMS
)
printf '%s
' "$out"
