#!/bin/bash

# Some logics of this script are copied from [scripts/build_kernel]. Thanks to UtsavBalar1231.

# Ensure the script exits on error
set -e

TOOLCHAIN_PATH=$HOME/toolchain/bin
TARGET_DEVICE=$1

if [ -z "$1" ]; then
    echo "Error: No argument provided, please specific a target device."
    echo "If you need KernelSU, please add [ksu] as the second arg."
    echo "Examples:"
    echo "Build for timelm without KernelSU:"
    echo "  bash build.sh timelm"
    echo "Build for timelm with KernelSU:"
    echo "  bash build.sh timelm ksu"
    exit 1
fi

if [ ! -d $TOOLCHAIN_PATH ]; then
    echo "TOOLCHAIN_PATH [$TOOLCHAIN_PATH] does not exist."
    echo "Please ensure the toolchain is there, or change TOOLCHAIN_PATH in the script to your toolchain path."
    exit 1
fi

echo "TOOLCHAIN_PATH: [$TOOLCHAIN_PATH]"
export PATH="$TOOLCHAIN_PATH:$PATH"

if ! command -v clang >/dev/null 2>&1; then
    echo "[clang] does not exist, please check your environment."
    exit 1
fi

# Enable ccache for speed up compiling
export CCACHE_DIR="$HOME/.cache/ccache_mikernel"
export CC="clang"
export CXX="clang++"
export PATH="/usr/lib/ccache:$PATH"
export CCACHE_COMPILERCHECK=content
export CCACHE_SLOPPINESS=time_macros,include_file_mtime,include_file_ctime

# Enable ccache-ECS (Effective Configuration State) caching for kernel builds
export CCACHE_IS_KERNEL_COMPILING="true"

echo "CCACHE_DIR: [$CCACHE_DIR]"

# Export Build Info
export KBUILD_BUILD_USER="kiyomi"
export KBUILD_BUILD_HOST="yuki"

# Handle BUILD_TIME option
if [ -n "${BUILD_TIME}" ]; then
    if [ "${BUILD_TIME}" = "F" ]; then
        # Use UTCT (Coordinated Universal Time)
        export KBUILD_BUILD_TIMESTAMP=$(TZ="UTC" date)
        echo "Using UTCT build time: $KBUILD_BUILD_TIMESTAMP"
    elif [ "${BUILD_TIME}" = "-1" ]; then
        # Disable custom build time, use default
        export KBUILD_BUILD_TIMESTAMP=$(TZ="Japan" date)
        echo "Build time disabled, using default Japan time"
    else
        # Use custom build time
        export KBUILD_BUILD_TIMESTAMP="${BUILD_TIME}"
        echo "Using custom build time: $KBUILD_BUILD_TIMESTAMP"
    fi
else
    # Default to Japan time
    export KBUILD_BUILD_TIMESTAMP=$(TZ="Japan" date)
fi

MAKE_ARGS="ARCH=arm64 \
    SUBARCH=arm64 \
    O=out \
    CC=clang \
    HOSTCC=clang \
    CLANG_TRIPLE=aarch64-linux-gnu- \
    LD=ld.lld \
    AR=llvm-ar \
    NM=llvm-nm \
    OBJCOPY=llvm-objcopy \
    OBJDUMP=llvm-objdump \
    STRIP=llvm-strip"
# Evolution X device trees need the LineageOS/AOSP dtc (the in-tree one fails on
# duplicate labels in kona-timelm overlays). The workflow exports DTC_EXT.
if [ -n "${DTC_EXT:-}" ]; then
    MAKE_ARGS="$MAKE_ARGS DTC_EXT=$DTC_EXT"
fi

if [ "$1" == "j1" ]; then
    make $MAKE_ARGS -j1
    exit
fi

if [ "$1" == "continue" ]; then
    make $MAKE_ARGS -j$(nproc)
    exit
fi

