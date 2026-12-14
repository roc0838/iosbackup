#!/bin/sh
# =============================================================================
# 飞牛 fnOS 应用包（.fpk）构建脚本
#
#   ./packaging/fnos/build_fpk.sh                    # 在线包（不内置镜像，约 60 KB）
#   ./packaging/fnos/build_fpk.sh --offline          # 内置镜像的离线包（需可访问镜像仓库）
#   ./packaging/fnos/build_fpk.sh --offline --image-tar /path/image.tar
#   ./packaging/fnos/build_fpk.sh --platform arm     # 仅 ARM 设备
#
# 产物：dist/iosbackup_<版本>_fnos_<平台>_<模式>.fpk 与同名 .sha256
#
# 必须在 Linux（或 macOS）上执行：fpk 内 cmd/ 脚本需要可执行位，
# Windows 文件系统不保存 Unix 权限位，打包结果会导致应用无法启动。
# =============================================================================
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "${SCRIPT_DIR}/../.." && pwd)
PACKAGE_DIR="${SCRIPT_DIR}/package"
RELEASE_MANIFEST="${REPO_ROOT}/release/manifest.env"
ICON_DIR="${REPO_ROOT}/packaging/synology/assets/ui_icons"

APPNAME="iosbackup"
OUTPUT_DIR="${REPO_ROOT}/dist"
BUILD_ROOT="${REPO_ROOT}/build/fnos"
PLATFORM="all"
MODE="online"
VERSION=""
IMAGE=""
IMAGE_TAR=""
FNPACK_BIN="${FNPACK:-}"
SIGN_KEY=""
SIGN_CERT=""
CHANGELOG="飞牛 fnOS 版：Web 控制台完成 USB / Wi-Fi 备份、定时任务与备份浏览；容器以 host 网络与特权模式运行。"

usage() {
    cat >&2 <<'EOF'
用法: build_fpk.sh [选项]

  --version <x.y.z>      应用版本（默认读取 release/manifest.env 的 IOSBK_VERSION）
  --image <ref>          容器镜像（默认 ghcr.io/razeencheng/iosbackup:v<版本>）
  --online               生成在线包，安装时拉取镜像（默认）
  --offline              生成离线包，内置 docker save 导出的镜像归档
  --image-tar <path>     使用已有的镜像归档（隐含 --offline）
  --platform <x86|arm|all>  声明支持的架构（默认 all，镜像本身为多架构）
  --changelog <text>     覆盖 manifest 中的更新说明
  --output-dir <dir>     产物输出目录（默认 ./dist）
  --fnpack <path>        fnpack 可执行文件路径（默认取 PATH 或 $FNPACK）
  --key <path> --cert <path>  使用开发者证书签名（默认 --nosign 无签名包）
  -h, --help             显示本帮助
EOF
    exit 2
}

die() {
    printf '错误: %s\n' "$*" >&2
    exit 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version) VERSION=${2:-}; shift 2 ;;
        --image) IMAGE=${2:-}; shift 2 ;;
        --online) MODE="online"; shift ;;
        --offline) MODE="offline"; shift ;;
        --image-tar) IMAGE_TAR=${2:-}; MODE="offline"; shift 2 ;;
        --platform) PLATFORM=${2:-}; shift 2 ;;
        --changelog) CHANGELOG=${2:-}; shift 2 ;;
        --output-dir) OUTPUT_DIR=${2:-}; shift 2 ;;
        --fnpack) FNPACK_BIN=${2:-}; shift 2 ;;
        --key) SIGN_KEY=${2:-}; shift 2 ;;
        --cert) SIGN_CERT=${2:-}; shift 2 ;;
        -h|--help) usage ;;
        *) printf '未知参数: %s\n' "$1" >&2; usage ;;
    esac
done

# ---- 版本与镜像 ------------------------------------------------------------
if [ -z "$VERSION" ]; then
    [ -f "$RELEASE_MANIFEST" ] || die "找不到 ${RELEASE_MANIFEST}，请用 --version 指定版本"
    VERSION=$(sed -n 's/^IOSBK_VERSION=//p' "$RELEASE_MANIFEST" | tail -n 1)
fi
[ -n "$VERSION" ] || die "版本号为空"

VERSION_TAG=${VERSION#v}
case "$VERSION_TAG" in
    *[!0-9.]*) die "版本号格式不合法: ${VERSION}（应形如 1.6.0）" ;;
esac

case "$PLATFORM" in
    x86|arm|all) ;;
    *) die "平台只支持 x86 / arm / all，收到: ${PLATFORM}" ;;
esac

