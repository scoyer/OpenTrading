# 自托管公开站部署

本文说明如何把 OpenTrading 部署到自己的 Linux 服务器，作为公开匿名网站运行：访客无需登录即可看行情和使用工具，自选、布局、画线、研究记录等个人数据保存在各自浏览器的 IndexedDB 中。这与 [trade.blacknico.com](https://trade.blacknico.com) 的运行方式一致，功能边界见[公开网站](PUBLIC_SITE.md)。普通本地 Windows 使用不受影响，两种方式共用同一份代码。

## 准备

| 项目 | 要求 |
| --- | --- |
| 服务器 | Ubuntu/Debian 等 Linux，约 1 核 1.5 GB 内存即可（systemd 已限制应用合计 1 核 / 1.5 GB） |
| 域名 | **必需**。公开模式实时行情的 WebSocket 校验 HTTPS Origin 与 `PUBLIC_HOST`，纯 IP + 自签证书会被浏览器拦截或告警 |
| 软件 | Python **3.12.x**、Node.js **≥ 22.12.0**（仅构建前端时需要，运行时不需要）、nginx、certbot（可用系统包管理器安装） |
| 数据库 | SQLite（默认，自动创建）或已有 PostgreSQL |

域名需要先解析到服务器 IP。以 Ubuntu 为例安装基础软件：

```bash
sudo apt update
sudo apt install -y python3.12 python3.12-venv nginx certbot curl
# Node.js >= 22.12.0 按 NodeSource 官方说明安装
```

## 一键安装

在服务器上检出代码（你自己的仓库或 fork），在项目根目录运行：

```bash
git clone <你的仓库地址> OpenTrading && cd OpenTrading
sudo bash scripts/deploy/install_public_site.sh --domain example.com
```

脚本完成全部工作：创建 `opentrading` 系统用户和 `/srv/opentrading/{releases,shared,venv}` 目录布局、安装锁定依赖、生成环境文件、迁移数据库、以公开模式构建前端、注册并启动 `opentrading-api` 与 `opentrading-background` 两个 systemd 服务、写入 nginx 站点配置并尝试签发证书。它可重复运行：环境文件存在时保留不动，服务重启而非重建。

证书签发采用 certbot webroot 模式：脚本先启用 80 端口的验证路径，签发成功后再启用完整 HTTPS 配置。未安装 certbot 时脚本会保留 80 端口配置并提示手动处理；证书就位后**重新运行一次安装脚本**即可启用 HTTPS。建议之后运行 `sudo certbot register --email <你的邮箱>` 补充到期通知，证书续期由 certbot 的 systemd 定时任务自动完成。

安装结束后验收：

```bash
systemctl status opentrading-api opentrading-background
curl http://127.0.0.1:4335/health        # 后端进程
curl https://example.com/health          # 完整公开链路
```

常用可选参数：`--db-url postgresql://user:password@localhost/opentrading` 指定数据库（缺省使用 `shared/opentrading.db` 的 SQLite）；`--python /path/to/python3.12` 指定解释器；`--skip-nginx` 跳过 nginx 配置；`--keep-node-modules` 构建后保留前端依赖目录。完整列表运行 `sudo bash scripts/deploy/install_public_site.sh --help`。

## 手动部署

不想运行脚本时，按以下步骤操作，效果相同。

1. 创建用户与目录，布局与 `deployment/` 中的 systemd 单元约定一致：

```bash
sudo useradd --system --home-dir /srv/opentrading --shell /usr/sbin/nologin opentrading
sudo mkdir -p /srv/opentrading/{releases,shared/runtime,shared/acme,shared/nginx-cache}
```

2. 把代码复制到版本目录并建立 `current` 指针（保留旧版本便于回退）：

```bash
sudo mkdir -p /srv/opentrading/releases/20260101-000000
sudo tar -C /path/to/OpenTrading --exclude=./.git --exclude=./frontend/node_modules -cf - . \
  | sudo tar -C /srv/opentrading/releases/20260101-000000 -xf -
sudo ln -sfn /srv/opentrading/releases/20260101-000000 /srv/opentrading/current
sudo chown -R opentrading:opentrading /srv/opentrading
```

3. 安装依赖并构建前端（`--no-deps`：锁文件已提供完整依赖集，直接解析会撞上被项目排除的旧包名）：

```bash
sudo python3.12 -m venv /srv/opentrading/venv
sudo /srv/opentrading/venv/bin/python -m pip install --no-deps --require-hashes -r /srv/opentrading/current/requirements.lock
cd /srv/opentrading/current/frontend && sudo npm ci && sudo npm run build:public
```

4. 写入 `/srv/opentrading/shared/opentrading.env`（权限 640，属主 opentrading）：

```dotenv
PUBLIC_SITE=true
PUBLIC_HOST=example.com
DATABASE_URL=sqlite:////srv/opentrading/shared/opentrading.db
RUNTIME_ROOT_DIR=/srv/opentrading/shared/runtime
```

`RUNTIME_ROOT_DIR` 必须指向 `shared` 下：服务单元启用了 `ProtectSystem=strict`，只有 `shared` 可写，日志、行情归档和临时文件都从这里派生。

5. 迁移数据库并安装服务：

```bash
cd /srv/opentrading/current
sudo -u opentrading env $(sudo grep -v '^#' /srv/opentrading/shared/opentrading.env | xargs) \
  /srv/opentrading/venv/bin/python -m scripts.prepare_db
sudo cp /srv/opentrading/current/deployment/opentrading-{api,background}.service \
        /srv/opentrading/current/deployment/opentrading.slice /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now opentrading-api opentrading-background
```

6. 配置 nginx。复制 `deployment/nginx-selfhost.conf.example`，把 `YOUR_DOMAIN` 全部替换为你的域名，放入 `/etc/nginx/sites-available/opentrading` 并链接到 `sites-enabled`（无 sites-available 的发行版放入 `/etc/nginx/conf.d/`）。同时把 `/srv/opentrading/current/deployment/page-headers.conf` 里的 `trade.blacknico.com` 替换为你的域名（CSP 中的 WebSocket 地址）。签发证书后检查并重载：

```bash
sudo certbot certonly --webroot -w /srv/opentrading/shared/acme -d example.com
sudo nginx -t && sudo systemctl reload nginx
```

## 更新与回退

更新在新的代码检出版本目录进行，环境和数据始终在 `shared`，更新过程不清空数据：

```bash
cd /path/to/OpenTrading && git pull
sudo bash scripts/deploy/update_public_site.sh            # 发布当前检出，默认保留最近 5 个版本
sudo bash scripts/deploy/update_public_site.sh --list     # 查看已安装版本与 current 指向
sudo bash scripts/deploy/update_public_site.sh --rollback # 回退到上一个版本，或 --rollback <版本ID>
```

回退只切换 `current` 指针并重启服务，不回滚数据库；跨多个数据库迁移回退时，先在目标版本上运行 `scripts.prepare_db` 确认兼容。

## 排查

| 现象 | 处理 |
| --- | --- |
| 服务未启动 | `journalctl -u opentrading-api -u opentrading-background -e` 查看报错 |
| 页面打不开、接口 502 | `systemctl status opentrading-api`；确认 `curl http://127.0.0.1:4335/health` 正常后查 nginx：`nginx -t`、证书路径、`PUBLIC_HOST` 是否与域名一致 |
| 实时行情连不上 | 公开模式 WebSocket 强制校验 HTTPS Origin 与 `PUBLIC_HOST`，确认用 HTTPS 域名访问且两者一致 |
| 首次打开无历史行情 | 后台任务正在进行首次采集，稍等后刷新；`journalctl -u opentrading-background -f` 观察进度 |
| 磁盘增长 | 行情归档与日志位于 `shared/runtime`；旧版本位于 `releases/`，用更新脚本的 `--keep-releases` 控制 |

公开模式的接口限制（匿名可访问的路由白名单、请求体与频率上限、单并发计算）由 `app/public_site.py` 实现，并有 `test/test_public_site.py` 回归保护；服务器只提供行情与无状态计算，不暴露个人数据接口。安全基线（限流、缓存、CSP、隐藏接口文档）已包含在 nginx 模板中，位于 Cloudflare 之后时需按模板内注释恢复真实 IP 配置，否则限流按代理地址误判。
