# LG V60 (timelm) kernel patches for `wTNTw/kernel_lge_sm8250`

These patches turn an unmodified Evolution X `bka` tree
(`7c16ad82719c`) into the kernel this project ships:

| # | File | Content |
|---|------|---------|
| 1 | `0001-bakasu-manual-hooks.patch` | BakaSU build links and manual-hook sites, plus `arch/arm64/configs/vendor/timelm-bakasu.config`. BakaSU is fetched by `build.sh`, not pinned by the patch. |
| 2 | `0002-susfs-v2.4.0.patch` | SUSFS `v2.4.0` inline hooks, uid filters, sus-type/AV tables, the 4.19 RCU fixes and the `open_redirect` fresh-file fix |
| 3 | `0003-manual-hook-with-susfs.patch` | select `KSU_MANUAL_HOOK` + `AUTO_*_HOOK` together with SUSFS; build.sh then moves `KSU_SUSFS` out of BakaSU's choice and adds the missing `ksu_init_rc_hook` key |
| 4 | `0005-ipv6-nat-iptables.patch` | IPv6 NAT through the legacy ip6tables backend; ABI-neutral. NF_TABLES is deliberately excluded (breaks 192/1327 stock symbol CRCs) |
| 5 | `0006-droidspaces-abi-padding.patch` | Droidspaces core options (SYSVIPC/POSIX mqueue, IPC/PID/UTS/USER/NET namespaces, seccomp, devtmpfs, overlayfs, cgroup v1, veth/bridge/iptables NAT, macvlan) plus the ABI padding that keeps the stock vendor-module CRCs intact |
| 6 | `0007-unicode-invisible-codepoints.patch` | Keep Default_Ignorable_Code_Point in UTF-8 normalization (remove `ignore_init()`, ship the regenerated UCD 12.1.0 `utf8data.h`); ABI-neutral, verified on ext4 casefold |

`build.sh` applies them from `./lgv60_patches/` (downloaded by the workflow) in
filename order and aborts if a patch no longer applies.

## Workflow inputs on this tree

| Input | Effect |
|-------|--------|
| `FILE` | Only `timelm`; this tree has no `nethunter` defconfig. |
| `kernel_repo` / `kernel_branch` | Used for the checkout. |
| `susfs` | `true`: apply 0002/0003 and build SUSFS. `false`: skip those patches, keep BakaSU manual hooks, build without SUSFS. |
| `droidspaces` | `true`: apply 0006 and merge `timelm-droidspaces.config`. `false`: skip both; the kernel keeps the stock namespace/ZRAM ABI without the container options. |
| `bbg` | `true`: clone Baseband-guard at the pinned commit and build it as an LSM (`CONFIG_BBG=y`, `CONFIG_LSM` gains `baseband_guard`). Measured 0/1327 ABI mismatches on this tree. |
| `SUSFS_CI` | Attaches the SUSFS module ZIP from CI/Release when `susfs` is on (or none). |
| `NOMOUNT` | Integrates the latest NoMount release (resolved per build). |
| `ipv6_nat` | Applies `0005-ipv6-nat-iptables.patch`; with `false` the IPv6 NAT config lines are absent but the build still works (0006 lives in its own fragment). |
| `BUILD_TIME` / `SUFFIX` | Build timestamp / ZIP filename suffix. `SUFFIX` does not change the kernel release string. |
| `KSU_META` | `main/main//` by default: each build resolves the current upstream BakaSU `main` tip, checks it out by SHA, and logs that SHA. The second field can select a different branch or a tag; an explicit fourth-field SHA takes precedence. The third field only adds a custom suffix to the version label. |
| `ZRAM` | Only controls the userspace ZRAM module and its config.prop. The kernel zram is built-in; this tree has `lzo`, `lz4` and `zstd` (no `lz4kd`, no `lz4hc`). The switch `0` just drops the module ZIP. |
| `publish_telegram` | Defaults to `true`. Turn it off to validate a build without posting to Telegram; Actions still uploads the artifacts. |

`NETFILTER`, `CCM`, `RE_KERNEL`, `KPM` and `UNICODE_BYPASS` were removed from
this workflow: `build.sh` forced them off for the LG V60 tree, and `0007`
applies the Unicode fix unconditionally.

## Baseband-guard (BBG, optional)

`build.sh` clones `vc-teahouse/Baseband-guard` at `48d9fdea` and integrates it
with the modern LSM infrastructure this tree already has (`DEFINE_LSM` and LSM
blobs), so no SELinux source patch is needed. It adds:

- `security/baseband-guard` symlink and `obj-$(CONFIG_BBG) += ...`
- `source "security/baseband-guard/Kconfig"` and `baseband_guard` in the
  `CONFIG_LSM` default list
- `CONFIG_BBG=y`

The ABI gate reports `mismatched 0 / 1327` with BBG enabled. The workflow input
is `bbg` (default `false`).

## Droidspaces support (0006)

