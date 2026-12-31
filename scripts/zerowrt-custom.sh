#!/usr/bin/env bash
# Custom build layer for this fork. Runs at build time only, never committed
# into upstream files, so `sync-upstream.yml` can fast-forward cleanly.
#
# - honk feed tracks upstream main on every build (no pinned snapshot)
# - config/x86_64.config is applied as .config, then make defconfig
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# 1) Append dynamic feeds (main branch = always current upstream).
if ! grep -q '^src-git honk ' feeds.conf.default; then
    printf '%s\n' 'src-git honk https://github.com/kenzok8/openwrt-honk.git;main' >> feeds.conf.default
fi

./scripts/feeds update -a
./scripts/feeds install -a

# luci-app-ota is a standalone package repo (top-level Makefile), NOT a feed
# index layout (<category>/<package>/Makefile). Registering it in
# feeds.conf.default yields "Ignoring feed 'ota' - index missing" and no
# CONFIG_PACKAGE_luci-app-ota symbol. Its Makefile pins LUCI_NAME, so cloning
# it directly into package/ works cleanly and still tracks upstream main.
ota_pkg_dir="package/luci-app-ota"
if [ -d "$ota_pkg_dir/.git" ]; then
    git -C "$ota_pkg_dir" fetch --depth 1 origin main
    git -C "$ota_pkg_dir" reset --hard FETCH_HEAD
else
    rm -rf "$ota_pkg_dir"
    git clone --depth 1 --branch main https://github.com/MinimaxFlora/luci-app-ota.git "$ota_pkg_dir" \
        || { rm -rf "$ota_pkg_dir"; git clone --depth 1 --branch main https://github.com/MinimaxFlora/luci-app-ota.git "$ota_pkg_dir"; }
fi
[ -f "$ota_pkg_dir/Makefile" ] || {
    echo "error: failed to clone luci-app-ota into $ota_pkg_dir" >&2
    exit 1
}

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
    CONFIG_PACKAGE_luci-app-ota=y \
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
# IMPORTANT: include/kernel.mk also passes KERNELRELEASE=$(LINUX_VERSION) to
# the kernel build, which overrides CONFIG_LOCALVERSION and forces the kernel
# to report "7.4". Then the kernel looks in /lib/modules/7.4 while all kmods
# (including NIC drivers) are installed in /lib/modules/7.4.0 -> no network.
# Both variables must be changed together so kernel release, module directory
# and kernel.release all stay "7.4.0".
python3 - <<'PY'
from pathlib import Path
p = Path("include/kernel.mk")
s = p.read_text()
s = s.replace("  LINUX_UNAME_VERSION:=$(KERNEL_BASE)\n",
              "  LINUX_UNAME_VERSION:=$(KERNEL_BASE).0\n", 1)
s = s.replace("\tKERNELRELEASE=$(LINUX_VERSION)\n",
              "\tKERNELRELEASE=$(LINUX_UNAME_VERSION)\n", 1)
p.write_text(s)
PY
grep -q 'LINUX_UNAME_VERSION:=$(KERNEL_BASE).0' include/kernel.mk || {
    echo "error: failed to align LINUX_UNAME_VERSION with LOCALVERSION" >&2
    exit 1
}
grep -q 'KERNELRELEASE=$(LINUX_UNAME_VERSION)' include/kernel.mk || {
    echo "error: failed to align KERNELRELEASE with LINUX_UNAME_VERSION" >&2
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

# 6) Allow EFI combined images in x86 sysupgrade. Upstream platform_check_image
#    only accepts MBR magic eb48/eb63; our EFI/GPT image starts with eb3c, which
#    is why LuCI web upload stalls at 100% ("Invalid image type"). The rest of
#    the x86 upgrade path (legacy_sdcard_*) already handles GPT partition tables.
platform_sh="target/linux/x86/base-files/lib/upgrade/platform.sh"
python3 - <<'PY'
from pathlib import Path
p = Path("target/linux/x86/base-files/lib/upgrade/platform.sh")
s = p.read_text()
old = "\t\teb48|eb63) ;;\n"
new = "\t\teb48|eb63|eb3c) ;;\n"
if old in s:
    p.write_text(s.replace(old, new, 1))
PY
grep -q 'eb48|eb63|eb3c)' "$platform_sh" || {
    echo "error: failed to allow EFI image magic in platform_check_image" >&2
    exit 1
}

# 7) Bake OTA metadata and default index URL for luci-app-ota. Both are written
#    into the build workspace only, never committed to git — upstream sync stays
#    conflict-free. OTA_BUILD_DATE / OTA_VERSION come from the build workflow and
#    must match the generated ota.json so version comparison works.
ota_build_date="${OTA_BUILD_DATE:-$(date +%s)}"
ota_version="${OTA_VERSION:-x86_64-honk-custom}"
ota_index_url="https://github.com/sshao13/zerowrt-x86/releases/latest/download/ota.json"

mkdir -p package/base-files/files/etc/ota
cat > package/base-files/files/etc/ota/build.json <<EOF
{
  "dist": "ZeroWrt",
  "device": "x86_64",
  "version": "${ota_version}",
  "target": "x86/64",
  "build_date": ${ota_build_date}
}
EOF

ota_cfg="package/luci-app-ota/root/etc/config/ota"
if [ ! -f "$ota_cfg" ] && [ -d package/feeds ]; then
    ota_cfg="$(find package/feeds -path '*/luci-app-ota/root/etc/config/ota' -print -quit 2>/dev/null || true)"
fi
if [ -z "$ota_cfg" ]; then
    echo "error: luci-app-ota default config not found in feeds" >&2
    exit 1
fi
sed -i "s|option api_url ''|option api_url '${ota_index_url}'|" "$ota_cfg"
sed -i "s|option download_proxy 'https://gh-proxy.tatalvpai.vip'|option download_proxy ''|" "$ota_cfg"
sed -i "s|option verify_image '1'|option verify_image '0'|" "$ota_cfg"
grep -q "releases/latest/download/ota.json" "$ota_cfg" || {
    echo "error: failed to set OTA index URL in $ota_cfg" >&2
    exit 1
}

cat > package/base-files/files/etc/uci-defaults/90-luci-app-ota <<'EOF'
#!/bin/sh
# Fallback for upgrades that kept an old /etc/config/ota with an empty api_url.
[ -f /etc/config/ota ] || exit 0
[ -n "$(uci -q get ota.config.api_url)" ] || \
    uci -q set ota.config.api_url='https://github.com/sshao13/zerowrt-x86/releases/latest/download/ota.json'
uci -q commit ota
exit 0
EOF
chmod 755 package/base-files/files/etc/uci-defaults/90-luci-app-ota

echo "zerowrt-custom: honk + ota feeds + EFI sysupgrade + HTTP LuCI ready"
