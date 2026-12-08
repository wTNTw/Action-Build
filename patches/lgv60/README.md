# LG V60 (timelm) kernel patches for `wTNTw/kernel_lge_sm8250`

These two patches turn an unmodified Evolution X `bka` tree
(`7c16ad82719c`) into the kernel this project ships:

| # | File | Content |
|---|------|---------|
| 1 | `0001-bakasu-ed3c9830-manual-hooks.patch` | BakaSU `ed3c9830` as a pinned submodule, the manual-hook sites, and `arch/arm64/configs/vendor/timelm-bakasu.config` |
| 2 | `0002-susfs-v2.4.0.patch` | SUSFS `v2.4.0` inline hooks, uid filters, sus-type/AV tables, the 4.19 RCU fixes and the `open_redirect` fresh-file fix |

`build.sh` applies them from `./lgv60_patches/` (downloaded by the workflow) in
filename order and aborts if a patch no longer applies.

## Deliberately not patched

- `selinux_hide`: BakaSU ships an `auto` implementation that resolves
  `security_compute_av_user`, `security_context_to_sid` and the selinuxfs
  `write_op` through kallsyms and sanitizes results for uid >= 10000 only.
  Adding `ksu_selinux_hide_running` to security/selinux/hooks.c would make BakaSU
  pick its seqno-only `susfs` variant instead, so this series leaves that symbol
  out.
- NoMount: `build.sh` resolves the **latest** `maxsteeel/nomount` release on every
  build (no pinned version) and integrates `kernel/src` itself.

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