case "$MODE" in
    online)
        [ -z "$IMAGE_TAR" ] || die "--image-tar 只能与 --offline 同时使用"
        ;;
    offline) ;;
    *) die "未知模式: ${MODE}" ;;
esac

if [ -z "$IMAGE" ]; then
    IMAGE="ghcr.io/razeencheng/iosbackup:v${VERSION_TAG}"
fi

# ---- fnpack ----------------------------------------------------------------
if [ -z "$FNPACK_BIN" ]; then
    if command -v fnpack >/dev/null 2>&1; then
        FNPACK_BIN=$(command -v fnpack)
    elif [ -x "${REPO_ROOT}/dist/tools/fnpack" ]; then
        FNPACK_BIN="${REPO_ROOT}/dist/tools/fnpack"
    elif [ -x "${REPO_ROOT}/dist/tools/fnpack.exe" ]; then
        FNPACK_BIN="${REPO_ROOT}/dist/tools/fnpack.exe"
    else
        die "未找到 fnpack。请从 https://developer.fnnas.com/docs/cli/fnpack 下载后放入 PATH，或用 --fnpack 指定路径"
    fi
fi
[ -x "$FNPACK_BIN" ] || die "fnpack 不可执行: ${FNPACK_BIN}"

# 打包阶段会切换工作目录，这里统一转成绝对路径。
abs_path() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        *) printf '%s/%s' "$(pwd)" "$1" ;;
    esac
}
FNPACK_BIN=$(abs_path "$FNPACK_BIN")
if [ -n "$SIGN_KEY" ]; then
    SIGN_KEY=$(abs_path "$SIGN_KEY")
    SIGN_CERT=$(abs_path "$SIGN_CERT")
fi

[ -d "$PACKAGE_DIR" ] || die "找不到包模板目录: ${PACKAGE_DIR}"
[ -f "${ICON_DIR}/icon_64.png" ] || die "找不到图标: ${ICON_DIR}/icon_64.png"
[ -f "${ICON_DIR}/icon_256.png" ] || die "找不到图标: ${ICON_DIR}/icon_256.png"

# ---- 准备镜像归档（离线模式）----------------------------------------------
IMAGE_TAR_ABS=""
if [ "$MODE" = "offline" ]; then
    if [ -n "$IMAGE_TAR" ]; then
        [ -f "$IMAGE_TAR" ] || die "镜像归档不存在: ${IMAGE_TAR}"
        IMAGE_TAR_ABS=$(CDPATH= cd -- "$(dirname -- "$IMAGE_TAR")" && pwd)/$(basename -- "$IMAGE_TAR")
    else
        command -v docker >/dev/null 2>&1 || die "离线模式需要 docker 或 --image-tar 指定已有归档"
        docker info >/dev/null 2>&1 || die "docker 守护进程不可用，无法导出镜像"
        TAR_CACHE="${BUILD_ROOT}/image-$(printf '%s' "$IMAGE" | tr '/:@' '___').tar"
        if [ -f "$TAR_CACHE" ]; then
            printf '复用已缓存的镜像归档: %s\n' "$TAR_CACHE" >&2
        else
            printf '拉取镜像: %s\n' "$IMAGE" >&2
            docker pull "$IMAGE" || die "镜像拉取失败，可选择 --online 构建在线包"
            mkdir -p "$(dirname "$TAR_CACHE")"
            printf '导出镜像归档: %s\n' "$TAR_CACHE" >&2
            docker save -o "$TAR_CACHE" "$IMAGE" || die "docker save 失败"
        fi
        IMAGE_TAR_ABS="$TAR_CACHE"
    fi
fi

# ---- 组装 staging ----------------------------------------------------------
STAGING="${BUILD_ROOT}/${APPNAME}-${VERSION_TAG}-${PLATFORM}-${MODE}"
rm -rf "$STAGING"
mkdir -p "$STAGING"
cp -R "${PACKAGE_DIR}/." "$STAGING/"

# 去掉模板后缀并做占位符替换
for f in manifest app/docker/docker-compose.yaml app/ui/config; do
    [ -f "${STAGING}/${f}.in" ] || die "模板缺失: ${f}.in"
    mv "${STAGING}/${f}.in" "${STAGING}/${f}"
done

printf '%s\n' "$IMAGE" >"${STAGING}/app/docker/image.ref"

sed_escape() {
    printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'
}

set_placeholder() {
    key=$1
    value=$(sed_escape "$2")
    sed -i.bak "s|${key}|${value}|g" "${STAGING}/manifest"
    rm -f "${STAGING}/manifest.bak"
}

