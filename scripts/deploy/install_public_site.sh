#!/usr/bin/env bash
# 把当前源码检出安装为公开匿名模式的 Linux 服务器部署。
#
# 用法（在项目根目录）：
#   sudo bash scripts/deploy/install_public_site.sh --domain example.com
#
# 可选参数：
#   --domain <域名>     公开站点域名；用于 nginx、PUBLIC_HOST 与 CSP，缺省时跳过 nginx 配置
#   --db-url <URL>      数据库连接串；缺省使用 shared/ 下的 SQLite
#   --python <路径>     指定 Python 3.12 解释器；缺省尝试 python3.12 / python3
#   --skip-nginx        只安装应用服务，不配置 nginx
#   --keep-node-modules 构建后保留 frontend/node_modules（默认删除以控制磁盘占用）
#
# 脚本可重复运行：环境文件存在时保留不动，systemd 服务会被重启。

set -euo pipefail

APP_USER="opentrading"
APP_ROOT="/srv/opentrading"
APP_GROUP="opentrading"
BACKEND_PORT="4335"

DOMAIN=""
DB_URL=""
PYTHON_BIN=""
SKIP_NGINX=0
KEEP_NODE_MODULES=0

print_usage() {
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
}

while [ $# -gt 0 ]; do
    case "$1" in
        --domain) DOMAIN="${2:?--domain 需要一个值}"; shift 2 ;;
        --db-url) DB_URL="${2:?--db-url 需要一个值}"; shift 2 ;;
        --python) PYTHON_BIN="${2:?--python 需要一个值}"; shift 2 ;;
        --skip-nginx) SKIP_NGINX=1; shift ;;
        --keep-node-modules) KEEP_NODE_MODULES=1; shift ;;
        --help|-h) print_usage ;;
        *) echo "未知参数：$1（用 --help 查看用法）" >&2; exit 2 ;;
    esac
done

fail() { echo "错误：$*" >&2; exit 1; }
info() { echo "[install] $*"; }

[ "$(uname -s)" = "Linux" ] || fail "本脚本只支持 Linux 服务器部署。"
[ "$(id -u)" -eq 0 ] || fail "请用 root 或 sudo 运行。"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

# ---------------------------------------------------------------- 前置检查

if [ -z "$PYTHON_BIN" ]; then
    for candidate in python3.12 python3; do
        if command -v "$candidate" >/dev/null 2>&1; then
            if "$candidate" -c 'import sys; sys.exit(0 if sys.version_info[:2] == (3, 12) else 1)'; then
                PYTHON_BIN="$(command -v "$candidate")"
                break
            fi
        fi
    done
fi
[ -n "$PYTHON_BIN" ] || fail "未找到 Python 3.12.x。请安装后重试，或用 --python 指定解释器路径。"

command -v node >/dev/null 2>&1 || fail "未找到 node。构建前端需要 Node.js >= 22.12.0。"
NODE_VERSION="$(node --version | sed 's/^v//')"
if [ "$(printf '%s\n' "22.12.0" "$NODE_VERSION" | sort -V | head -n1)" != "22.12.0" ]; then
    fail "node 版本过低（当前 $NODE_VERSION，需要 >= 22.12.0）。"
fi
command -v npm >/dev/null 2>&1 || fail "未找到 npm。"

command -v tar >/dev/null 2>&1 || fail "未找到 tar。"
command -v runuser >/dev/null 2>&1 || fail "未找到 runuser（需要 util-linux）。"

# ---------------------------------------------------------------- 用户与目录布局

if ! id "$APP_USER" >/dev/null 2>&1; then
    useradd --system --home-dir "$APP_ROOT" --shell /usr/sbin/nologin "$APP_USER"
    info "已创建系统用户 $APP_USER。"
fi

mkdir -p "$APP_ROOT/releases" "$APP_ROOT/shared/acme" "$APP_ROOT/shared/nginx-cache" "$APP_ROOT/shared/runtime"
# 运行时数据、SQLite 数据库和 npm 缓存都以应用用户写入 shared。
chown -R "$APP_USER:$APP_GROUP" "$APP_ROOT/shared"
if id www-data >/dev/null 2>&1; then
    chown www-data "$APP_ROOT/shared/nginx-cache"
