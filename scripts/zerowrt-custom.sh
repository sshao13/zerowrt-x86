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

# Upstream imported package/kernel/rtl837x (Realtek RTL837x DSA switch driver)
# with KCONFIG=CONFIG_NET_DSA_TAG_RTL837X_8021AD, but the kernel tag driver
# patch only exists under target/linux/qualcommbe/patches-7.4/, not for x86.
# With CONFIG_ALL_KMODS=y, x86 builds fail with:
#   'DSA_TAG_PROTO_RTL837X_8021AD' undeclared here
# Drop it in the build workspace only (no git diff, sync stays conflict-free).
rm -rf package/kernel/rtl837x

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

# 5) Default LuCI/nginx to plain HTTP. Upstream nginx-util ships an HTTPS
#    _lan server (443 ssl, self-signed cert) plus an _redirect2ssl block that
#    302-redirects :80 to :443. That triggers browser cert warnings and blocks
#    HTTP :2023 panel subpages (e.g. DaeStudio) as mixed content.
#    Override nginx-util's default config in the build workspace only (no git
#    diff, upstream sync stays conflict-free); keep conf.d/*.locations so
#    LuCI/DaeStudio locations still load.
nginx_default="feeds/packages/net/nginx-util/files/nginx.config"
if [ ! -f "$nginx_default" ]; then
    echo "error: nginx default config not found: $nginx_default" >&2
    exit 1
fi
cat > "$nginx_default" <<'EOF'

config main global
	option uci_enable 'true'

config server '_lan'
	list listen '80 default_server'
	list listen '[::]:80 default_server'
	option server_name '_lan'
	list include 'restrict_locally'
	list include 'conf.d/*.locations'
	option access_log 'off; # logd openwrt'
EOF
grep -q "list listen '80 default_server'" "$nginx_default" || {
    echo "error: failed to set plain HTTP nginx default" >&2
    exit 1
}

echo "zerowrt-custom: honk feed + x86_64.config + HTTP LuCI ready"
