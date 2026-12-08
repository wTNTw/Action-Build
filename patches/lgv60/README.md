# LG V60 (timelm) kernel patches for `wTNTw/kernel_lge_sm8250`

These two patches turn an unmodified Evolution X `bka` tree
(`7c16ad82719c`) into the kernel this project ships:

| # | File | Content |
|---|------|---------|
| 1 | `0001-bakasu-ed3c9830-manual-hooks.patch` | BakaSU `ed3c9830` as a pinned submodule, the manual-hook sites, and `arch/arm64/configs/vendor/timelm-bakasu.config` |
| 2 | `0002-susfs-v2.4.0.patch` | SUSFS `v2.4.0` inline hooks, uid filters, sus-type/AV tables, the 4.19 RCU fixes and the `open_redirect` fresh-file fix |
| 3 | `0003-manual-hook-with-susfs.patch` | select `KSU_MANUAL_HOOK` + `AUTO_*_HOOK` together with SUSFS; build.sh then moves `KSU_SUSFS` out of BakaSU's choice and adds the missing `ksu_init_rc_hook` key |
| 4 | `0005-ipv6-nat-iptables.patch` | IPv6 NAT through the legacy ip6tables backend; ABI-neutral. NF_TABLES is deliberately excluded (breaks 192/1327 stock symbol CRCs) |
| 5 | `0006-droidspaces-abi-padding.patch` | Droidspaces core options (SYSVIPC/POSIX mqueue, IPC/PID/UTS/USER/NET namespaces, seccomp, devtmpfs, overlayfs, cgroup v1, veth/bridge/iptables NAT, macvlan) plus the ABI padding that keeps the stock vendor-module CRCs intact |

`build.sh` applies them from `./lgv60_patches/` (downloaded by the workflow) in
filename order and aborts if a patch no longer applies.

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

## Unicode invisible-codepoint bypass: not implemented

The upstream-style fix (remove `ignore_init()` from `fs/unicode/mkutf8data.c` and
ship a regenerated `utf8data.h`) does **not** work on this tree: regenerating the
header from UCD 12.1.0 with that change produced a byte-identical table, and the
on-device casefold test still collapsed `a<U+200B>b` to `ab`. The upstream patch's
pre-generated header targets a different base and does not apply. A working port
needs the ignore entries to be re-encoded (identity instead of the empty mapping)
and the resulting table validated; that is still open.
