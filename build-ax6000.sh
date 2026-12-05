#!/usr/bin/env bash
#
# ImmortalWrt 24.10 (mt798x / kernel 6.6) 一键编译脚本
#
#   源码: https://github.com/padavanonly/immortalwrt-mt798x-6.6
#         (旧名 immortalwrt-mt798x-24.10, GitHub 会自动跳转)
#   分支: openwrt-24.10-6.6  (该仓库默认分支)
#   机型: Xiaomi Redmi Router AX6000 (mediatek/filogic, MT7986A)
#
# 用法:
#   ./build-ax6000.sh                  # 只编 AX6000 的 stock + ubootmod 两个变体
#   ONLY_AX6000=0 ./build-ax6000.sh    # 按作者原版 defconfig 编 6 个机型(更慢)
#   INTERACTIVE=1 ./build-ax6000.sh    # 配置完成后打开 menuconfig 手动挑包
#   INSTALL_DEPS=1 ./build-ax6000.sh   # 先 apt 安装全部编译依赖(需要 sudo)
#   JOBS=8 ./build-ax6000.sh           # 并行度, 默认 nproc
#
# 产物: $WORKDIR/out/  (默认 ~/ax6000-build/out)
#
# 注意(来自上游 README 的硬性要求):
#   * 必须 Linux(区分大小写文件系统), 不能用 Windows 原生 / Cygwin
#   * 路径里不能有空格和中文, PATH 里也不能有
#   * 用普通用户编译, 不要 sudo make
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

REPO_URL="${REPO_URL:-https://github.com/padavanonly/immortalwrt-mt798x-6.6.git}"
BRANCH="${BRANCH:-openwrt-24.10-6.6}"
WORKDIR="${WORKDIR:-$HOME/ax6000-build}"
SRC="$WORKDIR/immortalwrt"
OUT="$WORKDIR/out"
LOG="$WORKDIR/build.log"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"
VERBOSE="${VERBOSE:-s}"
ONLY_AX6000="${ONLY_AX6000:-1}"
INTERACTIVE="${INTERACTIVE:-0}"
INSTALL_DEPS="${INSTALL_DEPS:-0}"

DEFCONFIG="defconfig/mt7986-ax6000.config"
PKG_LIST="${PKG_LIST:-$SCRIPT_DIR/configs/packages.list}"
EXTRA_PACKAGES="${EXTRA_PACKAGES:-}"

# 上游 README 给出的 Debian/Ubuntu 依赖清单
APT_PKGS="ack antlr3 asciidoc autoconf automake autopoint binutils bison build-essential
bzip2 ccache clang cmake cpio curl device-tree-compiler ecj fastjar flex gawk gettext
gcc-multilib g++-multilib git gnutls-dev gperf haveged help2man intltool lib32gcc-s1
libc6-dev-i386 libelf-dev libglib2.0-dev libgmp3-dev libltdl-dev libmpc-dev libmpfr-dev
libncurses-dev libpython3-dev libreadline-dev libssl-dev libtool libyaml-dev libz-dev lld
llvm lrzsz mkisofs msmtp nano ninja-build p7zip p7zip-full patch pkgconf python3 python3-pip
python3-ply python3-docutils python3-pyelftools qemu-utils re2c rsync scons squashfs-tools
subversion swig texinfo uglifyjs upx-ucl unzip vim wget xmlto xxd zlib1g-dev zstd"

step() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m[注意] %s\033[0m\n' "$*"; }
die()  { printf '\n\033[1;31m[失败] %s\033[0m\n' "$*" >&2; exit 1; }
trap 'die "脚本在第 $LINENO 行中断, 请查看上方输出"' ERR

# ---------------------------------------------------------------- 0. 环境检查
step "检查编译环境"
[ "$(uname -s)" = "Linux" ] || die "必须在 Linux 上运行(推荐 Ubuntu 22.04/24.04 或 WSL2)"
case "$(uname -m)" in
  x86_64|aarch64) ;;
  *) warn "宿主架构 $(uname -m) 不是 x86_64/aarch64, 可能编译失败" ;;