fi

# ---------------------------------------------------------------- 复制为新版本

RELEASE_ID="$(date +%Y%m%d-%H%M%S)"
if git -C "$SOURCE_DIR" rev-parse --short HEAD >/dev/null 2>&1; then
    RELEASE_ID="$RELEASE_ID-$(git -C "$SOURCE_DIR" rev-parse --short HEAD)"
fi
RELEASE_DIR="$APP_ROOT/releases/$RELEASE_ID"

info "安装源码到 $RELEASE_DIR ..."
mkdir -p "$RELEASE_DIR"
tar -C "$SOURCE_DIR" \
    --exclude=./.git \
    --exclude=./.opentrading_runtime \
    --exclude=./venv \
    --exclude=./.venv \
    --exclude=./frontend/node_modules \
    --exclude=./frontend/dist \
    -cf - . | tar -C "$RELEASE_DIR" -xf -
chown -R "$APP_USER:$APP_GROUP" "$RELEASE_DIR"

# ---------------------------------------------------------------- Python 依赖

if [ ! -x "$APP_ROOT/venv/bin/python" ]; then
    info "创建虚拟环境 ..."
    "$PYTHON_BIN" -m venv "$APP_ROOT/venv"
    chown -R "$APP_USER:$APP_GROUP" "$APP_ROOT/venv"
fi

info "安装锁定依赖（requirements.lock）..."
runuser -u "$APP_USER" -- "$APP_ROOT/venv/bin/python" -m pip install --quiet --upgrade pip
# --no-deps：锁文件已提供完整依赖集；直接解析会撞上被项目排除的旧包名 py-mini-racer。
runuser -u "$APP_USER" -- "$APP_ROOT/venv/bin/python" -m pip install --quiet --no-deps --require-hashes -r "$RELEASE_DIR/requirements.lock"

# ---------------------------------------------------------------- 环境文件

ENV_FILE="$APP_ROOT/shared/opentrading.env"
if [ ! -f "$ENV_FILE" ]; then
    if [ -z "$DB_URL" ]; then
        DB_URL="sqlite:///$APP_ROOT/shared/opentrading.db"
    fi
    PUBLIC_HOST="${DOMAIN:-localhost}"
    cat > "$ENV_FILE" <<EOF
PUBLIC_SITE=true
PUBLIC_HOST=$PUBLIC_HOST
DATABASE_URL=$DB_URL
RUNTIME_ROOT_DIR=$APP_ROOT/shared/runtime
EOF
    chown "$APP_USER:$APP_GROUP" "$ENV_FILE"
    chmod 640 "$ENV_FILE"
    info "已生成 $ENV_FILE（数据库：$DB_URL）。"
else
    info "环境文件已存在，保留现有配置：$ENV_FILE"
fi

# ---------------------------------------------------------------- 前端构建

info "构建前端（公开模式 build:public）..."
runuser -u "$APP_USER" -- env HOME="$APP_ROOT/shared" npm --prefix "$RELEASE_DIR/frontend" ci --no-audit --no-fund
runuser -u "$APP_USER" -- env HOME="$APP_ROOT/shared" npm --prefix "$RELEASE_DIR/frontend" run build:public
[ -f "$RELEASE_DIR/frontend/dist/index.html" ] || fail "前端构建未产出 dist/index.html。"
if [ "$KEEP_NODE_MODULES" -eq 0 ]; then
    rm -rf "$RELEASE_DIR/frontend/node_modules"
fi

# 公开站 CSP 里的 WebSocket 地址按实际域名替换（仅改安装副本）。
if [ -n "$DOMAIN" ]; then
    sed -i "s/trade\.blacknico\.com/$DOMAIN/g" "$RELEASE_DIR/deployment/page-headers.conf"
fi

# ---------------------------------------------------------------- 数据库迁移

info "执行数据库迁移 ..."
(
    cd "$RELEASE_DIR"
    set -a
    # shellcheck disable=SC1090
    . "$ENV_FILE"
    set +a
    runuser -u "$APP_USER" -- "$APP_ROOT/venv/bin/python" -m scripts.prepare_db
)

# ---------------------------------------------------------------- 切换版本并启动服务

