# 本 fork 的定制层（随上游自动更新）

本仓库 fork 自 `zerowrt/zerowrt` 的 `kernel-7.4` 分支。所有定制**只放在新增文件**里，
不改动任何上游已有文件，因此 `sync-upstream.yml` 可以每 6 小时自动把上游更新合并进来且零冲突。

## 文件说明

| 文件 | 作用 |
| --- | --- |
| `config/x86_64.config` | 基于 OpenWrt-Action 的 `x86_64.config`，保留全部内核/网络优化（内核级 BTF、BBRv3、fullcone、brutal/roccet/cake、MPTCP、zram LZ4、BPF、网卡驱动等），去掉 7 个插件及清单代理核心（全部 `is not set`，依赖与包源码保留），加入 honk 及依赖 |
| `scripts/zerowrt-custom.sh` | 构建时动态追加 `src-git honk https://github.com/kenzok8/openwrt-honk.git;main`，每次构建拉 honk 最新源码；应用 `config/x86_64.config` 并 `make defconfig`，断言关键符号；在构建工作区屏蔽 x86 用不到的 `package/kernel/rtl837x`（需 qualcommbe 专属内核补丁）、将 `nginx-util` 默认配置改为纯 HTTP、设置内核 `LOCALVERSION=".0"` |
| `.github/workflows/sync-upstream.yml` | 定时（每 6 小时）+ 手动，从 `zerowrt/zerowrt` 合并 `kernel-7.4` 并推送回本 fork |
| `.github/workflows/build-x86_64.yml` | 手动/每周五自动编译 x86_64 固件、上传 artifact 并发布 GitHub Release |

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
`CONFIG_LOCALVERSION=".0"`（不提交 git，自动同步仍零冲突），使 `uname -r` 变成 `7.4.0`；
同时把 `include/kernel.mk` 的 `LINUX_UNAME_VERSION` 改为 `$(KERNEL_BASE).0`，保证
`/lib/modules/7.4.0` 与内核一致。这样 aya 能正确识别内核并走 TCX 直挂，
无需预挂 `clsact` qdisc，同时保留 7.4 内核与 BBRv3 补丁。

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
