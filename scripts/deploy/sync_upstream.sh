#!/usr/bin/env bash
# 从上游 CheshireMew/OpenTrading 同步更新到本 fork。
#
# 本 fork 的历史经过瘦身（剔除 docs/verification/ 与 data/heimdall.db），与上游
# 哈希不一致，不能直接 merge，也不能使用 GitHub 网页的 Sync fork 按钮。本脚本
# 用与初始瘦身完全相同的过滤规则重写拉取到的上游分支：filter-repo 的重写结果是
# 确定性的，两侧提交哈希得以对齐，之后执行普通 merge 即可，冲突处理与常规合并
# 相同。脚本可重复运行。
#
# 用法（项目根目录）：bash scripts/deploy/sync_upstream.sh [上游分支名，默认 main]
# 同步完成后：git push（冲突时解决后 git add 并 git merge --continue）

set -euo pipefail

UPSTREAM_URL="https://github.com/CheshireMew/OpenTrading.git"
BRANCH="${1:-main}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

if command -v git-filter-repo >/dev/null 2>&1; then
    FILTER_REPO=(git filter-repo)
elif "$ROOT_DIR/venv/bin/python" -m git_filter_repo --help >/dev/null 2>&1; then
    FILTER_REPO=("$ROOT_DIR/venv/bin/python" -m git_filter_repo)
else
    echo "错误：需要 git-filter-repo。安装：pip install git-filter-repo 或 apt install git-filter-repo" >&2
    exit 1
fi

if ! git remote get-url upstream >/dev/null 2>&1; then
    git remote add upstream "$UPSTREAM_URL"
else
    git remote set-url upstream "$UPSTREAM_URL"
fi

echo "[sync] 拉取上游 $BRANCH ..."
git fetch upstream "$BRANCH"

echo "[sync] 以相同规则重写上游分支，对齐提交哈希 ..."
"${FILTER_REPO[@]}" --force --invert-paths \
    --path data/heimdall.db \
    --path docs/verification/ \
    --refs "refs/remotes/upstream/$BRANCH"

echo "[sync] 合并 upstream/$BRANCH ..."
if git merge "upstream/$BRANCH" -m "Merge upstream $BRANCH (filtered)"; then
    echo "[sync] 完成。执行 git push 推送到你的 fork。"
else
    echo "[sync] 存在冲突：解决后 git add 并 git merge --continue，然后 git push。" >&2
    exit 1
fi

# 回收拉取到的原始上游对象（过滤后已不可达），避免本地仓库随每次同步膨胀。
GIT_DIR="$(git rev-parse --git-dir)"
rm -f "$GIT_DIR/FETCH_HEAD"
git reflog expire --expire-unreachable=now --all >/dev/null 2>&1 || true
git gc --prune=now --quiet