`CONFIG_SYSVIPC` and `CONFIG_POSIX_MQUEUE` add fields to `struct task_struct`
and `struct user_struct`, which shifts the exported symbol CRCs and makes the
stock `/vendor/lib/modules` refuse to load. The patch moves those fields without
moving any stock offset:

- `task_struct`: `sysvsem`/`sysvshm` go into the existing 48-byte hole after
  `sched_class`, hidden from genksyms.
- `user_struct`: `mq_bytes` is appended at the end instead of before
  `locked_shm`, hidden from genksyms.

Measured with the ABI gate: `mismatched 0 / 1327`.

Deliberately left out, with the measured effect:

- `CONFIG_CGROUP_DEVICE`: enabling it flips the `device_cgroup.h` declarations
  from inline stubs to extern prototypes and the resulting genksyms type table
  shifts 281/1327 stock CRCs. Droidspaces does not probe it at runtime.
- `CONFIG_CGROUP_NET_PRIO`: same class of breakage; the net_prio controller is
  not needed for container start.
- `CONFIG_MEMCG` / `MEMCG_SWAP` / `CFS_BANDWIDTH` / `CGROUP_PIDS` / `CPUSETS`:
  these change `task_struct` and other core structures. Droidspaces skips the
  corresponding `--memory` / `--cpus` / `--pids-limit` / `--cpuset-cpus`
  limits with a warning when the option is missing.
- `CONFIG_NF_TABLES` / `NFT_NAT_IPV6`: see 0005.

So containers, namespaces, seccomp, overlayfs, devtmpfs, host/bridge/macvlan
networking and IPv4/IPv6 NAT through iptables work; resource limits and cgroup
device/net_prio controllers do not.

## Deliberately not patched

- `selinux_hide`: BakaSU ships an `auto` implementation that resolves
  `security_compute_av_user`, `security_context_to_sid` and the selinuxfs
  `write_op` through kallsyms and sanitizes results for uid >= 10000 only.
  Adding `ksu_selinux_hide_running` to security/selinux/hooks.c would make BakaSU
  pick its seqno-only `susfs` variant instead, so this series leaves that symbol
  out.
- NoMount: `build.sh` resolves the **latest** `maxsteeel/nomount` release on every
  build (no pinned version) and integrates `kernel/src` itself.
- Kernel modules are not injected into the AnyKernel package: the kiy017 template
  cannot install `modules/` and packing them into the ramdisk overflowed the boot
  partition, so `build.sh` sets `do.modules=0` and keeps the stock `/vendor` modules.

## Why the hook method changed (0003)

With the SUSFS-only choice, init.rc injection relied on the inline
`ksu_handle_sys_read`/`vfs_fstat` path. On this 4.19 tree it adjusted the reported
size and swapped fops, but `read_iter_proxy` never ran, so init parsed the original
init.rc and `ksud post-fs-data`/`services`/`boot-completed` never executed. Every
feature (`adb_root`, `shell_su_adb_only`, `selinux_hide`) fell back to its default
and module files were not applied on each boot.

Selecting the manual hook method (with the AUTO LSM hooks) restores the injection
path the earlier MANUAL_HOOK-only image used, while SUSFS stays compiled. Verified
on device after a reboot without opening the manager: `post-fs-data triggered` at
4.4 s, `adb_root: set to 1`, the three features stay `1`, MFGA/DisableApkVerification
files are applied, SUSFS reports v2.4.0.

## Verified on device

- ABI: 13,258 exports, 0 missing/changed versus the BakaSU-only baseline; the
  36 stock EvoX vendor modules' 1,327 symbols all match (`ci/evox-2932-*`).
- SUSFS runtime: version v2.4.0 / NON-GKI; sus_path, sus_map, sus_kstat and
  open_redirect verified from an umounted app process; uname/cmdline spoofing
  verified and restored.
- selinux_hide auto variant: app-uid avd mask and context lookups rewritten
  (fake seqno, hidden types) while root sees the real policy.
- NoMount: built-in loads ("Key type nomount registered"), latest metamodule
  installed, `nm rule add` redirects and UID-scoped rules verified.

## Unicode invisible-codepoint bypass (0007)

`fs/unicode/mkutf8data.c` mapped every `Default_Ignorable_Code_Point` to an
empty decomposition, so ext4 casefold treated `a<U+200B>b`, `a<U+200C>b` and
`a<U+FEFF>b` as `ab`. The patch removes `ignore_init()` and ships the table
regenerated from UCD 12.1.0 (`utf8data[64256]` -> `utf8data[64080]`).

Verified on device with a loop-mounted ext4 casefold image (`chattr +F`):

```
ab
a e2 80 8b b   (U+200B)
a e2 80 8c b   (U+200C)
a ef bb bf b   (U+FEFF)
A
```

All names stay distinct, and the ABI gate stays at `mismatched 0 / 1327`.
The UCD `*.txt` files are not committed; only the regenerated header is.
