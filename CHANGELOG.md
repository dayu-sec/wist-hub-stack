# CHANGELOG

## [0.15.0-alpha] - 2026-12-26

### 变更

- `WIST_HUB_CTRL_IMAGE_TAG` `v0.11.0-alpha` → **`v0.12.0-alpha`**：升级 `wist-cred-peer 0.9`
  （安全资源订阅：`[credentials].secrets_store_path` / `secrets_key_path`，密文落盘 `data/ctrl/secrets.json`、
  订阅者私钥 `data/ctrl/secret.key`，`/healthz` 增加 secrets 状态字段）。`WIST_HUB_WEB_IMAGE_TAG` 保持 `v0.11.0-alpha`。
- `sys/merged_vars.yml` 与 `sys/setting/vars.yml` 同步。

### 修复

- **令牌一天后失效**：模板移除 `max_ttl_by_role = { admin = 86400, download = 2592000 }`。
  之前 ctrl 在验证侧按 `issued_at + 24h` 截断所有带 `admin` 角色的令牌（即使 cred 签发 30 天也只能用 1 天）；
  现在不设验证侧上限，有效期完全由 cred 的 `issue.max_ttl_seconds` 决定。
- 升级注意：需 `gops sys localize` 重渲染 `configs/ctrl/wist-hub-ctrl.toml` 并重启 ctrl；
  此前签发的 admin 令牌在重启后恢复可用直到 cred 原始 `expires_at`，无需重新签发。
- README 补充安全资源说明与 `data/ctrl/secrets.json` / `data/ctrl/secret.key` 文件表。

## [0.14.0-alpha] - 2026-12-21

### 变更

- `WIST_HUB_CTRL_IMAGE_TAG` `v0.10.0-alpha` → **`v0.11.0-alpha`**：ctrl 新增
  `[credentials].trust_anchors` 配置并升级 `wist-cred-peer 0.7`，cred 可主动拉取本服务的信任证书。
  `WIST_HUB_WEB_IMAGE_TAG` 保持 `v0.11.0-alpha`。
- 新增 `CREDENTIALS_TRUST_ANCHOR_FILE`（默认空）：自签 web CA 模式自动暴露
  `/certs/public/web-ca.crt.pem`，外部公开证书（Let's Encrypt）模式默认不暴露，可显式指定覆盖。
- `sys/merged_vars.yml` 与 `sys/setting/vars.yml` 同步。

## [0.13.0-alpha] - 2026-12-21

### 变更

- `WIST_HUB_WEB_IMAGE_TAG` `v0.10.0-alpha` → **`v0.11.0-alpha`**：源详情复制改为预签名下载直链、
  Release 包下载命令一键复制（curl / wget）、同步记录页搜索框 / 状态 tab / 时间范围筛选与直达链接。
  `WIST_HUB_CTRL_IMAGE_TAG` 保持 `v0.10.0-alpha`。

## [0.12.0-alpha] - 2026-12-21

### 变更

- `WIST_HUB_CTRL_IMAGE_TAG` `v0.9.0-alpha` → **`v0.10.0-alpha`**：接入 wist-cred trust bundle / issuer keyset
  与 P-384 校验（Ed25519 / ECDSA P-384 双格式签名、trust bundle 落盘 `data/ctrl/trust-bundle.json`、
  `/healthz` 增加信任锚与 keyset 状态）。`WIST_HUB_WEB_IMAGE_TAG` 保持 `v0.10.0-alpha`。
- `sys/scripts/init-web-tls.sh`：证书生成迁到 `wist-pki` CLI（新生成一律 ECDSA P-384；
  已有 CA / 叶证书继续复用，不重换信任锚）；新增 `sys/scripts/lib/wist-pki.sh` 与
  `dev/tests/web-tls-p384.test.sh`，CI Verify 阶段预置 `wist-pki v0.2.1`。
- `sys/scripts/init-stack.sh`：cred 材料自检在 `issuer-root.pub` 缺失时提示重新接入 / 导出，
  并提示首次接入或重新接入后重启一次 ctrl 让 `trust-bundle-signing.pub` / `issuer-root.pub` 生效。
- 接入命令示例补充 `--insecure`（首次自签入口）。

