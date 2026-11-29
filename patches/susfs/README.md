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
| `0005-susfs-v2.4-sus-type.patch` | 上游 `61fc8b7` 的 susfs 类型记录：`sus_type` / `avd_allowed` 两张 RCU 哈希表与 `susfs_add_sus_type()`、`susfs_is_sus_type_rcu()`、`susfs_add_sus_avd_allowed_by_type()`、`susfs_spoof_avd_allowed_rcu()`（纯数据结构，没有执行点，不改变任何现存行为） | 需要 `linux/hash.h` |
| `0006-selinux-type-hide-hooks.patch` | 只保留 `setprocattr` 侧的类型隐藏：`ss/services.c` 提供 `susfs_is_sid_type_hidden()`，`hooks.c` 在 `selinux_setprocattr()` 里对隐藏类型返回 `-EINVAL`（`uid >= 10000` 且非 KSU 域）。**不移植** `avd->allowed` 伪装 | `CONFIG_KSU_SUSFS` |
| `0004-susfs-v2.4-uid-filter.patch` | 上游 v2.4 的 `sus_path_uid_filter` / `priority_uid_filter`：`fs/susfs.c`、`susfs.h`、`susfs_def.h`、`block/ioprio.c`、`kernel/sys.c` | 无（`priority` 部分受 `CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER` 控制） |

## 0004：UID filter（4.19 适配说明）

BakaSU 2026-11-22 起的内核代码会用到 `CMD_SUSFS_SET_SUS_PATH_UID_FILTER` /
`CMD_SUSFS_SET_PRIORITY_UID_FILTER`，内核侧没有这两个命令就编不过（见
[失败 #46113969879](https://github.com/wTNTw/Action-Build/actions/runs/46113969879)）。
0004 从上游 `gki-android12-5.10` 移植这两个 feature：

- 上游代码整段搬过来（`fs/susfs.c`），只把 `inode->i_mapping->flags` 换成本树的
  `inode->i_state`（这棵 4.19 树把 `AS_FLAGS_*` 放在 `i_state` 上）；
- `susfs_is_inode_sus_path()` 保留原有的 `susfs_is_current_proc_umounted_app()` 闸门和
  “文件属主可见”例外，把 UID filter 作为额外白名单叠加，而不是采用上游 2.4 的
  “默认对全部 app 隐藏”语义；白名单为空时行为与打补丁前完全一致；
- 调用点 `block/ioprio.c`、`kernel/sys.c` 各 3 处，用于 priority filter 的实际拦截
  （表为空时不生效）。

目前 KSU 仍固定在 `5d6d1843`（35261）：0004 只是让内核先具备这些接口，行为应当与
打补丁前一致。验证顺序是“一次只加一个补丁”：先 0004、再 0005、最后 0006，
全部通过后才取消固定。

## 0006：两次真机开机失败换来的放置规则

两次失败都不是“编译不过”，而是位置放错。记录在这里，免得再犯：

1. **伪装 `avd->allowed` 放进 `security_compute_av()` → init 丢权限 → 内核 panic。**
   pstore 里能直接看到 `avc: denied { execute } for pid=1 comm="init"`，紧接着
   `Kernel panic - not syncing: current pid is init!!!`。BakaSU main 在 init 阶段就会
   调 `ksu_allow()` 记录规则（记下来的“原值”常常是 0），执行路径被伪装就等于把 init
   自己的权限改掉。上游只伪装 `security_compute_av_user()`（selinuxfs 给用户空间的查询），
   所以这里也只放那一处。
2. **类型隐藏放进 `string_to_context_struct()` → 系统能起但用户态崩溃循环。**
   （同一症状还有第三个来源：`security_compute_av_user()` 里的 `avd->allowed` 伪装。
   它对所有调用者生效，`system_server`（uid 1000）查权限时会拿到被改写的掩码，
   而这棵树里 BakaSU 记录的 `(s_type,t_type,c_type)` 与查询参数对不上，因此**整段不移植**。
   判据：`main` + 0001–0005 能开机，加上伪装就起不来。）
   现象：内核活着，init 一直跑，`tombstoned` 每 5 秒被拉起一次，永远到不了桌面。
   原因是这个判断对所有 app 的上下文查找生效，而 `setprocattr` 之外还有别的正常查找。
   现在只在 `selinux_setprocattr()` 里拒绝（`uid >= 10000` 且非 KSU 域），这与上游
   “另开一份 setprocattr” 的意图一致，但不用复制 150 行。

`structural-check.py` 对应加了三条断言：`services.c` 里 `susfs_spoof_avd_allowed_rcu`
实际调用恰好 1 处且位于 `security_compute_av_user()`；`susfs_is_sus_type_rcu` 在
`services.c` 只出现 extern + helper；`hooks.c` 必须存在 setprocattr 侧的类型检查。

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

## 现状：类型隐藏目前是「休眠」的（2026-11-29 实测）

真机上核对过，两条独立原因：

1. BakaSU 管理器（v4.2.0-rc3）的 SuSFS 页面**没有**“隐藏类型”这一项，只有
   Path / Kstat / Map / OpenRedirect / PriorityUidFilter / SusPathUidFilter / Standard / Status。
2. BakaSU 的 `kernel/tools/susfs_compat.mk` 用
   `grep -q ksu_selinux_hide_running $(srctree)/security/selinux/hooks.c` 判断内核是否集成了
   “manual hook”。我们的 `hooks.c` 里没有这个符号，所以构建日志没有
   `susfs_feature_check: selinux_hide manual hook found`，BakaSU 退回 **auto/KernelPatch** 路径。
   auto 路径只记 av 规则（pstore 里能看到 `susfs_add_sus_avd_allowed_by_type`），
   **不会**调用 `susfs_add_sus_type`，所以类型表永远是空的，`susfs_is_sid_type_hidden()`
   永远返回 false —— `0006` 里那段检查目前是死代码（无害，作为 manual 路径的地基留着）。

想真正启用类型隐藏，需要把上游 `hooks.c` 的 manual 集成补上：`extern bool
ksu_selinux_hide_running`、一份 `susfs_selinux_setprocattr()`（约 150 行，按 4.19 签名改写）、
`handle_selinux_setprocattr()` 包装，以及在 `selinux_hooks[]` 里替换 `setprocattr` 注册。
代价是：一旦这个符号出现，BakaSU 就改用 manual 路径，**不再**用现在的 KernelPatch auto hook，
需要重新验证“隐藏 SELinux 修改”整体仍然有效。
