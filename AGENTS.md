# OpenTrading 开发规则（供 AI 助手阅读）

本仓库是 [CheshireMew/OpenTrading](https://github.com/CheshireMew/OpenTrading) 的 fork（维护者：scoyer）。上游以 Windows 为验收平台，本 fork 额外维护 Linux 本地部署与服务器部署。

## 提交与推送

- **一个完整特性做完并验证通过后才提交一次**；不要边改边提交碎片化的过程提交。提交信息用英文祈使句概括整个特性（跟随上游风格）。
- 提交后推送到 `origin`（fork）。`upstream` 只读，用于同步。

## 同步上游（重要）

- 本 fork 的历史经过重写（剔除了 `data/heimdall.db` 与 `docs/verification/`），**不能直接 merge 上游分支，绝不能使用 GitHub 网页的 Sync fork 按钮**。
- 唯一正确的同步方式：`bash scripts/deploy/sync_upstream.sh`（用与初始重写完全一致的过滤规则对齐哈希后再合并）。**不要改动过滤规则里的路径列表**。

## 本机部署约定（Linux）

- API 运行在 `127.0.0.1:8010`（8000 被同机另一个项目占用，勿动）。
- 两个常驻进程：`venv/bin/python -m uvicorn app.main:app --host 0.0.0.0 --port 8010 --no-server-header` 和 `APP_RUNTIME_ROLE=background venv/bin/python -m scripts.run_background_runtime`。
- 本地模式（非 `PUBLIC_SITE`），数据库为 `.opentrading_runtime/` 下的 SQLite；`.env` 中配置了 Binance 公共镜像（本网络 `api.binance.com` 返回 451 地理封锁）。

## Linux 环境要点

- Python 必须 3.12.x（本机 venv 由 uv 安装的 3.12.10 创建）。
- 依赖安装必须带 `--no-deps`：`venv/bin/python -m pip install --no-deps --require-hashes -r requirements.lock`（锁文件提供完整依赖集；直接解析会撞上被排除的旧包名 `py-mini-racer`）。
- 前端构建：`npm --prefix frontend run build`（含 vue-tsc 类型检查，能抓住类型错误）。本地模式用 `build`，公开站用 `build:public`，不要混用。
- `frontend/node_modules` 里 `pinets` 与 `@luxalgo` 是服务端 Pine 回测的运行时依赖（`frontend/src/modules/chartWorkspace/pineComputation.mjs` 直接 `import 'pinets'`），精简磁盘时不可删除。

## 验证习惯

- 前端改动必须 `npm run build` 通过（类型检查）；涉及交互的改动用浏览器实测后再提交。
- 后端改动跑 `pytest`；架构边界由 `test/test_architecture_boundaries.py` 强制。
- 健康检查：`curl http://127.0.0.1:8010/health/live`。