## [0.11.2-alpha] - 2026-12-20

### 打包

- 部署包内置 `wist-pki` 预编译件：`bin/<triple>/wist-pki`（`v0.2.1`，
  `x86_64-unknown-linux-musl` / `aarch64-unknown-linux-musl` / `aarch64-apple-darwin`），
  现场接入 wist-cred 时无需在部署机装 Rust / `cargo install`。

## [0.11.1-alpha] - 2026-12-17

### 修复

- 轮询 tag 过滤默认值由 `^v[0-9]` 放宽为 `^v?[0-9]`，同时匹配 `v0.x` 与 `0.x`
  （如 `wp-labs/warp-fusion` 的 `0.21.0-alpha`），仍排除 `latest` / `sha256-…` 等非版本 tag。

## [0.11.0-alpha] - 2026-12-17

### 新增（外部公开证书支持）

- 新增 `WEB_TLS_CERT_FILE` / `WEB_TLS_KEY_FILE`：配置后 `localize` 只校验并同步外部公开证书
  （如 Let's Encrypt 的 fullchain + privkey）到 `identity/web`，不再生成网页自签 CA / 叶。
- 配置了外部证书但文件缺失、证书与私钥不匹配、证书已过期时直接失败（fail-closed），
  避免升级流程用自签证书覆盖现场公开证书。

## [0.10.0-alpha] - 2026-12-16

### 变更

- `wist-hub-ctrl` 镜像升到 `v0.9.0-alpha`（源分组与分组说明接口）。
- `wist-hub-web` 镜像升到 `v0.10.0-alpha`（分组列表 / 组内源列表与同步记录分组筛选）。
- 其余现场数据与配置无变更。

## [0.9.0-alpha] - 2026-12-15

### 变更

- `wist-hub-ctrl` 镜像升到 `v0.8.0-alpha`（开放面仅校验角色、新增匿名 OpenAPI 契约）。
- `wist-hub-web` 镜像升到 `v0.9.0-alpha`（接口清单页 AI 阅读地址与复制）。
- 其余现场数据与配置无变更。

## [0.8.0-alpha] - 2026-12-15

### 变更

- `wist-hub-web` 镜像升到 `v0.8.0-alpha`；`wist-hub-ctrl` 保持 `v0.7.0-alpha`。
- 其余现场数据与配置无变更。

## [0.7.0-alpha] - 2026-12-15

### 变更

- 镜像 tag 升到 `v0.7.0-alpha`（ctrl / web 同版本发布）。
- 发布流水线暂时只推 ghcr 镜像，不推 TCR。
- 其余现场数据与配置无变更。

## [0.6.0-alpha] - 2026-12-15

### 变更

- 镜像 tag 升到 `v0.6.0-alpha`（ctrl / web 同版本发布）。
- 其余现场数据与配置无变更。

## [0.5.0-alpha] - 2026-12-15

### 变更（现场数据与镜像 tag）

- ctrl 配置模板不再渲染 `[[sources]]` / `[[targets]]`；localize 首次生成
  `configs/ctrl/wist-hub-ctrl.d/sources.toml` 与 `targets.toml` 种子，之后升级不覆盖。
- 新增 `WIST_HUB_TCR_DOWNLOAD_REGISTRY` 与 `WIST_HUB_S3_*` 变量，target 种子支持 COS / S3
  二进制包存储与独立开放下载地址。
- 镜像 tag 升到 `v0.5.0-alpha`（ctrl / web 同版本发布）。
- 现场升级注意：已有 `sources.toml` / `targets.toml` 不会被覆盖；如需使用新种子请手动调整。

## [0.4.0-alpha] - 2026-12-14

### 变更（套件更名为 wist-hub）

- 栈名、compose 项目名、容器名、变量与密钥键统一改为 `wist-hub` / `WIST_HUB_*` /
  `SEC_WIST_HUB_*`；PG 库名与用户名改为 `wist_hub`。
- ctrl 配置模板改名为 `sys/configs/ctrl/wist-hub-ctrl.toml.tpl`，渲染产物与覆盖层目录
  同步改为 `wist-hub-ctrl.toml` / `wist-hub-ctrl.d`。
