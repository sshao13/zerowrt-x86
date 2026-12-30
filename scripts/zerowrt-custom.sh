#!/usr/bin/env bash
# Custom build layer for this fork. Runs at build time only, never committed
# into upstream files, so `sync-upstream.yml` can fast-forward cleanly.
#
# - honk feed tracks upstream main on every build (no pinned snapshot)
# - config/x86_64.config is applied as .config, then make defconfig
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# 1) Append honk feed dynamically (main branch = always current upstream).
if ! grep -q '^src-git honk ' feeds.conf.default; then
    printf '%s\n' 'src-git honk https://github.com/kenzok8/openwrt-honk.git;main' >> feeds.conf.default
fi

./scripts/feeds update -a
./scripts/feeds install -a

# Upstream "video" feed ships Qt5/Qt6 desktop packages whose Kconfig has
# recursive dependencies (qt5base-gui / qt6base-plugin-platforms-eglfs),
# which makes `make defconfig` fail with exit code 1. Router images do not
# need those packages; drop only the generated symlink dir, never the feed
# source or feeds.conf.default, so upstream sync stays conflict-free.
rm -rf package/feeds/video

# 2) Apply our config on top of the freshly synced source tree.
cp config/x86_64.config .config
# make defconfig is non-interactive; avoid `yes '' |` which triggers SIGPIPE
# under `set -o pipefail` ("yes: standard output: Broken pipe").
make defconfig

# 3) Fail fast if a key symbol was silently dropped by upstream changes.
for symbol in \
    CONFIG_TARGET_x86_64=y \
    CONFIG_LINUX_7_4=y \
    CONFIG_KERNEL_DEBUG_INFO_BTF=y \
    CONFIG_PACKAGE_honk=y \
    CONFIG_PACKAGE_luci-app-honk=y \
    CONFIG_PACKAGE_kmod-tcp-bbr3=y \
    CONFIG_PACKAGE_kmod-nft-fullcone=y
do
    if ! grep -qx "$symbol" .config; then
        echo "error: expected $symbol missing from .config after defconfig" >&2
        exit 1
    fi
done

# 4) Linux 7.4 mainline reports a two-segment release string ("7.4"). aya 0.16
#    (embedded in honk-core) fails to parse it, so TCX auto-detection returns
#    false and falls back to legacy netlink TC, which needs a clsact qdisc on
#    dae0 and crashes with "Parent Qdisc doesn't exists".
#    LOCALVERSION is a kernel config symbol (not an OpenWrt Kconfig symbol), so
#    set it in the kernel config fragment inside the build workspace only, never
#    committed to git — upstream sync stays conflict-free.
sed -i 's/^CONFIG_LOCALVERSION=""/CONFIG_LOCALVERSION=".0"/' target/linux/generic/config-7.4
grep -q '^CONFIG_LOCALVERSION=".0"' target/linux/generic/config-7.4 || {
    echo "error: failed to set kernel LOCALVERSION" >&2
    exit 1
}

# Align the kmod module directory (/lib/modules/7.4.0) with uname -r (7.4.0).
python3 - <<'PY'
from pathlib import Path
p = Path("include/kernel.mk")
s = p.read_text()
old = "  LINUX_UNAME_VERSION:=$(KERNEL_BASE)\n"
new = "  LINUX_UNAME_VERSION:=$(KERNEL_BASE).0\n"
if old in s:
    p.write_text(s.replace(old, new, 1))
PY
grep -q 'LINUX_UNAME_VERSION:=$(KERNEL_BASE).0' include/kernel.mk || {
    echo "error: failed to align LINUX_UNAME_VERSION with LOCALVERSION" >&2
    exit 1
}

echo "zerowrt-custom: honk feed + x86_64.config ready"