ln -sfn "$RELEASE_DIR" "$APP_ROOT/current"

for unit in opentrading-api.service opentrading-background.service opentrading.slice; do
    install -m 644 "$RELEASE_DIR/deployment/$unit" "/etc/systemd/system/$unit"
done
systemctl daemon-reload
systemctl enable opentrading-api.service opentrading-background.service >/dev/null
systemctl restart opentrading-api.service opentrading-background.service
info "应用服务已启动。"

# ---------------------------------------------------------------- nginx 与证书

install_nginx_conf() {
    local target="$1"
    sed "s/YOUR_DOMAIN/$DOMAIN/g" "$RELEASE_DIR/deployment/nginx-selfhost.conf.example" > "$target"
}

write_http_only_conf() {
    # 证书未签发前先只启用 80 端口跳转与 ACME 验证路径。
    cat > "$NGINX_SITE_CONF" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;
    location ^~ /.well-known/acme-challenge/ { root $APP_ROOT/shared/acme; }
    location / { return 308 https://$DOMAIN\$request_uri; }
}
EOF
}

NGINX_HANDLED=0
if [ "$SKIP_NGINX" -eq 0 ] && [ -n "$DOMAIN" ]; then
    if command -v nginx >/dev/null 2>&1; then
        if [ -d /etc/nginx/sites-available ]; then
            NGINX_SITE_CONF="/etc/nginx/sites-available/opentrading"
            ln -sfn "$NGINX_SITE_CONF" /etc/nginx/sites-enabled/opentrading
        else
            NGINX_SITE_CONF="/etc/nginx/conf.d/opentrading.conf"
        fi
        if [ -d "/etc/letsencrypt/live/$DOMAIN" ]; then
            info "检测到已有证书，直接写入完整站点配置。"
            install_nginx_conf "$NGINX_SITE_CONF"
            nginx -t && systemctl reload-or-restart nginx
            NGINX_HANDLED=1
        else
            info "先启用 80 端口配置以便签发证书 ..."
            write_http_only_conf
            nginx -t && systemctl reload-or-restart nginx
            if command -v certbot >/dev/null 2>&1; then
                info "通过 certbot webroot 签发证书（未注册邮箱，建议之后运行 certbot 注册）..."
                if certbot certonly --webroot -w "$APP_ROOT/shared/acme" -d "$DOMAIN" \
                    --non-interactive --agree-tos --register-unsafely-without-email; then
                    install_nginx_conf "$NGINX_SITE_CONF"
                    nginx -t && systemctl reload-or-restart nginx
                    NGINX_HANDLED=1
                else
                    echo "警告：证书签发失败。请手动处理后重新运行本脚本以启用 HTTPS。" >&2
                fi
            else
                echo "提示：未安装 certbot。请自行签发 $DOMAIN 的证书到 /etc/letsencrypt/live/$DOMAIN 后重新运行本脚本。" >&2
            fi
        fi
    else
        echo "提示：未找到 nginx，已跳过站点配置。请参考 $RELEASE_DIR/deployment/nginx-selfhost.conf.example 手动配置。" >&2
    fi
elif [ "$SKIP_NGINX" -eq 0 ]; then
    echo "提示：未提供 --domain，已跳过 nginx。公开模式 WebSocket 要求 HTTPS 域名，建议补上域名重新运行。" >&2
fi

# ---------------------------------------------------------------- 验收

sleep 3
if command -v curl >/dev/null 2>&1; then
    if curl -fsS "http://127.0.0.1:$BACKEND_PORT/health" >/dev/null 2>&1; then
        info "后端健康检查通过。"
    else
        echo "警告：健康检查未通过。查看日志：journalctl -u opentrading-api -u opentrading-background -e" >&2
    fi
fi

echo
echo "安装完成。"
echo "  版本目录：$RELEASE_DIR（current 指向它）"
echo "  环境文件：$ENV_FILE"
if [ "$NGINX_HANDLED" -eq 1 ]; then
    echo "  站点地址：https://$DOMAIN/health"
fi
echo "  查看服务：systemctl status opentrading-api opentrading-background"
echo "  查看日志：journalctl -u opentrading-api -u opentrading-background -e"