esac
[ "$(id -u)" = "0" ] && die "不要用 root 编译(上游明确要求普通用户), 请退出 root 后重跑"

info "宿主: $(uname -srm)"
info "并行: $JOBS  工作目录: $WORKDIR"

mkdir -p "$WORKDIR" "$OUT"

# 路径检查: 空格 / 非 ASCII 会让 OpenWrt 构建系统出错
case "$WORKDIR" in
  *" "*) die "工作目录含空格: $WORKDIR  请用 WORKDIR=/data/build 换一个路径" ;;
esac
if printf '%s' "$WORKDIR" | LC_ALL=C grep -q '[^ -~]'; then
  die "工作目录含中文/非 ASCII 字符: $WORKDIR  请用 WORKDIR=/data/build 换一个路径"
fi

FREE_GB=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%d", $4/1024/1024}')
info "可用磁盘: ${FREE_GB:-0}GB"
[ "${FREE_GB:-0}" -ge 25 ] || die "磁盘不足 25GB(建议 40GB+), 可用 WORKDIR=/其他大盘/ax6000-build 指定"

if [ -r /proc/meminfo ]; then
  MEM_MB=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
  info "内存: ${MEM_MB}MB"
  [ "$MEM_MB" -ge 3000 ] || warn "内存偏小(${MEM_MB}MB), 建议 JOBS=2 并加 swap, 否则可能 OOM"
fi

install_deps() {
  command -v sudo >/dev/null 2>&1 || die "没有 sudo, 无法自动装依赖, 请手动安装"
  step "安装编译依赖(已装的会跳过)"
  sudo apt-get update
  local avail="" p
  for p in $APT_PKGS; do
    if apt-cache show "$p" >/dev/null 2>&1; then
      avail="$avail $p"
    else
      info "当前软件源没有 $p, 跳过"
    fi
  done
  # shellcheck disable=SC2086
  sudo apt-get install -y $avail
  hash -r
}

if [ "$INSTALL_DEPS" = "1" ]; then
  install_deps
else
  MISSING=""
  for c in git make gcc g++ python3 patch perl rsync unzip; do
    command -v "$c" >/dev/null 2>&1 || MISSING="$MISSING $c"
  done
  if [ -n "$MISSING" ]; then
    warn "缺少:$MISSING"
    die "请先装依赖: INSTALL_DEPS=1 $0
或手动执行上游给的 apt 清单(见 README 或本脚本 APT_PKGS 变量)"
  fi
fi

# ---------------------------------------------------------------- 1. 拉源码
step "拉取源码 ($BRANCH)"
if [ -d "$SRC/.git" ]; then
  info "已存在, 更新到分支最新提交"
  git -C "$SRC" fetch --depth 1 origin "$BRANCH"
  git -C "$SRC" reset --hard FETCH_HEAD
else
  git clone --depth 1 -b "$BRANCH" "$REPO_URL" "$SRC"
fi
info "提交: $(git -C "$SRC" log -1 --pretty='%h %ad %s' --date=short)"
[ -f "$SRC/$DEFCONFIG" ] || die "找不到 $DEFCONFIG, 上游分支结构可能已变"

# ---------------------------------------------------------------- 2. feeds
step "更新并安装 feeds"
cd "$SRC"
./scripts/feeds update -a
./scripts/feeds install -a

# ---------------------------------------------------------------- 3. 生成配置
step "生成 .config (作者 AX6000 defconfig)"
[ -x "$SRC/scripts/config" ] || die "缺少 scripts/config, 源码树不完整"
cp "$DEFCONFIG" .config
info "显式锁定 target/subtarget (defconfig 里还留着旧式符号名)"
./scripts/config -e TARGET_mediatek
./scripts/config -e TARGET_mediatek_filogic
make defconfig
info "启用 initramfs 恢复镜像 (救砖用)"
./scripts/config -e TARGET_ROOTFS_INITRAMFS

if [ "$ONLY_AX6000" = "1" ]; then
  info "只保留 AX6000 两个变体, 关掉其它机型以缩短一半编译时间"
  for d in glinet_gl-mt6000 jdcloud_re-cp-03 tplink_tl-xdr6086 tplink_tl-xdr6088; do
    ./scripts/config -d "TARGET_DEVICE_mediatek_filogic_DEVICE_$d"
  done
