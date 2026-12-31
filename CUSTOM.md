# 本 fork 的定制层（随上游自动更新）

本仓库 fork 自 `zerowrt/zerowrt` 的 `kernel-7.4` 分支。所有定制**只放在新增文件**里，
不改动任何上游已有文件，因此 `sync-upstream.yml` 可以每 6 小时自动把上游更新合并进来且零冲突。

## 文件说明

| 文件 | 作用 |
| --- | --- |
| `config/x86_64.config` | 基于 OpenWrt-Action 的 `x86_64.config`，保留全部内核/网络优化（内核级 BTF、BBRv3、fullcone、brutal/roccet/cake、MPTCP、zram LZ4、BPF、网卡驱动等），去掉 7 个插件及清单代理核心（全部 `is not set`，依赖与包源码保留），加入 honk 与 `luci-app-ota` 及依赖 |
| `scripts/zerowrt-custom.sh` | 构建时动态追加 `src-git honk ...;main`，并把单包仓库 `MinimaxFlora/luci-app-ota` main 克隆到 `package/luci-app-ota`；应用 `config/x86_64.config` 并 `make defconfig`，断言关键符号；在构建工作区屏蔽 x86 用不到的 `package/kernel/rtl837x`（需 qualcommbe 专属内核补丁）、将 `nginx-util` 默认配置改为纯 HTTP、设置内核 `LOCALVERSION=".0"`、放行 EFI 镜像 magic 并写入 OTA 元数据与默认索引地址 |
| `scripts/gen-ota-index.py` | 发布 Release 时根据 EFI 镜像生成 `ota.json`（schema 2，含 url / sha256 / size / build_date） |
| `.github/workflows/sync-upstream.yml` | 定时（每 6 小时）+ 手动，从 `zerowrt/zerowrt` 合并 `kernel-7.4` 并推送回本 fork |
| `.github/workflows/build-x86_64.yml` | 手动/每周五自动编译 x86_64 固件、上传 artifact、生成 `ota.json` 并发布 GitHub Release |

## 启用步骤

1. 本 fork 需先在 **Settings → Actions → General → Workflow permissions** 选择
   `Read and write permissions`，否则 `sync-upstream.yml` 无法推送同步提交。
2. 推送本分支后，`sync-upstream.yml` 自动运行；也可用 `Run workflow` 手动立即同步。
3. 编译：Actions → `Build x86_64 (honk)` → `Run workflow`。

## 为什么能"随源码更新"

- **上游源码**：`sync-upstream.yml` 只做 merge，不改上游文件；上游每次提交自动进入本 fork。
- **honk**：使用 `src-git honk ...;main` 动态 feed，每次构建 `./scripts/feeds update -a`
  都会拉取 honk 最新 main（其 Makefile 中 `CORE_COMMIT` / `HONK_SOURCE_TAG` 随上游更新），
  不是固定版本快照。
- **配置**：`config/x86_64.config` 是独立新增文件，同步时不参与上游冲突；如上游新增
  Kconfig 符号，`make defconfig` 会自动补齐默认值。

## 本地编译

```bash
bash scripts/zerowrt-custom.sh
make download -j"$(nproc)"
make -j"$(nproc)"
```

## 固件内核要求

honk 基于 CO-RE eBPF，必须内核级 BTF：`CONFIG_KERNEL_DEBUG_INFO_BTF=y` 已开启，
启动后应有 `/sys/kernel/btf/vmlinux`。

### 7.4 内核与 aya 版本号兼容

Linux 7.4 主线 `uname -r` 只有两段（`7.4`），而 honk-core 内置的 `aya 0.16`
解析内核版本要求三段，解析失败会退回 legacy netlink TC 挂载，在 `dae0` 上
报 `attach dae0_ingress: Parent Qdisc doesn't exists` 并崩溃循环。

