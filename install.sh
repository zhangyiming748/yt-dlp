#!/usr/bin/env bash
#
# 为 yt-dlp 创建独立虚拟环境，并安装全功能版本及常用插件（macOS）。
#
# 用法:
#   ./install.sh
#   ./install.sh -f                                   # 强制重建 .venv
#   ./install.sh -i https://pypi.tuna.tsinghua.edu.cn/simple
#
# 说明:
#   - 自动查找 python3，要求 3.11 及以上。
#   - 在脚本目录下创建 .venv，不污染系统 Python。
#   - 安装 yt-dlp[default,curl-cffi]（含全部可选依赖）、yt-dlp-ejs、
#     yt-dlp-get-pot、bgutil-ytdlp-pot-provider。
#   - 已存在的 .venv 会复用并升级依赖；使用 -f/--force-recreate 可重建。
#   - 安装完成后自动验证版本，并检查 ffmpeg、node/deno 等外部依赖。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

VENV_DIR="$SCRIPT_DIR/.venv"
INDEX_URL=""
FORCE_RECREATE=0

usage() {
    sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
}

while [ $# -gt 0 ]; do
    case "$1" in
        -v|--venv-dir)       VENV_DIR="$2"; shift 2 ;;
        -i|--index-url)      INDEX_URL="$2"; shift 2 ;;
        -f|--force-recreate) FORCE_RECREATE=1; shift ;;
        -h|--help)           usage ;;
        *)
            echo "未知参数: $1" >&2
            echo "使用 -h 查看帮助" >&2
            exit 2
            ;;
    esac
done

step() {
    printf '\n==> %s\n' "$1"
}

step '检查 Python 环境'

PYTHON=""
PY_VERSION=""
LAST_VERSION=""

for cand in python3 python3.13 python3.12 python3.11 python; do
    command -v "$cand" >/dev/null 2>&1 || continue

    ver="$("$cand" -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])' 2>/dev/null)" || continue
    [ -n "$ver" ] || continue
    LAST_VERSION="$ver ($cand)"

    if "$cand" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
        PYTHON="$cand"
        PY_VERSION="$ver"
        break
    fi
done

if [ -z "$PYTHON" ]; then
    if [ -n "$LAST_VERSION" ]; then
        echo "当前 Python 版本为 $LAST_VERSION，yt-dlp 需要 3.11 或更高版本。请升级后重试。" >&2
    else
        echo '未找到可用的 Python。请先安装 Python 3.11 或更高版本：' >&2
        echo '  brew install python   （或参考 https://www.python.org/downloads/macos/）' >&2
    fi
    exit 1
fi

echo "使用 Python $PY_VERSION ($PYTHON)"

step "准备虚拟环境: $VENV_DIR"

VENV_PYTHON="$VENV_DIR/bin/python"

if [ "$FORCE_RECREATE" -eq 1 ] && [ -e "$VENV_DIR" ]; then
    echo '移除旧的虚拟环境...'
    rm -rf "$VENV_DIR"
fi

if [ ! -x "$VENV_PYTHON" ]; then
    "$PYTHON" -m venv "$VENV_DIR"
    echo '虚拟环境创建完成'
else
    echo '检测到已有虚拟环境，直接复用'
fi

step '升级 pip / setuptools / wheel'

"$VENV_PYTHON" -m pip install --upgrade --disable-pip-version-check pip setuptools wheel || {
    echo '升级 pip 失败，请检查网络或使用 -i 指定镜像源' >&2
    exit 1
}

step '安装 yt-dlp 全功能版本及插件'

PACKAGES=(
    'yt-dlp[default,curl-cffi]'
    'yt-dlp-ejs'
    'yt-dlp-get-pot'
    'bgutil-ytdlp-pot-provider'
)

INSTALL_ARGS=(-m pip install --upgrade --disable-pip-version-check "${PACKAGES[@]}")
if [ -n "$INDEX_URL" ]; then
    INSTALL_ARGS+=(-i "$INDEX_URL")
fi

"$VENV_PYTHON" "${INSTALL_ARGS[@]}" || {
    echo '安装 yt-dlp 失败，请检查网络或使用 -i 指定镜像源' >&2
    exit 1
}

step '验证安装'

YTDLP="$VENV_DIR/bin/yt-dlp"
if [ ! -x "$YTDLP" ]; then
    echo "安装似乎未完成，找不到 $YTDLP" >&2
    exit 1
fi

YT_VERSION="$("$YTDLP" --version)"
echo "yt-dlp 版本: $YT_VERSION"

"$VENV_PYTHON" -m pip --disable-pip-version-check list --format=freeze |
    grep -E '^(yt-dlp|bgutil)' || true

step '检查外部依赖'

if command -v ffmpeg >/dev/null 2>&1; then
    echo "ffmpeg: $(ffmpeg -version 2>/dev/null | head -n 1)"
else
    echo '警告: 未检测到 ffmpeg，合并最佳视频+音频会失败。可执行: brew install ffmpeg' >&2
fi

JS_RUNTIMES=()
for rt in node deno bun; do
    command -v "$rt" >/dev/null 2>&1 && JS_RUNTIMES+=("$rt")
done
if [ "${#JS_RUNTIMES[@]}" -gt 0 ]; then
    echo "JS 运行时: ${JS_RUNTIMES[*]}"
else
    echo '警告: 未检测到 node/deno/bun，YouTube 部分内容可能无法解析。建议安装 Node.js 或 Deno。' >&2
fi

echo ''
echo '安装完成。'
echo '下一步：'
echo "  1. 把下载链接写入 $SCRIPT_DIR/link.txt，每行一个"
echo '  2. 将 cookie 文件命名为 <域名关键字>.cookie 放在脚本同目录'
echo '  3. 运行 ./download.sh'
