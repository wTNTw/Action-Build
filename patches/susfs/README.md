# SUSFS 内核侧补丁（LG V60）

把 SUSFS 从"内核仓库自带"里抽出来，做成构建时应用的独立补丁，这样升级 SUSFS
不需要改 `wTNTw/Resukisu-LG_V60`，只在本目录加补丁即可。

## 它怎么生效

1. `Build Kernel LG V60` 工作流在构建前跑 `Download SUSFS Patches`：
   从当前分支的 `patches/susfs/INDEX` 读取清单，把补丁下到 `susfs_patches/`。
2. `build.sh` 在 KSU 集成完成之后、NoMount 之前，按文件名顺序对内核树
   `git apply`；已应用的自动跳过，基线不匹配则直接中止构建。

## 基线

- 内核：`wTNTw/Resukisu-LG_V60` @ `lineage-23.2`（SUSFS 报 `v2.2.0`）
- 上游参照：`simonpunk/susfs4ksu` 分支 `gki-android12-5.10` @ `fb16b41`（v2.3.0）

该树其实已经是 2.3.0 级实现（`fs/susfs.c`、`susfs_def.h`、`fs/proc_namespace.c`、
`fs/proc/task_mmu.c`、`fs/namei.c` 都已同步），只差下面三项，所以补丁很小。

## 补丁

| 文件 | 内容 | 依赖 |
|---|---|---|
| `0001-susfs-v2.3.0-version.patch` | `include/linux/susfs.h` 的 `SUSFS_VERSION` → `v2.3.0` | 无 |
| `0002-susfs-v2.3.0-zygote-next-mnt-hook.patch` | `fs/namespace.c` 的 `__lookup_mnt()` 增加 zygote_next 绕过钩子 | `CONFIG_KSU_SUSFS_SUS_MOUNT`，`susfs_def.h` 里已有 `TIF_PROC_UMOUNTED_FOR_ZYGOTE_NEXT`/`DEFAULT_KSU_MNT_ID` |
| `0003-susfs-v2.3.0-no-su-fastpath.patch` | `fs/exec.c`、`fs/stat.c`、`fs/open.c` 快路径 `susfs_is_current_proc_umounted()` → `susfs_is_current_proc_no_su()` | KSU 必须置位 `TIF_PROC_NO_SU` |
| `0004-susfs-v2.4-uid-filter.patch` | 上游 v2.4 的 `sus_path_uid_filter` / `priority_uid_filter`：`fs/susfs.c`、`susfs.h`、`susfs_def.h`、`block/ioprio.c`、`kernel/sys.c` | 无（`priority` 部分受 `CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER` 控制） |
| `0005-susfs-v2.4-sus-type.patch` | 上游 `61fc8b7` 的 susfs 类型记录：`sus_type` / `avd_allowed` 两张 RCU 哈希表与 `susfs_add_sus_type()`、`susfs_is_sus_type_rcu()`、`susfs_add_sus_avd_allowed_by_type()`、`susfs_spoof_avd_allowed_rcu()` | 需要 `linux/hash.h`（4.19 已有） |
| `0006-selinux-type-hide-hooks.patch` | 让上面两张表真正生效的 4.19 版钩子：`ss/services.c` 的 `string_to_context_struct()` 把隐藏类型当作不存在（KSU 域除外），`security_compute_av()` / `security_compute_av_user()` 伪装 `avd->allowed` | `CONFIG_KSU_SUSFS` |

## 0004：UID filter（4.19 适配说明）

