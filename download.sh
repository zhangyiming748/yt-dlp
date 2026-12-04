#!/usr/bin/env bash
#
# 批量调用 yt-dlp 下载 link.txt 中的链接，按域名自动匹配 cookie 文件。
#
# 用法:
#   ./download.sh
#   ./download.sh -l ./link.txt -o ~/Videos
#   ./download.sh -c ~/cookies          # 指定 cookie 目录
#   ./download.sh -f                    # 忽略已下载记录，重新下载
#
# 说明:
#   - link.txt 每行一个链接，空行和以 # 开头的行会被忽略。
#   - cookie 目录下的 *.cookie 文件按文件名作为域名关键字匹配，例如
#     youtube.cookie 匹配 www.youtube.com，xhamster.cookie 匹配 m.xhamster.com。
#   - 多个关键字同时命中时取最长的一个，避免短关键字误匹配。
#   - 已下载完成的条目记录在 download-archive.txt，重复运行会自动跳过。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

LINK_FILE="$SCRIPT_DIR/link.txt"
OUTPUT_DIR="$SCRIPT_DIR/downloads"
COOKIES_DIR="$SCRIPT_DIR"
FORCE=0

usage() {
    sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
}

while [ $# -gt 0 ]; do
    case "$1" in
        -l|--link-file)  LINK_FILE="$2"; shift 2 ;;
        -o|--output-dir) OUTPUT_DIR="$2"; shift 2 ;;
        -c|--cookies-dir) COOKIES_DIR="$2"; shift 2 ;;
        -f|--force)      FORCE=1; shift ;;
        -h|--help)       usage ;;
        *)
            echo "未知参数: $1" >&2
            echo "使用 -h 查看帮助" >&2
            exit 2
            ;;
    esac
done

YTDLP="$SCRIPT_DIR/.venv/bin/yt-dlp"
if [ ! -x "$YTDLP" ]; then
    echo "找不到 yt-dlp: $YTDLP" >&2
    echo "请先创建虚拟环境并安装: python3 -m venv .venv && .venv/bin/pip install \"yt-dlp[default,curl-cffi]\"" >&2
    exit 1
fi
if [ ! -f "$LINK_FILE" ]; then
    echo "找不到链接文件: $LINK_FILE" >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

# 收集 cookie 映射：文件名(去扩展名, 小写) -> 完整路径
COOKIE_KEYS=()
COOKIE_PATHS=()
if [ -d "$COOKIES_DIR" ]; then
    while IFS= read -r -d '' cookie_file; do
        base="$(basename "$cookie_file" .cookie)"
        COOKIE_KEYS+=("$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')")
        COOKIE_PATHS+=("$cookie_file")
    done < <(find "$COOKIES_DIR" -maxdepth 1 -type f -name '*.cookie' -print0)
fi

# 按域名最长关键字匹配 cookie，输出路径；无匹配则不输出
get_cookie_for_url() {
    local url="$1"
    local rest="${url#*://}"
    local hostport="${rest%%/*}"
    local host="${hostport%%:*}"
    host="$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')"

    local best_index=-1
    local best_len=0
    local i key
    for i in ${COOKIE_KEYS[@]+"${!COOKIE_KEYS[@]}"}; do
        key="${COOKIE_KEYS[$i]}"
        if [[ "$host" == *"$key"* ]] && [ "${#key}" -gt "$best_len" ]; then
            best_index="$i"
            best_len="${#key}"
        fi
    done

    if [ "$best_index" -ge 0 ]; then
        printf '%s' "${COOKIE_PATHS[$best_index]}"
    fi
}

ARCHIVE_FILE="$SCRIPT_DIR/download-archive.txt"
DONE_FILE="$SCRIPT_DIR/done.csv"

# 读取已完成记录（done.csv 第一列 原始链接），跳过已成功下载的链接
declare -A DONE_URLS=()
if [ -f "$DONE_FILE" ]; then
    while IFS=, read -r done_url _ || [ -n "$done_url" ]; do
        done_url="$(printf '%s' "$done_url" | tr -d '\r')"
        [ -z "$done_url" ] && continue
        [ "$done_url" = "原始链接" ] && continue
        DONE_URLS["${done_url# }"]=1
    done < "$DONE_FILE"
fi

# 读取链接，去掉 CR 与空白，跳过空行和注释行
LINKS=()
while IFS= read -r line || [ -n "$line" ]; do
    line="$(printf '%s' "$line" | tr -d '\r')"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -z "$line" ] && continue
    [[ "$line" == \#* ]] && continue
    LINKS+=("$line")
done < "$LINK_FILE"

HAS_NODE=0
command -v node >/dev/null 2>&1 && HAS_NODE=1

TOTAL=${#LINKS[@]}
FAILED=()
SKIPPED=0
INDEX=0

# 统计 done.csv 中将跳过的数量
for url in ${LINKS[@]+"${LINKS[@]}"}; do
    [[ -n "${DONE_URLS[$url]+x}" ]] && SKIPPED=$((SKIPPED + 1))
done

echo "共 $TOTAL 个链接，其中 $SKIPPED 个已下载成功将跳过，输出目录: $OUTPUT_DIR"

for url in ${LINKS[@]+"${LINKS[@]}"}; do
    INDEX=$((INDEX + 1))

    if [[ ! "$url" =~ ^https?:// ]]; then
        echo "[$INDEX/$TOTAL] 跳过无效链接: $url" >&2
        FAILED+=("$url")
        continue
    fi

    if [ -n "${DONE_URLS[$url]+x}" ]; then
        SKIPPED=$((SKIPPED + 1))
        continue
    fi

    YT_ARGS=(
        --newline
        --continue
        --retries 10
        --fragment-retries 10
        --concurrent-fragments 4
        -f 'bv*+ba/b'
        --merge-output-format mp4
        -P "$OUTPUT_DIR"
        -o '%(extractor)s/%(title)s [%(id)s].%(ext)s'
    )
    [ "$HAS_NODE" -eq 1 ] && YT_ARGS+=(--js-runtimes node)
    [ "$FORCE" -eq 0 ] && YT_ARGS+=(--download-archive "$ARCHIVE_FILE")

    cookie="$(get_cookie_for_url "$url")"
    if [ -n "$cookie" ]; then
        YT_ARGS+=(--cookies "$cookie")
        echo "[$INDEX/$TOTAL] $url  (cookie: $(basename "$cookie"))"
    else
        echo "[$INDEX/$TOTAL] $url"
    fi

    YT_ARGS+=("$url")

    if "$YTDLP" "${YT_ARGS[@]}"; then
        # 真正下载成功才记录到 done.csv
        printf '%s,\n' "$url" >> "$DONE_FILE"
    else
        echo "[$INDEX/$TOTAL] 下载失败: $url" >&2
        FAILED+=("$url")
    fi
done

OK=$((TOTAL - SKIPPED - ${#FAILED[@]}))
echo ""
echo "完成: 成功 $OK / $TOTAL"
if [ "${#FAILED[@]}" -gt 0 ]; then
    echo "失败链接:" >&2
    printf '  %s\n' "${FAILED[@]}" >&2
    exit 1
fi
