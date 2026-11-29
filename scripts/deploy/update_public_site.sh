#!/usr/bin/env bash
# 公开站的版本更新与回退。发布逻辑复用 install_public_site.sh：当前源码检出
# 会安装成新的 releases/<时间戳> 目录，切换 current 指针并重启服务；环境与数据
# 一直位于 shared，更新过程不清空数据。
#
# 用法（在更新后的项目根目录）：
#   sudo bash scripts/deploy/update_public_site.sh [--domain example.com ...]   发布当前检出为新版本
#   sudo bash scripts/deploy/update_public_site.sh --list                       列出已安装版本
#   sudo bash scripts/deploy/update_public_site.sh --rollback [版本ID]          回退（缺省上一个版本）
#   sudo bash scripts/deploy/update_public_site.sh --keep-releases 5            发布并只保留最近 5 个版本
#
# 其余参数与 install_public_site.sh 相同；--domain 仅在需要重新配置 nginx 时才需要传入。

set -euo pipefail

APP_ROOT="/srv/opentrading"
KEEP_RELEASES=5
ROLLBACK=0
LIST=0
FORWARD_ARGS=()

fail() { echo "错误：$*" >&2; exit 1; }
info() { echo "[update] $*"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --rollback) ROLLBACK=1; shift ;;
        --list) LIST=1; shift ;;
        --keep-releases) KEEP_RELEASES="${2:?--keep-releases 需要一个数值}"; shift 2 ;;
        --help|-h) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) FORWARD_ARGS+=("$1"); shift ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_SCRIPT="$SCRIPT_DIR/install_public_site.sh"

current_release() {
    readlink "$APP_ROOT/current" 2>/dev/null || true
}

list_releases() {
    echo "已安装版本（$APP_ROOT/releases，时间倒序）："
    local current name
    current="$(current_release)"
    ls -1 "$APP_ROOT/releases" 2>/dev/null | sort -r | while read -r name; do
        if [ "$APP_ROOT/releases/$name" = "$current" ]; then
            echo "  $name  <- current"
        else
            echo "  $name"
        fi
    done
}

switch_release() {
    local target_dir="$1" target_name
    target_name="$(basename "$target_dir")"
    [ -d "$target_dir" ] || fail "版本不存在：$target_name"
    ln -sfn "$target_dir" "$APP_ROOT/current"
    systemctl restart opentrading-api.service opentrading-background.service
    info "已回退到 $target_name 并重启服务。"
}

if [ "$LIST" -eq 1 ]; then
    list_releases
    exit 0
fi

[ "$(id -u)" -eq 0 ] || fail "请用 root 或 sudo 运行。"
[ -d "$APP_ROOT/releases" ] || fail "未检测到已有安装。请先运行 scripts/deploy/install_public_site.sh。"

if [ "$ROLLBACK" -eq 1 ]; then
    CURRENT="$(current_release)"
    [ -n "$CURRENT" ] || fail "current 指针不存在，无法判断回退目标。"
    CURRENT_NAME="$(basename "$CURRENT")"
    if [ "${FORWARD_ARGS[0]:-}" != "" ]; then
        switch_release "$APP_ROOT/releases/${FORWARD_ARGS[0]}"
    else
        TARGET="$(ls -1 "$APP_ROOT/releases" | sort -r | grep -v -F "$CURRENT_NAME" | head -n1 || true)"
        [ -n "$TARGET" ] || fail "没有更早的版本可回退。"
        switch_release "$APP_ROOT/releases/$TARGET"
    fi
    echo "如需再切回：sudo bash scripts/deploy/update_public_site.sh --rollback $CURRENT_NAME"
    exit 0
fi

[ -f "$APP_ROOT/shared/opentrading.env" ] || fail "未找到环境文件。请先运行 scripts/deploy/install_public_site.sh。"

info "发布当前检出为新版本 ..."
bash "$INSTALL_SCRIPT" "${FORWARD_ARGS[@]}"

if [ "$KEEP_RELEASES" -gt 0 ]; then
    # current 刚发布即为最新，排序后位于首位，永远不会进入待清理范围。
    ls -1 "$APP_ROOT/releases" | sort -r | tail -n +"$((KEEP_RELEASES + 1))" | while read -r old; do
        rm -rf "$APP_ROOT/releases/$old"
        info "已清理旧版本 $old。"
    done
fi