fi

if [ -f "$PKG_LIST" ]; then
  info "追加软件包清单: $PKG_LIST"
  while IFS= read -r line || [ -n "$line" ]; do
    pkg="${line%%#*}"
    pkg="$(printf '%s' "$pkg" | tr -d '[:space:]')"
    [ -z "$pkg" ] && continue
    ./scripts/config -e "PACKAGE_$pkg"
  done < "$PKG_LIST"
fi
for pkg in $EXTRA_PACKAGES; do
  info "追加软件包: $pkg"
  ./scripts/config -e "PACKAGE_$pkg"
done

make defconfig

# ---------------------------------------------------------------- 4. 配置校验
step "校验配置"
need() { grep -q "^$1=y" .config || die "配置校验失败: 缺少 $1"; }
need CONFIG_TARGET_mediatek
need CONFIG_TARGET_mediatek_filogic
need CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_xiaomi_redmi-router-ax6000-stock
need CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_xiaomi_redmi-router-ax6000-ubootmod
need CONFIG_TARGET_ROOTFS_INITRAMFS
grep -q '^CONFIG_TARGET_ROOTFS_SQUASHFS=y' .config || die "配置校验失败: 缺少 squashfs"
if grep -q '^CONFIG_PACKAGE_kmod-mt_wifi=[ym]' .config; then
  info "无线驱动: mt_wifi (MTK 闭源驱动) 已启用"
else
  warn "未启用 kmod-mt_wifi, 无线可能不可用"
fi
info "机型清单: $(grep -c '^CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_.*=y' .config) 个"
info "已选软件包: $(grep -c '^CONFIG_PACKAGE_.*=y' .config) 个"

if [ "$INTERACTIVE" = "1" ]; then
  step "进入 menuconfig (改完保存退出即继续)"
  make menuconfig
fi

# ---------------------------------------------------------------- 5. 下载 + 编译
step "预下载源码包 (个别失败不要紧, 编译时会重试)"
make -j"$JOBS" download || info "部分条目下载失败, 编译阶段会重试"

step "开始编译 (4 核约 2~3 小时, 日志: $LOG)"
info "另开一个窗口看进度: tail -f $LOG"
if ! make -j"$JOBS" V="$VERBOSE" 2>&1 | tee "$LOG"; then
  die "编译失败。先看日志末尾:
  tail -n 80 $LOG
定位技巧: make -j1 V=s 会停在第一个报错; 也检查磁盘/内存是否够"
fi

# ---------------------------------------------------------------- 6. 收集产物
step "收集固件"
TARGET_DIR="$SRC/bin/targets/mediatek/filogic"
[ -d "$TARGET_DIR" ] || die "找不到产物目录 $TARGET_DIR"
cp -f "$TARGET_DIR"/*.bin "$OUT"/ 2>/dev/null || true
cp -f "$TARGET_DIR"/*.itb "$OUT"/ 2>/dev/null || true
cp -f "$TARGET_DIR"/*.ubi "$OUT"/ 2>/dev/null || true
cp -f "$TARGET_DIR"/profiles.json "$OUT"/ 2>/dev/null || true
cp -f "$TARGET_DIR"/sha256sums "$OUT"/ 2>/dev/null || true
compgen -G "$OUT/*" >/dev/null || die "没有收集到任何镜像"
( cd "$OUT" && sha256sum ./*.bin ./*.itb ./*.ubi > SHA256SUMS 2>/dev/null ) || true

step "完成"
ls -lh "$OUT"
printf '\n\033[1;32m刷机时认准这两个文件:\033[0m\n'
printf '  当前是 stock 布局    -> *ax6000-stock-squashfs-sysupgrade.bin\n'
printf '  当前是 ubootmod 布局 -> *ax6000-ubootmod-squashfs-sysupgrade.bin\n'
printf '  (路由器上执行 cat /tmp/sysinfo/board_name 可确认)\n'
printf '  恢复镜像: *-stock-initramfs-kernel.bin / *-ubootmod-initramfs-recovery.itb\n\n'