`LOCALVERSION` 是内核 Kconfig 符号而非 OpenWrt Kconfig 符号（写进 `config/x86_64.config`
会被 `make defconfig` 丢弃），所以 `scripts/zerowrt-custom.sh` 在**构建工作区**里把
`target/linux/generic/config-7.4` 的 `CONFIG_LOCALVERSION=""` 改成
`CONFIG_LOCALVERSION=".0"`（不提交 git，自动同步仍零冲突）；同时把
`include/kernel.mk` 的 `LINUX_UNAME_VERSION` 改为 `$(KERNEL_BASE).0`、
`KERNELRELEASE` 改为 `$(LINUX_UNAME_VERSION)`（否则构建时会用
`KERNELRELEASE=7.4` 覆盖 `LOCALVERSION`，导致内核找 `/lib/modules/7.4`
而 kmod 装在 `/lib/modules/7.4.0`，网卡驱动等模块全部加载失败、网络不通）。
三者一致后 `uname -r`、`kernel.release` 与 `/lib/modules/7.4.0` 都是 `7.4.0`，
aya 能正确识别内核并走 TCX 直挂，无需预挂 `clsact` qdisc，同时保留 7.4 内核与 BBRv3 补丁。

## LuCI 默认纯 HTTP

上游 `nginx-util` 默认在 `/etc/config/nginx` 里配置 `_lan` 监听 `443 ssl`（自签证书）
并添加 `_redirect2ssl` 把 80 端口 302 跳转到 HTTPS。这会导致浏览器自签证书告警，
且 HTTPS 页面不能内嵌 HTTP 子页面（如 DaeStudio `:2023`）的混合内容限制。

`scripts/zerowrt-custom.sh` 在构建工作区把 `feeds/packages/net/nginx-util/files/nginx.config`
改成纯 HTTP（仅 `_lan` 监听 `80 default_server` 与 `[::]:80 default_server`，保留
`conf.d/*.locations`），不改动 git 跟踪文件、自动同步零冲突；`nginx-ssl` 包与证书工具仍保留，
需要 HTTPS 时可随时手动恢复。

## x86 屏蔽 RTL837x DSA 驱动

上游 `kernel-7.4` 新增 `package/kernel/rtl837x`，其 `KCONFIG` 依赖
`CONFIG_NET_DSA_TAG_RTL837X_8021AD`，但该 tag 驱动补丁只存在于
`target/linux/qualcommbe/patches-7.4/`，x86 内核没有 `DSA_TAG_PROTO_RTL837X_8021AD`，
在 `CONFIG_ALL_KMODS=y` 下会报 `'DSA_TAG_PROTO_RTL837X_8021AD' undeclared` 编译失败。
x86 软路由不需要 RTL837x 交换机驱动，故在构建工作区移除该目录（不进 git，同步零冲突）。

## 网页 OTA 在线升级

固件内置 `luci-app-ota`（构建时直接拉取 `MinimaxFlora/luci-app-ota` main 到 `package/luci-app-ota`，跟随上游更新；该仓库是单包布局，不能作为 `src-git` feed 使用），
可直接在 LuCI「系统 → OTA 固件更新」点 **检查 / 下载 / 开始安装**，默认保留配置。
命令行等价：`ota check` → `ota download` → `ota apply --keep 1`。

工作方式与作者 ZeroWrt 一致，索引由本 fork 自己发布，不依赖第三方服务：

- `/etc/ota/build.json` 记录 `device=x86_64`、`build_date` 与版本号；
- 默认 `api_url` 指向
  `https://github.com/sshao13/zerowrt-x86/releases/latest/download/ota.json`
  （由 `scripts/gen-ota-index.py` 在每次发布 Release 时自动生成并作为 asset 上传，
  条目 key 为 `x86_64+efi` / `generic+efi`，含镜像 URL、SHA256、size、build_date）；
- 默认 `download_proxy=''`（直连 GitHub，不依赖作者的 gh-proxy；国内网络慢时可自行填入加速前缀）、
  `verify_image='0'`（由 `ota download` 的 SHA256 校验保证完整性）。

为了让 `sysupgrade` 接受 EFI 整盘镜像，`scripts/zerowrt-custom.sh` 在构建工作区把
`target/linux/x86/base-files/lib/upgrade/platform.sh` 的 `platform_check_image()` 白名单
从 `eb48|eb63` 扩为 `eb48|eb63|eb3c`（boot sector 跳转 magic）。EFI 镜像 magic `eb3c`
否则会被判 `Invalid image type`，这正是此前网页上传卡在 100% 的原因；其余 x86 升级链路
（`legacy_sdcard_*`）本身已支持 GPT 分区表。

> 在线升级期间请勿断电；若升级失败无法开机，仍可用 SSH 流式写盘救砖：
> `gzip -dc /tmp/fw.img.gz | dd of=/dev/sda bs=4M conv=fsync`，完成后断电重启。