BakaSU 从 2026-11-22 起的内核代码会用到 `CMD_SUSFS_SET_SUS_PATH_UID_FILTER` /
`CMD_SUSFS_SET_PRIORITY_UID_FILTER`，内核侧没有这两个命令就编不过（见
[失败 #46113969879](https://github.com/wTNTw/Action-Build/actions/runs/46113969879)）。
0004 从上游 `gki-android12-5.10` 移植这两个 feature：

- 上游代码整段搬过来（`fs/susfs.c`），只把 `inode->i_mapping->flags` 换成本树的
  `inode->i_state`（V60 这棵 4.19 树把 `AS_FLAGS_*` 放在 `i_state` 上）；
- `susfs_is_inode_sus_path()` 保留 V60 原有的 `susfs_is_current_proc_umounted_app()` 闸门和
  “文件属主可见”例外，把 UID filter 作为额外白名单叠加，而不是采用上游 2.4 的
  “默认对全部 app 隐藏”语义；
- 调用点 `block/ioprio.c`、`kernel/sys.c` 各 3 处，用于 priority filter 的实际拦截。

## 0005/0006：SELinux 类型隐藏（4.19 适配说明）

BakaSU 2026-11-22 之后的提交会调用 `susfs_add_sus_type()` /
`susfs_add_sus_avd_allowed_by_type()`（上游 `61fc8b7` 的 selinux_hide 重构）。0005 把
上游 `fs/susfs.c` 里的两张哈希表与四个函数整段移植过来（代码与上游一致），0006 负责
“让它生效”，并按这棵 4.19 树的实际接口重写：

- 上游在 `ss/services.c` 里复制了一整套 `susfs_string_to_context_struct()` /
  `susfs_security_context_to_sid_core()` 等辅助函数（依赖 GKI 的 `struct selinux_policy`，
  这棵树**没有**该结构）；这里改成在原有 `string_to_context_struct()` 的类型解析处插一个
  判断：类型被标记为 sus 且当前不在 KSU 域 → 直接 `-EINVAL`，对外表现与“类型不存在”一致。
  这同时覆盖了上游 `hooks.c` 里那份重复的 `susfs_selinux_setprocattr()`，因此不需要再
  复制 150 行 setprocattr。
- `avd->allowed` 的伪装放在 `security_compute_av()` 和 `security_compute_av_user()`
  调用 `context_struct_compute_av()` 之后。
- **未移植**（有意，见下）：上游 `avc.c` 的 avc 日志伪装、`selinuxfs.c` 的策略读取处理、
  `status.c`（这棵树没有该文件）。这些依赖本树不存在的 susfs sid 变量（`susfs_ksu_sid`
  等），属于额外加固；缺少它们不影响隐藏类型与 avd 伪装生效，但相关日志不会被“美化”。

曾用的固定版本 `5d6d1843` 现在不再需要：按符号覆盖回放，BakaSU `main`
（`fad39fbe`）相对 `5d6d1843` 新增的全部依赖（2 个 CMD、6 个函数）在这套补丁下都有定义。

## 0003 为什么要按 KSU 分支决定

`build.sh` 会 grep `KernelSU/` 里有没有 `susfs_set_current_proc_no_su`，有才应用 0003，
没有就跳过（否则 `no_su` 永不为真，stat/faccessat 的 SUSFS 重定向会被整体绕过）。

- LG V60 默认固定在 BakaSU `5d6d1843`，该版本支持 `no_su`。同一内核基线的
  [构建 #43839429369](https://github.com/wTNTw/Action-Build/actions/runs/43839429369) 已通过，
  三个补丁均已应用，BakaSU 打印 `-- SUSFS_VERSION: v2.3.0`。
- 不再默认跟随 `main`：新版 BakaSU 依赖当前 LG V60 内核未提供的 SUSFS UID filter
  接口（[失败 #46113969879](https://github.com/wTNTw/Action-Build/actions/runs/46113969879)）。
  如需使用其他兼容版本，可显式设置 `KSU_META`。
- 若将来换用不支持 `no_su` 的 KSU 分支，0003 会自动跳过，构建仍然成功，
  只是快路径退回旧的 `umounted` 语义。

这段检测保留为安全网：它让补丁集对"KSU 侧是否已支持 2.3.0 语义"自适应。

## 加新补丁

1. 在干净的内核树上改，`git diff -- 路径 > patches/susfs/0004-xxx.patch`；
2. 文件名加入 `INDEX`（顺序即应用顺序）；
3. 更新本 README 的表格与基线说明。
