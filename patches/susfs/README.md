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
| `0006-selinux-type-hide-hooks.patch` | 让 `0005` 生效的 4.19 钩子：`ss/services.c` 的 `string_to_context_struct()` 与 `security_compute_av()` / `security_compute_av_user()`。三重门限：先查表（空表立即返回）→ 仅 `uid >= 10000` → 最后才判定 KSU 域 | `CONFIG_KSU_SUSFS` |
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

## 0006：为什么是三重门限（一次真实事故）

第一版 0006 把 KSU 域判断直接放进 `string_to_context_struct()`，对所有调用者生效。
刷入后设备卡在 LG logo——失败发生在极早期。根因有两条，都是这个设计造成的：

1. `susfs_is_current_ksu_domain()` 最终会读 `selinux_cred(current_cred())->sid`，在早期
   凭据还没挂上 SELinux blob 时有空指针风险；
2. 只要管理器把隐藏类型落盘，系统/zygote 的上下文查找就会被判成 `-EINVAL`。

现在按上游的意图加了门限，顺序也有讲究：

```c
if (unlikely(susfs_is_sus_type_rcu(typdatum->value)) &&   /* 空表立即返回 */
    current_uid().val >= 10000 &&                         /* init/zygote/system 不受影响 */
    !susfs_is_current_ksu_domain())                       /* 只有隐藏+app 才会走到这里 */
        goto out;
```

`avd->allowed` 的伪装**只放在 `security_compute_av_user()`**（selinuxfs 给用户空间的决策查询），
绝不放进 `security_compute_av()`：后者是真正的权限判定路径。

这一条是被一次真机开机失败打出来的。pstore 里能直接看到证据：

```
susfs:[0][1][susfs_add_sus_avd_allowed_by_type] av_rule '3 3550 2 0' ...
KernelSU: Cached susfs_priv_app SID: 75
avc: denied { execute } for pid=1 comm="init" ... scontext=u:r:kernel:s0 tclass=file
avc: denied { fork } for pid=1 comm="init" ...
Kernel panic - not syncing: current pid is init!!! exitcode=0x00000000
```

BakaSU main 在 init 阶段就会调用 `ksu_allow()` 记录规则（记录下来的“原值”常常是 0），
如果连执行路径也伪装，init 自己的权限会被改掉 → init 死 → LG watchdog 直接 panic。
上游只改 `_user` 变体，就是这个原因。`structural-check.py` 里加了对应断言：
`services.c` 中 `susfs_spoof_avd_allowed_rcu` 的**实际调用必须恰好 1 处，且位于
`security_compute_av_user()` 内**。

验证方式是"一次只加一个补丁"，每批都真机刷入确认能开机：
0004（35261 起）→ 0005 → 0006。历史上 35291 那次失败正是跳过了这个逐批验证。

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