set_placeholder '@VERSION@' "$VERSION_TAG"
set_placeholder '@PLATFORM@' "$PLATFORM"
set_placeholder '@MAINTAINER@' "roc0838"
set_placeholder '@MAINTAINER_URL@' "https://github.com/roc0838/iosbackup"
set_placeholder '@DISTRIBUTOR@' "roc0838"
set_placeholder '@DISTRIBUTOR_URL@' "https://github.com/roc0838/iosbackup"
set_placeholder '@CHANGELOG@' "$CHANGELOG"

if grep -q '@[A-Z_]*@' "${STAGING}/manifest"; then
    die "manifest 仍有未替换的占位符"
fi

# 图标：包图标与桌面入口图标
mkdir -p "${STAGING}/app/ui/images"
cp "${ICON_DIR}/icon_64.png" "${STAGING}/ICON.PNG"
cp "${ICON_DIR}/icon_256.png" "${STAGING}/ICON_256.PNG"
cp "${ICON_DIR}/icon_64.png" "${STAGING}/app/ui/images/icon_64.png"
cp "${ICON_DIR}/icon_256.png" "${STAGING}/app/ui/images/icon_256.png"

# 离线镜像归档
if [ "$MODE" = "offline" ]; then
    cp "$IMAGE_TAR_ABS" "${STAGING}/app/docker/image.tar"
fi

# 清理无关文件 + 统一换行 + 恢复可执行位
find "$STAGING" -name '.DS_Store' -delete 2>/dev/null || true
find "$STAGING" -name '*.bak' -delete 2>/dev/null || true

for f in \
    "${STAGING}/cmd/main" \
    "${STAGING}/cmd/install_init" "${STAGING}/cmd/install_callback" \
    "${STAGING}/cmd/upgrade_init" "${STAGING}/cmd/upgrade_callback" \
    "${STAGING}/cmd/uninstall_init" "${STAGING}/cmd/uninstall_callback" \
    "${STAGING}/cmd/config_init" "${STAGING}/cmd/config_callback" \
    "${STAGING}/cmd/common"; do
    [ -f "$f" ] || die "生命周期脚本缺失: ${f}"
    sed -i.tmp 's/\r$//' "$f" 2>/dev/null || sed -i '' 's/\r$//' "$f"
    rm -f "${f}.tmp"
    chmod 0755 "$f" 2>/dev/null || true
done

# ---- 打包 ------------------------------------------------------------------
mkdir -p "$OUTPUT_DIR"
SIGN_ARGS="--nosign"
if [ -n "$SIGN_KEY" ] || [ -n "$SIGN_CERT" ]; then
    [ -n "$SIGN_KEY" ] && [ -n "$SIGN_CERT" ] || die "--key 与 --cert 必须同时提供"
    SIGN_ARGS=""
fi

printf '打包: 版本 %s / 平台 %s / 模式 %s\n' "$VERSION_TAG" "$PLATFORM" "$MODE" >&2
BUILD_CWD="${BUILD_ROOT}/out"
rm -rf "$BUILD_CWD"
mkdir -p "$BUILD_CWD"

# 注意：fnpack 会把 <appname>.fpk 写到当前工作目录，因此先切到临时目录再搬运。
# shellcheck disable=SC2086
(
    cd "$BUILD_CWD" &&
        if [ -n "$SIGN_KEY" ]; then
            "$FNPACK_BIN" build --directory "$STAGING" --key "$SIGN_KEY" --cert "$SIGN_CERT"
        else
            "$FNPACK_BIN" build --directory "$STAGING" $SIGN_ARGS
        fi
) || die "fnpack 打包失败"

RAW_FPK="${BUILD_CWD}/${APPNAME}.fpk"
[ -f "$RAW_FPK" ] || die "未找到打包产物: ${RAW_FPK}"

OUT_NAME="${APPNAME}_${VERSION_TAG}_fnos_${PLATFORM}_${MODE}.fpk"
cp "$RAW_FPK" "${OUTPUT_DIR}/${OUT_NAME}"

if command -v sha256sum >/dev/null 2>&1; then
    (cd "$OUTPUT_DIR" && sha256sum "$OUT_NAME" >"${OUT_NAME}.sha256")
elif command -v shasum >/dev/null 2>&1; then
    (cd "$OUTPUT_DIR" && shasum -a 256 "$OUT_NAME" >"${OUT_NAME}.sha256")
fi

printf '\n产物: %s\n' "${OUTPUT_DIR}/${OUT_NAME}"
printf '大小: %s\n' "$(du -h "${OUTPUT_DIR}/${OUT_NAME}" | cut -f1)"
[ -f "${OUTPUT_DIR}/${OUT_NAME}.sha256" ] && cat "${OUTPUT_DIR}/${OUT_NAME}.sha256"
exit 0