if [ ! -f "arch/arm64/configs/${TARGET_DEVICE}_defconfig" ] && [ ! -f arch/arm64/configs/vendor/timelm.config ]; then
    echo "No target device [${TARGET_DEVICE}] found."
    echo "Avaliable defconfigs, please choose one target from below down:"
    ls arch/arm64/configs/*_defconfig
    exit 1
fi

# Check clang is existing.
echo "[clang --version]:"
clang --version

# Parse KPM option from environment or default
KPM_OPTION=${KPM_OPTION:-KPM}
RE_KERNEL_ENABLE=${RE_KERNEL:-true}
NETFILTER_ENABLE=${NETFILTER:-true}
CCM_ENABLE=${CCM:-false}
IPV6_NAT_ENABLE=${IPV6_NAT:-false}
UNICODE_BYPASS_ENABLE=${UNICODE_BYPASS:-false}
NOMOUNT_ENABLE=${NOMOUNT:-false}
NOMOUNT_REF=latest
SUSFS_ENABLE=${SUSFS:-true}
DROIDSPACES_ENABLE=${DROIDSPACES:-true}
BBG_ENABLE=${BBG:-false}
BBG_REF=${BBG_REF:-48d9fdea643bcb41d204541400e9d8656b97a54f}

# droid_spaces 及其细分开关已于 2026-09-10 整体移除。容器真正缺的是 IPC
# namespace，而在这棵内核树上拿 IPC ns 必须打开 SYSVIPC 或 POSIX_MQUEUE，
# 代价是 stock /vendor 模块 ABI 被破坏、构建被 guard 拒绝；剩下的那部分配置
# 不构成可用特性。需要时如何手动加回，见本文件 feature 段与
# docs/LG_V60_FEATURES_AND_ABI.md

KSU_ZIP_STR=NoKernelSU
if [ "$2" == "ksu" ]; then
    KSU_ENABLE=1
    KSU_ZIP_STR=BakaSU-SuSFS
else
    KSU_ENABLE=0
fi

echo "KPM_OPTION: $KPM_OPTION"
echo "RE_KERNEL: $RE_KERNEL_ENABLE"
echo "NETFILTER: $NETFILTER_ENABLE"
echo "CCM: $CCM_ENABLE"
echo "IPV6_NAT: $IPV6_NAT_ENABLE"
echo "UNICODE_BYPASS: $UNICODE_BYPASS_ENABLE"
echo "NOMOUNT: $NOMOUNT_ENABLE (ref: $NOMOUNT_REF)"
echo "SUSFS: $SUSFS_ENABLE"
echo "DROIDSPACES: $DROIDSPACES_ENABLE"
echo "BBG: $BBG_ENABLE"

echo "TARGET_DEVICE: $TARGET_DEVICE"

# ==========================================================
# LG V60 (Evolution X) patch series
# ----------------------------------------------------------
# 内核仓库 wTNTw/kernel_lge_sm8250 是未改动的 Evolution X bka 树；BakaSU 与
# SUSFS 2.4.0 由 workflow 下载到 ./lgv60_patches/ 的两份补丁提供。补丁相对
# 7c16ad82719c 生成，按文件名顺序应用，任一失败都中止构建。
# ==========================================================
LG60_EVOX=false
LG60_PATCH_DIR="${LG60_PATCH_DIR:-./lgv60_patches}"
if [ -d "$LG60_PATCH_DIR" ]; then
    echo "Applying LG V60 kernel patches from $LG60_PATCH_DIR"
    for lg60_patch in "$LG60_PATCH_DIR"/*.patch; do
        [ -e "$lg60_patch" ] || continue
        case "$(basename "$lg60_patch")" in
            0006-*)
                if [ "$DROIDSPACES_ENABLE" != "true" ]; then
                    echo "  skip $(basename "$lg60_patch"): DroidSpaces disabled"
                    continue
                fi
                ;;
            0002-*|0003-*)
                if [ "$SUSFS_ENABLE" != "true" ]; then
                    echo "  skip $(basename "$lg60_patch"): SUSFS disabled"
                    continue
                fi
                ;;
            0005-*)
                if [ "$IPV6_NAT_ENABLE" != "true" ]; then
                    echo "  skip $(basename "$lg60_patch"): IPV6_NAT disabled"
                    continue
                fi
                ;;
        esac
        if git apply --check "$lg60_patch" >/dev/null 2>&1; then
            git apply "$lg60_patch"
            echo "  applied $(basename "$lg60_patch")"
        elif git apply --reverse --check "$lg60_patch" >/dev/null 2>&1; then
            echo "  already applied: $(basename "$lg60_patch")"
        elif { case "$(basename "$lg60_patch")" in
                 0001-*) [ -f arch/arm64/configs/vendor/timelm-bakasu.config ] ;;
                 0002-*) grep -qs 'SUSFS_VERSION "v2.4.0"' include/linux/susfs.h ;;
                 0003-*) grep -qs '^CONFIG_KSU_MANUAL_HOOK=y' arch/arm64/configs/vendor/timelm-bakasu.config ;;
                 0005-*) grep -qs '^CONFIG_IP6_NF_NAT=y' arch/arm64/configs/vendor/timelm-bakasu.config ;;
                 *) false ;;
               esac; }; then
            # 树里已有该补丁的产物（本地重复构建；CI 每次都是干净检出）
            echo "  already applied (marker): $(basename "$lg60_patch")"
        else
            echo "错误: $(basename "$lg60_patch") 无法应用（内核树基线已变化），构建中止。" >&2
            exit 1
        fi
    done
fi
if [ -f arch/arm64/configs/vendor/timelm-bakasu.config ]; then
    LG60_EVOX=true
    echo "LG V60 Evolution X tree detected (BakaSU + SUSFS 2.4.0 patches)"
    # 这些开关来自 ReSukiSU 树（KPM/Re:Kernel/lz4kd/Unicode 补丁），在
    # EvoX/BakaSU 组合里不存在或未经 ABI 验证，保持关闭。
    KPM_OPTION=N/A
    RE_KERNEL_ENABLE=false
    NETFILTER_ENABLE=false
    CCM_ENABLE=false
fi

# ==========================================================
# BBG (Baseband-guard, optional)
# ----------------------------------------------------------
# A small LSM that blocks writes to protected partitions. This tree has the
# modern DEFINE_LSM/blob infrastructure, so no SELinux source patch is needed:
# only a symlink, the security Makefile/Kconfig entries and CONFIG_LSM.
# ==========================================================
if [ "$BBG_ENABLE" = true ]; then
    echo "Integrating Baseband-guard ($BBG_REF)..."
    if [ ! -d Baseband-guard/.git ]; then
        git clone --filter=blob:none --no-checkout --quiet \
            https://github.com/vc-teahouse/Baseband-guard.git Baseband-guard
    fi
    if ! git -C Baseband-guard cat-file -e "${BBG_REF}^{commit}" 2>/dev/null; then
        git -C Baseband-guard fetch --depth 1 origin "$BBG_REF"
    fi
    git -C Baseband-guard checkout --detach --quiet "$BBG_REF"
    ln -sfn ../Baseband-guard security/baseband-guard
    grep -qs 'baseband-guard/' security/Makefile || \
        echo 'obj-$(CONFIG_BBG) += baseband-guard/' >> security/Makefile
    python3 - <<'PYEOF'
from pathlib import Path
p = Path('security/Kconfig')
s = p.read_text()
line = 'source "security/baseband-guard/Kconfig"'
if line not in s:
    idx = s.rfind('\nendmenu')
    s = s[:idx] + '\n' + line + s[idx:]
    p.write_text(s)
PYEOF
    sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' security/Kconfig
    echo "  BBG source linked and CONFIG_LSM updated"
fi

if [ $KSU_ENABLE -eq 1 ]; then
    echo "KSU is enabled"
    # KSU 源码版本：沿用 OnePlus 工作流的 KSU_META 约定
    #   管理器分支名/内置分支名/自定义版本标识(可省略)/回退提交hash(可省略)
    # 留空使用 LG V60 已验证的版本（run 43839429369）。新版 main 需要内核侧
    # SUSFS UID filter 接口，当前 V60 的 SUSFS v2.3.0 基线尚未提供。
    # 显式传 main/main// 可跟随上游，或传 main/main//<hash> 指定提交。
    KSU_META="${KSU_META:-main/main//}"
    if [ "$(printf '%s' "$KSU_META" | tr -cd '/' | wc -c)" -lt 3 ]; then
        echo "错误: KSU_META 参数缺少必要的分隔符 '/'，格式应为: 管理器分支名/内置分支名/自定义标识(可省略)/提交hash(可省略)"
        exit 1
    fi
    IFS='/' read -r KSU_MANAGER_BRANCH KSU_BUILTIN_BRANCH KSU_CUSTOM_TAG MANUAL_HASH <<< "$KSU_META"
    KSU_MANAGER_BRANCH=${KSU_MANAGER_BRANCH:-main}
    KSU_BUILTIN_BRANCH=${KSU_BUILTIN_BRANCH:-main}
    echo "KSU_META: 管理器分支=$KSU_MANAGER_BRANCH 内置分支=$KSU_BUILTIN_BRANCH 自定义标识=${KSU_CUSTOM_TAG:-未启用} 手动hash=${MANUAL_HASH:-未启用}"
    if [ -f .gitmodules ] && grep -q 'path = KernelSU' .gitmodules; then
        # 用 blob-filtered clone 取固定提交：保留完整提交历史（KSU_VERSION 依赖
        # rev-list --count），但不下载历史 blob，避免 CI 里 unshallow 失败/超时。
        # 补丁是 plain git apply，gitlink 还没进 index，先按路径 stage 一下。
        git add .gitmodules KernelSU 2>/dev/null || true
        SU_SHA=$(git ls-files -s KernelSU 2>/dev/null | awk '$1=="160000"{print $2}' | head -n1)
        [ -n "${SU_SHA:-}" ] || SU_SHA=$(git ls-tree HEAD KernelSU 2>/dev/null | awk '{print $3}')
        # plain `git apply` 不会把 160000 的 gitlink 放进 index，最后从补丁本身读固定提交
        [ -n "${SU_SHA:-}" ] || SU_SHA=$(grep -h '^+Subproject commit ' "$LG60_PATCH_DIR"/*.patch 2>/dev/null | awk '{print $3}' | head -n1)
        if [ -n "${SU_SHA:-}" ] && [ ! -f KernelSU/kernel/Kbuild ]; then
            echo "KernelSU: blob-filtered clone at $SU_SHA"
            rm -rf KernelSU .git/modules/KernelSU
            git clone --filter=blob:none --no-checkout --quiet \
                https://github.com/Baka-SU/BakaSU.git KernelSU
            git -C KernelSU checkout --detach "$SU_SHA"
        fi
        if [ "$LG60_EVOX" = true ] && [ "$SUSFS_ENABLE" = true ] && [ -f KernelSU/kernel/Kconfig ]; then
            # SUSFS 与 MANUAL_HOOK 在 BakaSU 里是同一个 choice。改成"手动 hook
            # + SUSFS 子选项"，让 init.rc 注入走 AUTO_INITRC_HOOK 的 LSM 路径
            # （SUSFS 分支的 inline ksys_read 注入在 4.19 上不生效，会让
            # ksud post-fs-data 整条链不执行）。
            python3 - KernelSU/kernel/Kconfig <<'KCONF_EOF'
import re, sys
p = sys.argv[1]
s = open(p).read()
ch, ec = s.index('choice'), s.index('endchoice')
if re.search(r'\nconfig KSU_SUSFS\n', s[ch:ec]):
    start = s.index('\nconfig KSU_SUSFS\n', ch)
    end = s.index('endchoice', start)
    s = s[:start] + '\n' + s[end:]
    s = s.replace('endchoice\n', 'endchoice\n\nconfig KSU_SUSFS\n'
                  '\tbool "SUSFS Inline Hook (manual hook mode)"\n'
                  '\tdepends on KSU && KSU_MANUAL_HOOK\n'
                  '\tdefault y\n'
                  '\thelp\n'
                  '\t  Compile the SUSFS kernel hooks while the manual hook method is\n'
                  '\t  selected above. Kernel side integration still has to exist.\n', 1)
    open(p, 'w').write(s)
KCONF_EOF
            # SUSFS 分支定义了 ksu_is_init_rc_hook_enabled，但 AUTO_INITRC_HOOK
            # 的 LSM 钩子引用 ksu_init_rc_hook；同时开启时后者没定义，链接报
            # undefined symbol。在 SUSFS 分支补一个同义的静态键。
            python3 - KernelSU/kernel/runtime/ksud_integration.c <<'INITRC_EOF'
import sys
p = sys.argv[1]
s = open(p).read()
marker = 'DEFINE_STATIC_KEY_TRUE(ksu_is_init_rc_hook_enabled);\n'
if 'ksu_is_init_rc_hook_enabled);\n#if defined(CONFIG_KSU_MANUAL_HOOK_AUTO_INITRC_HOOK)' not in s and marker in s:
    s = s.replace(marker, marker +
        '#if defined(CONFIG_KSU_MANUAL_HOOK_AUTO_INITRC_HOOK) && defined(KSU_COMPAT_USE_STATIC_KEY)\n'
        'DEFINE_STATIC_KEY_TRUE(ksu_init_rc_hook);\n'
        '#endif\n', 1)
    old = ('        if (static_key_enabled(&ksu_is_init_rc_hook_enabled))\n'
           '            static_branch_disable(&ksu_is_init_rc_hook_enabled);\n')
    new = (old +
        '#if defined(CONFIG_KSU_MANUAL_HOOK_AUTO_INITRC_HOOK) && defined(KSU_COMPAT_USE_STATIC_KEY)\n'
        '        if (static_key_enabled(&ksu_init_rc_hook))\n'
        '            static_branch_disable(&ksu_init_rc_hook);\n'
        '#endif\n')
    if old in s:
        s = s.replace(old, new, 1)
    open(p, 'w').write(s)
INITRC_EOF
        fi
    fi
    if [ -f KernelSU/kernel/Kbuild ]; then
        echo "KernelSU submodule ready at $(git -C KernelSU rev-parse --short HEAD) ($(git -C KernelSU rev-list --count HEAD) commits)"
    else
        curl -LSs "https://raw.githubusercontent.com/Baka-SU/BakaSU/${KSU_MANAGER_BRANCH}/kernel/setup.sh" | bash -s "$KSU_BUILTIN_BRANCH"
    fi

    if [ -n "$MANUAL_HASH" ]; then
        echo "回退到指定提交: $MANUAL_HASH"
        if ! git -C KernelSU cat-file -e "${MANUAL_HASH}^{commit}" 2>/dev/null; then
            git -C KernelSU fetch origin "$KSU_BUILTIN_BRANCH"
        fi
        git -C KernelSU checkout --detach "$MANUAL_HASH"
    fi

    # Match BakaSU's Kbuild: use the embedded commit, not the moving manager branch.
    KSU_VERSION=$(git -C KernelSU rev-list --count HEAD)
    KSU_VERSION=$((KSU_VERSION + 30700))
    if [ -n "$KSU_CUSTOM_TAG" ]; then
        KSU_VERSION="${KSU_VERSION}-${KSU_CUSTOM_TAG}"
    fi
    echo "KSU_VERSION: $KSU_VERSION"
    
    if [ -n "$GITHUB_ENV" ]; then
        echo "KSUVER=$KSU_VERSION" >> "$GITHUB_ENV"
    fi

    # Android 16 su-session fd scope fix：上游已收编，本地不再打补丁。
    # BakaSU 052ca277（kernel: compat for old version of susfs ...）把
    # TIF_PROC_IN_KSU_EXECVE 的置位与守卫从 CONFIG_KSU_MANUAL_HOOK 里移出：
    # sucompat.h 在 SUSFS 分支直接定义该标志、do_ksu_handle_execveat_sucompat()
    # 无条件 set_thread_flag()、ksu_handle_post_execve() 也无条件先判该标志。
    # 语义与此前的本地补丁一致：只有 exec 了 su→ksud 的那个进程拿到
    # [ksu_driver_su] fd，zygote64 不再中招，故删除本地补丁；否则上游重构
    # 会让锚点失配并把构建卡在 exit 1（2026-09-12 即因此失败过一次）。
else
    echo "KSU is disabled"
fi

# ==========================================================
# SUSFS 由 patches/lgv60/0002 提供，这里不再逐个下载上游补丁。
# ==========================================================

# ==========================================================
# NoMount 内核集成（可选，默认关；workflow 输入 nomount）
# ----------------------------------------------------------
# 上游：maxsteeel/nomount。它做的不是挂载，而是在 VFS 层劫持目标
# superblock/inode 的 s_op / i_op / f_op / d_op 与 sb->s_xattr，在路径解析和
# readdir 上直接合成条目（注入 / whiteout），因此不写挂载表、/proc/mounts 干净，
# 代价是必须在内核里跑：要么编进内核（这里走这条），要么针对本树编 LKM。
# LG V60 是 4.19，上游 release ZIP 里预编译的 LKM 只覆盖 android12-5.10 到
# android16-6.12，落到 4.19 加载不了，所以只能内置。
#
# 只做三件事（等价于上游 kernel/setup.sh，用 tarball 而不是
# git clone + 软链，避免引入 git 依赖和指向仓库外的软链）：
#   1. 把 kernel/src/* 拷进 fs/nomount/
#   2. fs/Makefile 追加 obj-$(CONFIG_NOMOUNT) += nomount/
#   3. fs/Kconfig 在最后一个 endmenu 之前插入 source "fs/nomount/Kconfig"
#
# 设备侧还要另装**同版本**的 NoMount 模块 ZIP（NoMount-v<版本>-release.zip）：
# 它的 metamount.sh 检测到内置支持后会跳过加载 LKM，只把 bin/nm 和 UID 规则
# 用起来。内核侧与 bin/nm 走同一份 keyring 协议，**两边版本必须一致**。
# 因此构建时始终自动解析上游最新 release tag，设备侧装同一最新版模块即可
# （不支持固定版本）。
# ==========================================================
if [ "$NOMOUNT_ENABLE" = "true" ]; then
    # 始终使用上游最新 release tag；解析失败则中止构建（不提供固定版本）。
    # CI 共享 IP 上未认证 API 常被限流，因此带 GITHUB_TOKEN，并回退到 git tag 排序。
    NOMOUNT_REF=""
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        NOMOUNT_REF=$(curl -fsSL --retry 3 --max-time 30 \
            -H "Authorization: Bearer $GITHUB_TOKEN" \
            "https://api.github.com/repos/maxsteeel/nomount/releases/latest" 2>/dev/null |
            sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)
    fi
    if [ -z "$NOMOUNT_REF" ]; then
        NOMOUNT_REF=$(curl -fsSL --retry 3 --max-time 30 \
            "https://api.github.com/repos/maxsteeel/nomount/releases/latest" 2>/dev/null |
            sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)
    fi
    if [ -z "$NOMOUNT_REF" ]; then
        NOMOUNT_REF=$(git ls-remote --tags --refs https://github.com/maxsteeel/nomount 2>/dev/null |
            sed 's#.*refs/tags/##' | grep '^v' | sort -V | tail -n1)
    fi
    if [ -z "$NOMOUNT_REF" ]; then
        echo "ERROR: 无法解析 NoMount 最新版本（API 与 git ls-remote 均失败），构建中止。" >&2
        exit 1
    fi
    echo "Integrating NoMount ($NOMOUNT_REF) into the kernel tree..."
    if [ -f fs/nomount/nomount.c ] && grep -q 'fs/nomount/Kconfig' fs/Kconfig; then
        echo "NoMount already integrated in this tree, skip download"
    else
        NOMOUNT_TMP=$(mktemp -d)
        curl -fsSL "https://github.com/maxsteeel/nomount/archive/refs/tags/${NOMOUNT_REF}.tar.gz" |
            tar xz -C "$NOMOUNT_TMP"
        mkdir -p fs/nomount
        cp -f "$NOMOUNT_TMP"/*/kernel/src/* fs/nomount/
        rm -rf "$NOMOUNT_TMP"
    fi

    grep -q 'CONFIG_NOMOUNT' fs/Makefile ||
        printf '\nobj-$(CONFIG_NOMOUNT) += nomount/\n' >>fs/Makefile

    if ! grep -q 'fs/nomount/Kconfig' fs/Kconfig; then
        awk '/^endmenu/ { last=NR } { l[NR]=$0 } END { for (i=1;i<=NR;i++) { if (i==last) print "source \"fs/nomount/Kconfig\""; print l[i] } }' \
            fs/Kconfig >fs/Kconfig.tmp && mv fs/Kconfig.tmp fs/Kconfig
    fi

    echo "  fs/nomount/: $(ls fs/nomount | tr '\n' ' ')"
    echo "  fs/Makefile: $(grep -n 'CONFIG_NOMOUNT' fs/Makefile)"
    echo "  fs/Kconfig:  $(grep -n 'fs/nomount/Kconfig' fs/Kconfig)"
else
    echo "NoMount disabled"
fi

# Clear Previous Build
rm -rf out/
rm -rf anykernel/

echo "Clone AnyKernel3 for packing kernel (repo: https://github.com/kiy017/AnyKernel3)"
git clone https://github.com/kiy017/AnyKernel3.git -b master --single-branch --depth=1 anykernel
if [ "$LG60_EVOX" = true ]; then
    # 这棵树的模块留在 stock /vendor（ABI 已对齐），而该 AK3 模板会把 modules/
    # 通过 mount -o remount /system 推到只读分区并报错；直接关掉模块推送。
    sed -i 's/^do\.modules=1/do.modules=0/' anykernel/anykernel.sh
    grep -m1 '^do\.modules=' anykernel/anykernel.sh
fi

# ------------- Building Kernel -------------
echo "Building Kernel......"

if [ "$LG60_EVOX" = true ]; then
    make $MAKE_ARGS vendor/kona-perf_defconfig
    make $MAKE_ARGS vendor/timelm.config
    make $MAKE_ARGS vendor/timelm-bakasu.config
    # Droidspaces core options live in their own fragment so patch 0006 does
    # not depend on whether the IPv6 NAT patch (0005) was applied.
    if [ "$DROIDSPACES_ENABLE" = true ] && [ -f arch/arm64/configs/vendor/timelm-droidspaces.config ]; then
        make $MAKE_ARGS vendor/timelm-droidspaces.config
    fi
    make $MAKE_ARGS olddefconfig
    if [ "$BBG_ENABLE" = true ]; then
        scripts/config --file out/.config -e BBG
    fi
else
    make $MAKE_ARGS ${TARGET_DEVICE}_defconfig
    if [ "$BBG_ENABLE" = true ]; then
        scripts/config --file out/.config -e BBG
    fi
fi

# ==========================================================
# Pin the kernel release string to the stock one
# ----------------------------------------------------------
# Stock LineageOS/Axion kernel release:
#   4.19.325-cip133-st17-perf-g29902cf733dc
# composed of 4.19.325 (Makefile VERSION.PATCHLEVEL.SUBLEVEL) plus the
# localversion suffix below.
#
# NOTE: this release part is NOT what gates module loading. With
# CONFIG_MODVERSIONS=y the kernel's same_magic() skips everything up to
# the first space when the module carries symbol CRCs, so only the flags
# (SMP preempt mod_unload modversions aarch64) and the CRCs are compared.
# Verified on device: modules whose vermagic carries
# "-cip133-st17-perf-g29902cf733dc" load fine into a kernel built without
# it. Pinning the string is only about reporting the same release as the
# stock kernel, which some ROM components and apps inspect.
#
# scripts/setlocalversion is the only place that appends the localversion
# (see its own ${CONFIG_LOCALVERSION}${LOCALVERSION} line), and it would
# also append "-g<our-sha>" / "-dirty". So give it a fixed output instead
# of relying on localversion* files and git describe.
# CONFIG_MODVERSIONS is intentionally left untouched: it must stay in sync
# with the stock module flags.
# ==========================================================
if [ "$LG60_EVOX" != true ]; then
echo "=========================================="
echo "Pinning kernel release to the stock one"
echo "Target: 4.19.325-cip133-st17-perf-g29902cf733dc"
echo "=========================================="

rm -f localversion localversion-cip localversion-st

scripts/config --file out/.config \
    --set-str CONFIG_LOCALVERSION "" \
    --disable CONFIG_LOCALVERSION_AUTO

if [ -f scripts/setlocalversion ] && [ ! -f scripts/setlocalversion.orig ]; then
    cp scripts/setlocalversion scripts/setlocalversion.orig
    printf '#!/bin/sh\n# Fixed output so KERNELRELEASE matches the stock release exactly\necho "-cip133-st17-perf-g29902cf733dc"\n' > scripts/setlocalversion
    chmod +x scripts/setlocalversion
fi

echo "Kernel release pinned to: 4.19.325-cip133-st17-perf-g29902cf733dc"
echo ""
else
    echo "Evolution X tree: keep its own kernel release string"
fi

if [ $KSU_ENABLE -eq 1 ]; then
    if [ "$LG60_EVOX" = true ]; then
        # timelm-bakasu.config 已经写死了 SUSFS 选择与全部子项；这里只补
        # 与 KSU/SUSFS 依赖相关的开关，绝不 -e KSU_MANUAL_HOOK（它与
        # KSU_SUSFS 是同一个 choice，会把 SUSFS 顶掉）。
        scripts/config --file out/.config \
            -e KSU \
            -e THREAD_INFO_IN_TASK
        if [ "$SUSFS_ENABLE" = true ]; then
            scripts/config --file out/.config \
                -e KSU_SUSFS \
                -e TMPFS_XATTR \
                -e TMPFS_POSIX_ACL
        fi
    else
        scripts/config --file out/.config \
            -e KSU \
            -e THREAD_INFO_IN_TASK \
            -e KSU_SUSFS \
            -e KSU_SUSFS_SUS_PATH \
            -e KSU_SUSFS_SUS_MOUNT \
            -e KSU_SUSFS_SUS_KSTAT \
            -e KSU_SUSFS_SUS_KSTAT_REDIRECT \
            -e KSU_SUSFS_SPOOF_UNAME \
            -e KSU_SUSFS_ENABLE_LOG \
            -e KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS \
            -e KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
            -e KSU_SUSFS_OPEN_REDIRECT \
            -e KSU_SUSFS_SUS_MAP \
            -e KSU_SUSFS_AUTO_ADD_SUS_KSU_DEFAULT_MOUNT \
            -e KSU_MULTI_MANAGER_SUPPORT \
            -e KSU_SUSFS_AUTO_ADD_SUS_BIND_MOUNT \
            -e TMPFS_XATTR \
            -e TMPFS_POSIX_ACL
    fi
    
    # Handle KPM option
    if [ "$KPM_OPTION" = "KPM" ]; then
        echo "Enabling KPM (Kernel Patch Manager)..."
        scripts/config --file out/.config -e KPM
    elif [ "$KPM_OPTION" = "KPN" ]; then
        echo "Enabling KPN (Kernel Patch Native)..."
        scripts/config --file out/.config -d KPM
        # KPN uses native kernel patching, no special config needed
    else
        echo "KPM/KPN disabled"
        scripts/config --file out/.config -d KPM
    fi
else
    scripts/config --file out/.config -d KSU
fi

# ==========================================================
# NoMount config
# ----------------------------------------------------------
# 上游 Kconfig 是 `default y`：只要 fs/nomount/Kconfig 被 source 进 fs/Kconfig，
# defconfig 解析时它就会自动变 y。这里显式 -e 是把意图写死（上游将来改成
# default n 也不会掉链子），并立刻确认解析生效——Kconfig 挂接写错却在编译半小时
# 之后才暴露，是最贵的失败方式。
# 关掉时：CI 每次都是干净检出，fs/nomount 不存在，无需处理；本地脏树里若还留着
# 上一轮拷进去的 fs/nomount，`default y` 会让它照样被编进去，故显式 -d 关掉。
# ==========================================================
if [ "$NOMOUNT_ENABLE" = "true" ]; then
    scripts/config --file out/.config -e NOMOUNT
    if ! grep -q '^CONFIG_NOMOUNT=y' out/.config; then
        echo "ERROR: CONFIG_NOMOUNT is not set - the fs/Kconfig hook did not take effect"
        exit 1
    fi
    echo "NoMount enabled (CONFIG_NOMOUNT=y)"
elif [ -d fs/nomount ]; then
    echo "WARN: fs/nomount is still present in this tree; forcing CONFIG_NOMOUNT off"
    scripts/config --file out/.config -d NOMOUNT
fi

# Handle Re:Kernel option
if [ "$RE_KERNEL_ENABLE" = "true" ]; then
    echo "Enabling Re:Kernel..."
    scripts/config --file out/.config -e REKERNEL
    
    # Handle NETFILTER option (part of Re:Kernel Network)
    if [ "$NETFILTER_ENABLE" = "true" ]; then
        echo "Enabling Re:Kernel Network (NETFILTER)..."
        scripts/config --file out/.config -e REKERNEL_NETWORK
    else
        echo "Re:Kernel Network (NETFILTER) disabled"
        scripts/config --file out/.config -d REKERNEL_NETWORK
    fi
else
    echo "Re:Kernel disabled"
    scripts/config --file out/.config -d REKERNEL -d REKERNEL_NETWORK
fi

# Handle CCM (Network Congestion Control - BBRv1)
if [ "$CCM_ENABLE" = "true" ]; then
    echo "Enabling CCM (BBRv1 + ECN)..."
    scripts/config --file out/.config \
        -e TCP_CONG_ADVANCED \
        -e TCP_CONG_BBR \
        -e TCP_CONG_CUBIC \
        -e TCP_CONG_WESTWOOD \
        -e TCP_CONG_HTCP \
        -e NET_SCH_FQ \
        -e NET_SCH_FQ_CODEL \
        -e DEFAULT_BBR \
        --set-str DEFAULT_TCP_CONG "bbr"
    echo "CCM enabled: BBRv1 congestion control with FQ qdisc"
else
    echo "CCM disabled, using default CUBIC"
fi

# ==========================================================
# droid_spaces —— 已于 2026-09-10 整体移除
# ----------------------------------------------------------
# 原开关组（master + ds_pid_ipc_ns / ds_sysvipc / ds_posix_mqueue /
# ds_user_ns / ds_devtmpfs / ds_xt）提供不了容器真正需要的 IPC namespace：
# IPC_NS 只能由 SYSVIPC 或 POSIX_MQUEUE 带出（init/Kconfig:
# IPC_NS depends on (SYSVIPC || POSIX_MQUEUE)，且 default y），而这两者会改
# struct nsproxy / struct task_struct 的布局，实测破坏 710 / 577 个 stock
# 符号 CRC，构建被 guard 拒绝（实验矩阵见 docs/LG_V60_FEATURES_AND_ABI.md）。
# 剩下的那部分配置（PID_NS / USER_NS / DEVTMPFS / XT_MATCH_RECENT）单独存在
# 不构成可用特性，故不再作为构建开关暴露。
#
# 需要时手动加回（ABI 中性部分）：
#   scripts/config --file out/.config -e NAMESPACES -e PID_NS -e USER_NS \
#       -e DEVTMPFS -e DEVTMPFS_MOUNT -e NETFILTER_XT_MATCH_RECENT
# 连 IPC ns 一起要（会破坏 ABI、构建被拒绝）：
#   scripts/config --file out/.config -e SYSVIPC -e SYSVIPC_SYSCTL \
#       -e SYSVIPC_COMPAT
# 根治路线（让设备加载与内核同源的模块，之后这些限制才消失）：
#   docs/LG_V60_ROOT_FIX_ANALYSIS.md
#
# 刷入后仍值得验证的项：
#   adb shell getprop sys.boot_completed                       # 期望 1
#   adb shell su -c 'wc -l /proc/modules'                      # 期望 34
#   adb shell 'cmd wifi status | head -3'                      # 期望 connected
#   adb shell su -c 'zcat /proc/config.gz | grep -E "IP6_NF_NAT"'
# ==========================================================

# ==========================================================
# IPv6 NAT (optional, default off)
# ----------------------------------------------------------
# 与 SukiSU-Ultra 分支 workflow 里 NETFILTER 组中的 IPv6 NAT 部分保持一致，
# 使两个分支的该特性定义相同。IP6_NF_NAT 是开关，其余目标选项依赖它，
# 同一次 scripts/config 调用里一起写进 .config 后由 kconfig 解析生效。
# 刷入后验证：
#   adb shell su -c 'zcat /proc/config.gz | grep -E "IP6_NF_NAT|NFT_NAT_IPV6"'
# ==========================================================
if [ "$IPV6_NAT_ENABLE" = "true" ] && [ "$LG60_EVOX" != true ]; then
    echo "Enabling IPv6 NAT / Redirect support..."
    scripts/config --file out/.config \
        -e IP6_NF_NAT \
        -e NF_NAT_MASQUERADE_IPV6 \
        -e IP6_NF_TARGET_MASQUERADE \
        -e IP6_NF_TARGET_REDIRECT \
        -e IP6_NF_TARGET_NPT \
        -e NF_TABLES_IPV6 \
        -e NFT_NAT_IPV6
    echo "IPv6 NAT enabled: MASQUERADE / REDIRECT / DNAT-SNAT / NPT"
else
    echo "IPv6 NAT disabled (default)"
fi

# ==========================================================
# unicode_bypass（可选，默认关；workflow 输入 unicode_bypass）
# ----------------------------------------------------------
# 去掉 fs/unicode 里 ignore_init() 对 Default_Ignorable_Code_Point 的处理，使含
# 不可见字符的文件名在 NFD/NFDICF 归一化下不再被抹平（社区做法，详见本地
# docs/LG_V60_FEATURES_AND_ABI.md 第十四节）。
# 做法：删 mkutf8data.c 的 ignore_init() 及其调用 → 用 Unicode 12.1.0 的 7 个 UCD
# 文件（sha1 校验）重新生成 → 覆盖 utf8data.h_shipped（正常构建会用 shipped 覆盖
# utf8data.h，所以必须改 shipped 才真正生效）。
# 注意：不要与 CONFIG_UNICODE_NORMALIZATION_SELFTEST 同开（其期望值是 stock 表）。
# ==========================================================
if [ "$UNICODE_BYPASS_ENABLE" = "true" ] && [ "$LG60_EVOX" != true ]; then
    echo "Applying unicode bypass (regenerating fs/unicode tables)..."
    (
      set -e
      cd fs/unicode
      mkdir -p .ucd
      UCD=https://www.unicode.org/Public/12.1.0/ucd
      for f in CaseFolding.txt DerivedAge.txt DerivedCoreProperties.txt \
               NormalizationCorrections.txt NormalizationTest.txt UnicodeData.txt; do
          [ -s ".ucd/$f" ] || curl -fsSL "$UCD/$f" -o ".ucd/$f"
      done
      [ -s .ucd/DerivedCombiningClass.txt ] || curl -fsSL "$UCD/extracted/DerivedCombiningClass.txt" -o .ucd/DerivedCombiningClass.txt
      printf "%s\n" \
        "dc9245f6803c4ac99555c361f5052e0b13eb779b  CaseFolding.txt" \
        "3281104f237184cdb5d869e86eb8573678ada7da  DerivedAge.txt" \
        "2f5f995ccb96e0fa84b15151b35d5e2681535175  DerivedCombiningClass.txt" \
        "5b8698a3fcd5018e1987f296b02e2c17e696415e  DerivedCoreProperties.txt" \
        "cd83935fbc012345d8792d2c704f69497e753835  NormalizationCorrections.txt" \
        "ea419aae505b337b0d99a83fa83fe58ddff7c19f  NormalizationTest.txt" \
        "dc973c0fc93d6f09d9ab9f70d1c9f89c447f0526  UnicodeData.txt" \
        > /tmp/ucd.sha1
      ( cd .ucd && sha1sum -c /tmp/ucd.sha1 )
      python3 - <<'PYEOF'
import pathlib
p = pathlib.Path('mkutf8data.c')
t = p.read_text()
if 'static void ignore_init(void)' in t:
    lines = t.split(chr(10))
    s = next(i for i, l in enumerate(lines) if l == 'static void ignore_init(void)')
    e = next(i for i in range(s + 1, len(lines)) if lines[i] == '}')
    del lines[s:e + 1]
    t = chr(10).join(lines)
    t = t.replace(chr(9) + 'ignore_init();' + chr(10), '', 1)
    p.write_text(t)
    print('  ignore_init removed (%d lines)' % (e - s + 1))
else:
    print('  ignore_init already absent, skip')
PYEOF
      gcc -O2 -o /tmp/mkutf8data mkutf8data.c
      /tmp/mkutf8data -a .ucd/DerivedAge.txt -c .ucd/DerivedCombiningClass.txt \
        -p .ucd/DerivedCoreProperties.txt -d .ucd/UnicodeData.txt \
        -f .ucd/CaseFolding.txt -n .ucd/NormalizationCorrections.txt \
        -t .ucd/NormalizationTest.txt -o utf8data.h
      cp utf8data.h utf8data.h_shipped
      echo "  generated table: $(wc -c < utf8data.h_shipped) bytes (stock 330943)"
      rm -rf .ucd /tmp/mkutf8data /tmp/ucd.sha1
    )
fi
if [ "$LG60_EVOX" != true ]; then
# ==========================================================
# 低风险特性包（ABI 中性，2026-09-12；经 ABI 实测校正）
# ----------------------------------------------------------
# 只保留不会改变“被导出函数签名引用的结构体”的选项。判定依据：先算各选项的
# Kconfig select 闭包，再全树扫描“结构体内部由这些宏守护的字段”。
#   NET_SCH_CAKE / NET_SCH_PIE        排队算法（缓冲膨胀 / 行尾丢包）
#   NETFILTER_XT_TARGET_HL            iptables -j TTL/HL（热点共享绕过 TTL 检测）
#   SQUASHFS / ISO9660_FS / UDF_FS / CIFS   外接存储、镜像、SMB
#   CRYPTO_LZ4HC                      给 zram 多一档压缩算法
#   MACVLAN                           部分 VPN / 热点共存场景
#   F2FS_FS_COMPRESSION + 三个算法      仅提供能力，需挂载参数才生效；其结构体改动
#                                     只在 fs/f2fs 内部（extent_info / f2fs_sb_info），
#                                     stock 基线符号不引用它们
#   KPROBES                           部分内核模块 / 调试工具依赖
#   CRYPTO_LZ4KD                      华为 lz4kd（内核 fork@24882a81 已加入），
#                                     选用：echo lz4kd > /sys/block/zram0/comp_algorithm
#   （nftables 未纳入，见下方排除清单）
#
# 已知被排除、实测会破坏 ABI 的项（要用必须走“让设备加载自编模块”的根治路线）：
#   ZSMALLOC_STAT  —— 它 select DEBUG_FS，而 DEBUG_FS 给 93 个结构体加字段
#                     （含 include/linux/backing-dev-defs.h 的 struct backing_dev_info，
#                     被 struct super_block.s_bdi 引用），实测 246 个 stock 符号 CRC 变化
#   NF_TABLES      —— 2026-09-12 实测（run 34678040984）：mismatched 192/1327，
#                     因它往 struct net 加字段（include/net/net_namespace.h:133
#                     的 netns_nftables），而 struct net 被大量导出符号引用。
#                     连带注意：IPv6 NAT 段里的 NF_TABLES_IPV6 / NFT_NAT_IPV6 被
#                     net/ipv6/netfilter/Kconfig 的 “if NF_TABLES” 包裹，因此在
#                     NF_TABLES 关闭时它们不生效（保留是为将来根治路线留位）。
# 想撤掉某一项：把对应 -e 改成 -d，或删掉该行。
# ==========================================================
echo "Enabling low-risk ABI-neutral feature pack..."
scripts/config --file out/.config \
    -e NET_SCH_CAKE \
    -e NET_SCH_PIE \
    -e NETFILTER_XT_TARGET_HL \
    -e SQUASHFS \
    -e ISO9660_FS \
    -e UDF_FS \
    -e CIFS \
    -e CRYPTO_LZ4HC \
    -e MACVLAN \
    -e F2FS_FS_COMPRESSION \
    -e F2FS_FS_LZ4 \
    -e F2FS_FS_LZ4HC \
    -e F2FS_FS_ZSTD \
    -e KPROBES \
    -e CRYPTO_LZ4KD
else
    echo "Evolution X tree: skip the legacy low-risk feature pack (not part of the verified config)"
fi
# ==========================================================

make $MAKE_ARGS -j$(nproc)

# Check if kernel image exists
if [ -f "out/arch/arm64/boot/Image" ]; then
    echo "The file [out/arch/arm64/boot/Image] exists. Kernel Build successfully."
else
    echo "The file [out/arch/arm64/boot/Image] does not exist. Seems Kernel build failed."
    exit 1
fi

# ==========================================================
# NoMount 后置校验
# ----------------------------------------------------------
# 只写进 .config 不等于编进去了：配置项存在但目录没进 Makefile（或反之）都会
# 得到一个"假装有 NoMount"的内核，设备侧 metamount.sh 会报 kernel not patched
# 并把自己 disable 掉。这里查两处硬证据：目标文件被编出，且内核侧的 keyring
# 入口 nm_key_type 真的链进了 vmlinux。
# llvm-nm 来自 NDK 工具链（build.sh 顶部已把它加进 PATH）。
# ==========================================================
if [ "$NOMOUNT_ENABLE" = "true" ]; then
    if [ ! -f out/fs/nomount/nomount.o ]; then
        echo "ERROR: out/fs/nomount/nomount.o is missing - CONFIG_NOMOUNT did not build"
        exit 1
    fi
    if ! llvm-nm out/vmlinux | grep -q ' nm_key_type$'; then
        echo "ERROR: nm_key_type is not linked into vmlinux - NoMount is not usable"
        exit 1
    fi
    echo "NoMount verified: out/fs/nomount/nomount.o + nm_key_type in vmlinux"
fi

# Patch Kernel For KPM Support
if [ $KSU_ENABLE -eq 1 ] && [ "$KPM_OPTION" = "KPM" ]; then
    echo "Applying KPM patch..."
    cd out/arch/arm64/boot/
    wget https://github.com/SukiSU-Ultra/SukiSU_KernelPatch_patch/releases/download/0.13.0/patch_linux
    chmod +x patch_linux
    ./patch_linux
    rm Image
    mv oImage Image
    cd -
    echo "KPM patch applied successfully"
else
    echo "KPM patch skipped (KPM_OPTION=$KPM_OPTION)"
fi

echo "Generating [out/arch/arm64/boot/dtb]......"
find out/arch/arm64/boot/dts -name '*.dtb' -exec cat {} + >out/arch/arm64/boot/dtb

rm -rf anykernel/kernels/

# Genrate Image-dtb
if [ ! -f "out/arch/arm64/boot/Image.gz" ] && [ -f "out/arch/arm64/boot/Image" ]; then
    echo "Merging Image.gz and compiled DTBs into integrated image..."
    cat out/arch/arm64/boot/Image $(find out/arch/arm64/boot/dts/ -name "*.dtb") > out/arch/arm64/boot/Image-dtb
    echo "Generated integrated Image-dtb binary!"
fi

# Fix and copy modules
if grep -q "CONFIG_MODULES=y" "out/.config"; then
    echo "Compiling and installing modules..."
    MODULES_OUT="$(pwd)/out/modules_out"
    rm -rf "$MODULES_OUT"
    
    #Specify Modules path
    make $MAKE_ARGS INSTALL_MOD_PATH="$MODULES_OUT" modules_install
    
    if [ -d "$MODULES_OUT/lib/modules" ]; then
        echo "Translating kernel build footprints to exact stock firmware signatures..."
        TARGET_KV_DIR=$(find "$MODULES_OUT/lib/modules" -mindepth 1 -maxdepth 1 -type d | head -n 1)
        FLAT_STAGE="$MODULES_OUT/flat_modules"
        mkdir -p "$FLAT_STAGE"
        
        # Rename audio Modules
        find "$TARGET_KV_DIR/kernel/techpack/audio" -name "*.ko" 2>/dev/null | while read -r audio_mod; do
            base_name=$(basename "$audio_mod" ".ko")
            if [ "$base_name" = "machine_dlkm" ]; then
                cp "$audio_mod" "$FLAT_STAGE/audio_machine_kona.ko"
            else
                # Strip _dlkm suffix if present and prepend audio_
                clean_name=$(echo "$base_name" | sed 's/_dlkm//')
                cp "$audio_mod" "$FLAT_STAGE/audio_${clean_name}.ko"
            fi
        done
        
        # Reaname Wifi Module
        if [ -f "$TARGET_KV_DIR/kernel/drivers/staging/qcacld-3.0/wlan.ko" ]; then
            cp "$TARGET_KV_DIR/kernel/drivers/staging/qcacld-3.0/wlan.ko" "$FLAT_STAGE/qca_cld3_qca6390.ko"
        fi
        
        #Gather any remaining compiled system driver binaries
        find "$TARGET_KV_DIR/kernel" -name "*.ko" ! -path "*qcacld-3.0*" ! -path "*techpack/audio*" | while read -r misc_mod; do
            base_name=$(basename "$misc_mod")
            cp "$misc_mod" "$FLAT_STAGE/$base_name"
        done
        
        # Clean out original upstream nested kernel directory structures
        rm -rf "$TARGET_KV_DIR/kernel"
        rm -f "$TARGET_KV_DIR"/source "$TARGET_KV_DIR"/build
        
        # Swap corrected, flattened files directly into module execution root
        mv "$FLAT_STAGE"/* "$TARGET_KV_DIR/"
        rm -rf "$FLAT_STAGE"
        
        # Set file permissions
        find "$TARGET_KV_DIR" -name "*.ko" -type f -exec chmod 644 {} +

        # ==========================================================
        # 模块 ABI 校验：与官方 stock 模块逐符号对照
        # ----------------------------------------------------------
        # CONFIG_MODVERSIONS=y 时内核会逐符号比对 CRC（另有每个模块都带的合成
        # 符号 module_layout）。只要有一个符号对不上，对应 stock 模块就拒绝加载：
        #     <mod>: disagrees about version of symbol <sym>
        # 结果是 /proc/modules 为空、WiFi/音频全部消失（“掉驱动”）。
        #
        # 基线取自 ROM 的 /vendor/lib/modules/*.ko（ci/stock-symbol-crcs.txt），
        # “本内核 CRC”取自自编 .ko 的 __versions + out/Module.symvers。
        # 0 差异 = stock 模块能全部加载。拉不到基线时退化为只查 module_layout。
        # ==========================================================
        STOCK_CRC_FILE=/tmp/stock-symbol-crcs.txt
        AB_BRANCH="${GITHUB_REF_NAME:-dev}"
        rm -f "$STOCK_CRC_FILE"
        STOCK_MODULE_FILE=/tmp/stock-module-symbols.txt
        ABI_REPORT="${ABI_REPORT:-/tmp/abi-report.txt}"
        rm -f "$STOCK_MODULE_FILE"
        if [ "$LG60_EVOX" = true ]; then
            CRC_FILE_NAME=evox-2932-symbol-crcs.txt
            MOD_FILE_NAME=evox-2932-module-symbols.txt
        else
            CRC_FILE_NAME=stock-symbol-crcs.txt
            MOD_FILE_NAME=stock-module-symbols.txt
        fi
        if [ -n "${ABI_BASELINE_DIR:-}" ] && [ -f "$ABI_BASELINE_DIR/$CRC_FILE_NAME" ]; then
            cp "$ABI_BASELINE_DIR/$CRC_FILE_NAME" "$STOCK_CRC_FILE"
            echo "Using local ABI baseline: $ABI_BASELINE_DIR/$CRC_FILE_NAME"
        elif curl -fsSL "https://raw.githubusercontent.com/wTNTw/Action-Build/$AB_BRANCH/ci/$CRC_FILE_NAME" -o "$STOCK_CRC_FILE" 2>/dev/null; then
            echo "Fetched stock ABI baseline: $(grep -c '^[A-Za-z_]' "$STOCK_CRC_FILE") symbols (branch $AB_BRANCH)"
        else
            echo "WARN: cannot fetch ci/stock-symbol-crcs.txt from branch $AB_BRANCH"
            echo "WARN: falling back to module_layout-only check"
            rm -f "$STOCK_CRC_FILE"
        fi
        if [ -n "${ABI_BASELINE_DIR:-}" ] && [ -f "$ABI_BASELINE_DIR/$MOD_FILE_NAME" ]; then
            cp "$ABI_BASELINE_DIR/$MOD_FILE_NAME" "$STOCK_MODULE_FILE"
            echo "Using local module map: $ABI_BASELINE_DIR/$MOD_FILE_NAME"
        elif curl -fsSL "https://raw.githubusercontent.com/wTNTw/Action-Build/$AB_BRANCH/ci/$MOD_FILE_NAME" -o "$STOCK_MODULE_FILE" 2>/dev/null; then
            echo "Fetched stock module->symbol map: $(grep -c . "$STOCK_MODULE_FILE") entries (branch $AB_BRANCH)"
        else
            echo "WARN: cannot fetch ci/stock-module-symbols.txt (per-module impact report disabled)"
            rm -f "$STOCK_MODULE_FILE"
        fi

        MODCHECK_DIR="$TARGET_KV_DIR" STOCK_CRC_FILE="$STOCK_CRC_FILE" STOCK_MODULE_FILE="$STOCK_MODULE_FILE" ABI_REPORT="$ABI_REPORT" python3 - <<'MODCHECK_PYEOF'
import glob
import os
import struct
import sys


def _out_init():
    pass

NL = chr(10)
report_lines = []


def out(msg=""):
    print(msg)
    report_lines.append(msg)


def flush_report(path):
    if not path:
        return
    try:
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(NL.join(report_lines) + NL)
        print("ABI report written: %s (%d lines)" % (path, len(report_lines)))
    except Exception as exc:
        print("WARN: cannot write ABI report to %s: %s" % (path, exc))


REPORT_PATH = os.environ.get("ABI_REPORT", "")

# ci/stock-module-symbols.txt: 每行 "<模块名> <符号>"，用于把差异符号映射回 stock 模块
sym2mods = {}
mod_syms = {}
_mod_file = os.environ.get("STOCK_MODULE_FILE", "")
if _mod_file and os.path.isfile(_mod_file):
    for _line in open(_mod_file, encoding="utf-8", errors="replace"):
        _parts = _line.split()
        if len(_parts) >= 2:
            _mod, _sym = _parts[0], _parts[1]
            sym2mods.setdefault(_sym, set()).add(_mod)
            mod_syms.setdefault(_mod, set()).add(_sym)


def impacted(symbols):
    """把符号集合映射回 stock 模块，返回 [(模块, 命中数)]，按命中数降序"""
    hits = {}
    for _s in symbols:
        for _m in sym2mods.get(_s, ()):
            hits[_m] = hits.get(_m, 0) + 1
    return sorted(hits.items(), key=lambda kv: (-kv[1], kv[0]))


def versions_of(path):
    try:
        d = open(path, "rb").read()
    except Exception:
        return {}
    if d[:4] != b"\x7fELF":
        return {}
    is64 = d[4] == 2
    e_shoff = struct.unpack_from("<Q", d, 0x28)[0] if is64 else struct.unpack_from("<I", d, 0x20)[0]
    e_shentsize = struct.unpack_from("<H", d, 0x3A)[0] if is64 else struct.unpack_from("<H", d, 0x2E)[0]
    e_shnum = struct.unpack_from("<H", d, 0x3C)[0] if is64 else struct.unpack_from("<H", d, 0x30)[0]
    e_shstrndx = struct.unpack_from("<H", d, 0x3E)[0] if is64 else struct.unpack_from("<H", d, 0x32)[0]

    def sec(i):
        off = e_shoff + i * e_shentsize
        name = struct.unpack_from("<I", d, off)[0]
        if is64:
            _f, _a, o, s = struct.unpack_from("<QQQQ", d, off + 8)
        else:
            _f, _a, o, s = struct.unpack_from("<IIII", d, off + 8)
        return name, o, s

    secs = [sec(i) for i in range(e_shnum)]
    so = secs[e_shstrndx][1]

    def sn(i):
        a = so + i
        b = d.index(b"\x00", a)
        return d[a:b].decode("ascii", "replace")

    out = {}
    for ni, o, s in secs:
        if sn(ni) != "__versions":
            continue
        for i in range(s // 64):
            base = o + i * 64
            crc = struct.unpack_from("<Q", d, base)[0] & 0xFFFFFFFF
            nm = d[base + 8: base + 64].split(b"\x00")[0].decode("ascii", "replace")
            if nm:
                out[nm] = crc
    return out


root = os.environ["MODCHECK_DIR"]
ours = {}
kos = sorted(glob.glob(os.path.join(root, "**", "*.ko"), recursive=True))
for ko in kos:
    ours.update(versions_of(ko))

symvers = os.path.join("out", "Module.symvers")
symvers_found = os.path.isfile(symvers)
if symvers_found:
    for line in open(symvers, encoding="utf-8", errors="replace"):
        line = line.strip()
        parts = line.split("\t")
        if len(parts) >= 2 and parts[0].startswith("0x"):
            try:
                ours[parts[1]] = int(parts[0], 16)
            except ValueError:
                pass

print("our modules scanned: %d, our symbols: %d (Module.symvers: %s)"
      % (len(kos), len(ours), "yes" if symvers_found else "no"))
if "module_layout" not in ours:
    print("WARN: module_layout not found in our modules; cannot verify")

base_path = os.environ.get("STOCK_CRC_FILE", "")
baseline = {}
if base_path and os.path.isfile(base_path):
    for line in open(base_path, encoding="utf-8", errors="replace"):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) == 2 and parts[1].startswith("0x"):
            try:
                baseline[parts[0]] = int(parts[1], 16)
            except ValueError:
                pass

if not baseline:
    got = ours.get("module_layout")
    out("stock baseline unavailable -> module_layout-only check")
    if got is None:
        out("WARN: module_layout missing, skip")
        flush_report(REPORT_PATH)
        sys.exit(0)
    out("built kernel module_layout CRC = 0x%08x" % got)
    if got != 0xD273BD0C:
        out("BUILD REJECTED: module_layout CRC mismatch (expected 0xd273bd0c)")
        flush_report(REPORT_PATH)
        sys.exit(1)
    out("OK: module_layout CRC matches the stock vendor modules")
    flush_report(REPORT_PATH)
    sys.exit(0)

compared = 0
mismatch = []
missing = []
for sym, crc in baseline.items():
    if sym not in ours:
        missing.append(sym)
        continue
    compared += 1
    if ours[sym] != crc:
        mismatch.append((sym, ours[sym], crc))

out("stock baseline symbols: %d | compared: %d | mismatched: %d | not in our build: %d"
    % (len(baseline), compared, len(mismatch), len(missing)))

if compared == 0:
    out("")
    out("BUILD REJECTED: nothing to compare - no built module symbols were found")
    out("ABI compatibility is therefore UNKNOWN, not OK. Check that")
    out("modules_install produced .ko files and that out/Module.symvers exists.")
    flush_report(REPORT_PATH)
    sys.exit(1)

if mismatch:
    out("")
    out("==========================================================")
    out("BUILD REJECTED: kernel ABI differs from the stock ROM")
    out("")
    out("完整差异清单（%d 个符号）:" % len(mismatch))
    for sym, a, b in mismatch:
        out("  %-46s ours=0x%08x stock=0x%08x" % (sym, a, b))
    if sym2mods:
        hit = impacted([s for s, _a, _b in mismatch])
        out("")
        out("会因此拒绝加载的 stock 模块（共 %d 个）:" % len(hit))
        for mod, n in hit:
            out("  %-34s %d 个符号对不上" % (mod, n))
        clean = sorted(set(mod_syms) - set(m for m, _n in hit))
        out("不受影响的 stock 模块（共 %d 个）: %s" % (len(clean), ", ".join(clean)))
    else:
        out("")
        out("WARN: ci/stock-module-symbols.txt 不可用，按模块的影响面无法给出")
    out("")
    out("These stock /vendor modules will refuse to load:")
    out("  <mod>: disagrees about version of symbol <sym>")
    out("=> /proc/modules ends up empty, WiFi and audio are gone.")
    out("Revert the kernel config change that caused this.")
    out("==========================================================")
    flush_report(REPORT_PATH)
    sys.exit(1)

out("OK: 0 differences vs the stock ROM -> all /vendor modules will load")
if missing:
    out("WARN: %d baseline symbols are not exported by this build (not verified)" % len(missing))
    out("WARN: 完整缺失清单:")
    for sym in sorted(missing):
        out("  %s" % sym)
    if sym2mods:
        hit = impacted(sorted(missing))
        if hit:
            out("WARN: 依赖这些符号的 stock 模块: %s" % ", ".join("%s(%d)" % (m, n) for m, n in hit))
flush_report(REPORT_PATH)
sys.exit(0)
MODCHECK_PYEOF
        
        # Genrate modules.dep
        echo "Injecting verified stock modules.dep layout..."
        cat << 'EOF' > "$TARGET_KV_DIR/modules.dep"
/vendor/lib/modules/audio_adsp_loader.ko:
/vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_stub.ko:
/vendor/lib/modules/audio_tx_macro.ko: /vendor/lib/modules/audio_swr_ctrl.ko /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_wcd_core.ko /vendor/lib/modules/audio_bolero_cdc.ko /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/tcp_westwood.ko:
/vendor/lib/modules/audio_wcd9xxx.ko: /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_q6_notifier.ko: /vendor/lib/modules/audio_q6_pdr.ko
/vendor/lib/modules/audio_wcd_core.ko:
/vendor/lib/modules/audio_wsa883x.ko: /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_wcd_core.ko
/vendor/lib/modules/audio_snd_event.ko:
/vendor/lib/modules/cxd22xx.ko:
/vendor/lib/modules/audio_machine_kona.ko: /vendor/lib/modules/audio_wcd938x.ko /vendor/lib/modules/audio_mbhc.ko /vendor/lib/modules/audio_es9218.ko /vendor/lib/modules/audio_wcd9xxx.ko /vendor/lib/modules/audio_wsa881x.ko /vendor/lib/modules/audio_wsa883x.ko /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_wcd_core.ko /vendor/lib/modules/audio_bolero_cdc.ko /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_rx_macro.ko: /vendor/lib/modules/audio_swr_ctrl.ko /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_wcd_core.ko /vendor/lib/modules/audio_bolero_cdc.ko /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_wcd938x.ko: /vendor/lib/modules/audio_mbhc.ko /vendor/lib/modules/audio_es9218.ko /vendor/lib/modules/audio_wcd9xxx.ko /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_wcd_core.ko /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_swr_ctrl.ko: /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_tfa9878.ko: /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_va_macro.ko: /vendor/lib/modules/audio_swr_ctrl.ko /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_wcd_core.ko /vendor/lib/modules/audio_bolero_cdc.ko /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_usf.ko: /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/wmc_drv.ko:
/vendor/lib/modules/audio_bolero_cdc.ko: /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/rmnet_perf.ko:
/vendor/lib/modules/audio_wsa_macro.ko: /vendor/lib/modules/audio_swr_ctrl.ko /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_wcd_core.ko /vendor/lib/modules/audio_bolero_cdc.ko /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_wcd938x_slave.ko: /vendor/lib/modules/audio_swr.ko
/vendor/lib/modules/audio_apr.ko: /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/tcp_htcp.ko:
/vendor/lib/modules/audio_native.ko: /vendor/lib/modules/audio_platform.ko /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_platform.ko: /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_q6_pdr.ko:
/vendor/lib/modules/audio_hdmi.ko:
/vendor/lib/modules/audio_q6.ko: /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/audio_swr.ko:
/vendor/lib/modules/qca_cld3_qca6390.ko:
/vendor/lib/modules/audio_es9218.ko:
/vendor/lib/modules/audio_pinctrl_lpi.ko: /vendor/lib/modules/audio_q6.ko /vendor/lib/modules/audio_apr.ko /vendor/lib/modules/audio_q6_notifier.ko /vendor/lib/modules/audio_q6_pdr.ko /vendor/lib/modules/audio_snd_event.ko
/vendor/lib/modules/gspca_main.ko:
/vendor/lib/modules/audio_wsa881x.ko: /vendor/lib/modules/audio_swr.ko /vendor/lib/modules/audio_wcd_core.ko
/vendor/lib/modules/rmnet_shs.ko:
/vendor/lib/modules/audio_mbhc.ko: /vendor/lib/modules/audio_es9218.ko
/vendor/lib/modules/audio_pinctrl_wcd.ko:
EOF
        
        touch "$TARGET_KV_DIR/modules.alias" "$TARGET_KV_DIR/modules.softdep"
        
        if [ "$LG60_EVOX" = true ]; then
            # 这棵树的 stock /vendor 模块已通过 ABI 校验（1327 个符号 0 差异），
            # 而本仓库使用的 kiy017/AnyKernel3 模板不会安装 modules/ 目录，
            # 把 36 个 .ko（含调试信息）塞进 ramdisk 会让它超过 boot 分区。
            # 因此保持 stock 模块不动，只换内核。
            echo "LG V60: keep stock /vendor modules; skip AnyKernel module injection"
        else
        # Copy Modules to Anykernel Directory
        echo "Copying Modules into AnyKernel modules directory..."
        cp -r "$TARGET_KV_DIR"/* anykernel/modules/vendor/lib/modules/
        chmod 644 anykernel/modules/vendor/lib/modules/*

        # Also place modules into boot ramdisk /lib/modules.
        # AnyKernel3 repack_ramdisk() packs $AKHOME/ramdisk/ into the new
        # boot ramdisk, so the kernel can load modules that were compiled
        # together with it (guaranteed matching vermagic + MODVERSIONS CRC).
        echo "Placing Modules into boot ramdisk /lib/modules..."
        mkdir -p anykernel/ramdisk/lib/modules
        cp -f "$TARGET_KV_DIR"/*.ko anykernel/ramdisk/lib/modules/ 2>/dev/null || true
        chmod 644 anykernel/ramdisk/lib/modules/*.ko 2>/dev/null || true
        if [ -f "$TARGET_KV_DIR/modules.dep" ]; then
            sed 's|/vendor/lib/modules/||g' "$TARGET_KV_DIR/modules.dep" > anykernel/ramdisk/lib/modules/modules.dep 2>/dev/null || true
        fi
        cp -f "$TARGET_KV_DIR/modules.alias" "$TARGET_KV_DIR/modules.softdep" anykernel/ramdisk/lib/modules/ 2>/dev/null || true
        echo "Ramdisk modules: $(ls anykernel/ramdisk/lib/modules/*.ko 2>/dev/null | wc -l)"

        echo "Modules Copied Successfully"
        fi
    fi
fi

# ------------- Attach BakaSU Manager APK to AnyKernel3 -------------
# Manager APK will be downloaded by GitHub Actions workflow
# Skip this step in build.sh to avoid hanging

echo "Copying kernel image and dtb..."
cp out/arch/arm64/boot/Image-dtb anykernel/ || { echo "ERROR: Failed to copy Image-dtb"; exit 1; }
cp out/arch/arm64/boot/dtb anykernel/ || { echo "ERROR: Failed to copy dtb"; exit 1; }
echo "Kernel image and dtb copied successfully"

cd anykernel || { echo "ERROR: Failed to cd into anykernel"; exit 1; }

# Handle custom suffix (optional user-defined, no random string by default)
if [ -n "${SUFFIX}" ]; then
    if [ "${SUFFIX}" = "-1" ]; then
        # No custom suffix
        CUSTOM_SUFFIX=""
    else
        # Use custom suffix
        CUSTOM_SUFFIX="_${SUFFIX}"
    fi
else
    CUSTOM_SUFFIX=""
fi

# Match unified naming: LG_V60_BakaSU_35114_AnyKernel3.zip
if [ $KSU_ENABLE -eq 1 ]; then
    ZIP_FILENAME=LG_V60_BakaSU_${KSU_VERSION}${CUSTOM_SUFFIX}_AnyKernel3.zip
else
    ZIP_FILENAME=NoKernelSU_LG_V60${CUSTOM_SUFFIX}_AnyKernel3.zip
fi

echo "Creating AnyKernel3 flashable zip: $ZIP_FILENAME"
echo "Compressing files..."
zip -r9 $ZIP_FILENAME ./* -x .git .gitignore out/ ./*.zip || { echo "ERROR: Failed to create zip file"; exit 1; }
echo "Zip created successfully"

mv $ZIP_FILENAME ../ || { echo "ERROR: Failed to move zip file"; exit 1; }

cd ..

echo "Kernel Build Finished"
echo "Done. The flashable zip is: [./$ZIP_FILENAME]"