- 镜像 tag 升到 `v0.4.0-alpha`（新仓库名由 CI 产出）。
- 现场升级注意：旧卷 `warp-hub-stack_pg-data`、旧密钥键与旧 cred audience `warp-hub`
  不会自动迁移；需要按新名字重建 / 重新接入。

## [0.3.0-alpha] - 2026-12-14

### 变更

- ctrl 模板默认目标改名为 `txc-cn`（腾讯云 · 大陆），对齐有限的 target 目录（不按城市拆）。
- 镜像 tag 升到 `v0.3.0-alpha`。

## [0.2.0-alpha] - 2026-12-13

### 新增（独立开放面入口）

- `[open]` **常驻渲染**（public_base_url 为空也保留段）：接入 cred 前页面就能显示真实基址，
  listener 仍由 `[credentials]` 是否存在决定是否启动。

- 新增 `open` 服务（复用 `wist-hub-web` 镜像）：只代理 `/open/v1/*` 与 `/livez`，其余 404；
  ctrl 的 19301 不再发布到宿主。
- 变量：`OPEN_HOST_PORT` 默认改 19445（入口宿主端口）、新增 `OPEN_DOMAIN`（web 叶证书的
  额外 SAN）；`OPEN_PUBLIC_BASE_URL` 建议写 `https://<域名>:<端口>`。
- `[open].probe_ca_file` 指向 `/certs/public/web-ca.crt.pem`，TLS 探活只信栈自己的 CA。

### 变更（开放面分离 + 零信任）

- ctrl 起两个监听：管理面 `/api/*`（控制台）与开放面 `/open/v1/*`（站点 / 安装脚本）。
  栈里新增 `OPEN_BIND_IP` / `OPEN_HOST_PORT` / `OPEN_PUBLIC_BASE_URL`（默认回环）。
- 开放面令牌由 wist-cred 签发（`download` 角色 + `resources.components`），栈不存任何站点令牌；
  `[open]` 只在 cred 接入后（`cred_enabled`）渲染，与 `[credentials]` 同生同死。
- 容器健康检查从 `/healthz` 改为 `/livez`（`/healthz` 现在要令牌）。
- 渲染值新增 `open_public_base_url`；`max_ttl_by_role` 写进 `[credentials]`。

## 0.1.0 · 2026-12-05

### 新增（首个可部署栈）

- `sys/docker-compose.yml`：`web`（TLS 入口 + 同源反代）+ `ctrl`（分发引擎 / 管理面 /
  wist-cred 验证方）+ `pg`（账本）。管理面与 PG 不映射宿主端口。
- `_gal/` + `sys/workflows/operators.gxl`：`gops sys localize` 会执行 `gx run localize`，
  渲染 `configs/`（ctrl 配置、nginx 站点配置）并备料运行态。
- `sys/configs/ctrl/wist-hub-ctrl.toml.tpl`：出厂源清单；`[[targets]]` / `[targets.storage]` /
  `[github]` / `[credentials]` 按“密钥或材料是否真的在”条件渲染，缺省不影响启动。
- `sys/scripts/init-hub-config.sh`：生成渲染值（含条件开关），幂等。
- `sys/scripts/init-stack.sh`：目录 / 密钥（生成 `SEC_WIST_HUB_ADMIN_TOKEN` 与
  `SEC_WIST_HUB_PG_PASSWORD`）/ cred 材料自检 / web TLS，幂等。
- `sys/scripts/init-web-tls.sh`：web CA + 叶证书（两级，CA 只建一次）。
- `sys-prj.yml`：`secrets`（0640，PG 口令由 gops 注入）、`pkg_exclude` / `protect` /
  `contract`（`identity`）/ `backup`。
- `dev/lint.sh`、`dev/tests/env-example-drift.test.sh`、`.github/workflows/release.yml`
  （verify → package → release）。

### 说明

- 镜像 tag 在 `sys/setting/vars.yml`（`WIST_HUB_CTRL_IMAGE_TAG` / `WIST_HUB_WEB_IMAGE_TAG`），
  只接受 CI 产物；本仓不构建镜像。
- 管理面凭据默认只认 break-glass 口令；接入 wist-cred 后（材料落在
  `identity/hub/cred/`）再 localize 一次即切换到 `wcr_…` 凭据。
