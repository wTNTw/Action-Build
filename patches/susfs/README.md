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

## 0006 的 manual 集成（为什么要 `ksu_selinux_hide_running`）

BakaSU 的 `kernel/tools/susfs_compat.mk` 用
`grep -q ksu_selinux_hide_running $(srctree)/security/selinux/hooks.c` 决定走哪条路：

- **找到** → 用 manual `selinux_hide`：`ksu_type`/`ksu_allow` 会把类型与 av 规则记进内核
  （`susfs_add_sus_type` / `susfs_add_sus_avd_allowed_by_type`），并且**由内核负责**
  `setprocattr` 侧的过滤（BakaSU 在 manual 模式下只自己 patch `selinuxfs` 的
  `write_op[SEL_ACCESS]`）。
- **找不到** → 退回 auto/KernelPatch 路径：只记 av 规则，**从不**写类型表，
  `susfs_is_sid_type_hidden()` 永远是 false。

所以 0006 必须让 `hooks.c` 出现这个符号，并在 `selinux_hooks[]` 里把 `setprocattr`
换成 `handle_selinux_setprocattr()`：
`ksu_selinux_hide_running` 为真且 `uid >= 10000` 时，先把请求的 context 解析成 sid，
命中隐藏类型就返回 `-EINVAL`，否则调原函数。三个门限保证启动路径永远走原路。

注意：这里**没有**照抄上游那份 150 行的 `susfs_selinux_setprocattr()`，而是先解析再调用
原函数（app 调用者会多解析一次，换取不复制一份 setprocattr 的维护代价）。
`avd->allowed` 伪装仍未移植（原因见上，它会把 `system_server` 看到的自家权限改错）。

## 类型隐藏的实测结论（2026-11-29，manual 路径已接通）

已按上游思路把 manual 集成补上并刷机验证，结果分成两半：

**内核侧：通了。**
- 构建日志出现 `BakaSU/susfs_feature_check: selinux_hide manual hook found`；
- 设备日志：`selinux_hide: set to 1` → `selinux_hide: init selinux hide` →
  `selinux_hide: access_write: 0x... [sel_write_access...]`（manual 模式自己 patch selinuxfs）；
- 设备正常开机（`boot_completed=1`）。
- 日志里有一条 `selinux_hide: fake status is not initialized after post-fs-data!`：
  它出现在 5.5s，而 hide 在 5.8s 才 `set to 1`，属于顺序噪声；auto 模式同一位置不打印，
  但后续 hide 逻辑（access_write 替换）确实生效了。

**类型表：还是空的，而且这不是内核的问题。**
- 两份日志（auto 与 manual）里 `av_rule` 各约 1.18 万条——BakaSU 的默认规则集会记录；
- 但 `SUS_TYPE` 记录数都是 **0**：`susfs_add_sus_type()` 只有 `ksu_type()` 被调用时才写，
  而 `ksu_type()` 由管理器下发"要隐藏的类型"触发；
- BakaSU 管理器（v4.2.0-rc3，`versionCode=35292`）的 `SuSFSConfig` 里**没有**类型列表字段，
  UI 也没有对应入口，`ksu_susfs --help` 同样没有类型命令。

所以现阶段"隐藏类型"是**没有配置入口**导致的空闲，不是内核不支持：一旦管理器提供该配置，
`ksu_type()` → `susfs_add_sus_type()` → `susfs_is_sid_type_hidden()` 这条链路已经就位。

## 为什么最终没有保留 0006（manual 路径）

manual 集成实测能开机、`selinux_hide` 也确实初始化并 patch 了 selinuxfs 的
`write_op[SEL_ACCESS]`，但类型表始终是 0：`ksu_type()` 由管理器下发类型列表才触发，
而 BakaSU 管理器（v4.2.0-rc3 / `versionCode=35292`）的 `SuSFSConfig` 没有类型字段，
UI 与 CLI 也都没有入口。同时 manual 分支还依赖内核侧的“假 status 页”机制
（上游在 `status.c`/`selinuxfs.c` 里做，这棵 4.19 树没有 `status.c`）。

留着它只会让 BakaSU 从已验证的 auto/KernelPatch 路径切到 manual，却换不到任何
可用功能，所以撤掉：补丁集回到 `0001`–`0005`，设备侧继续用 auto 路径。
上游哪天在管理器里开放“隐藏类型”，再把 0006 那套（`susfs_is_sid_type_hidden()` +
`handle_selinux_setprocattr()` + `ksu_selinux_hide_running`）加回来即可。
