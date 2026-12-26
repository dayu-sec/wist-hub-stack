# wist-hub-stack

`wist-hub` 套件的**部署栈**（`gops` / docker-compose）。

需求与方案见 [`../wist-hub-ctrl/docs/artifact-and-image-distribution.md`](../wist-hub-ctrl/docs/artifact-and-image-distribution.md)。

## 组成

| 服务 | 说明 | 端口（宿主） |
|---|---|---|
| `web` | `wist-hub-web`：只读控制台（nginx 静态 + 同源反代 `/api`、`/healthz` → ctrl），TLS 在这里终结 | `${WEB_BIND_IP}:${WEB_HOST_PORT}` → 443 |
| `ctrl` | `wist-hub-ctrl`：分发引擎 + 管理面；唯一持有各云 push 凭据的进程；wist-cred 的验证方 | `${CREDENTIALS_BIND_IP}:${CREDENTIALS_HOST_PORT}` → 3103（mTLS）、`${OPEN_BIND_IP}:${OPEN_HOST_PORT}` → 19301（开放面） |
| `open` | 开放面入口（nginx，复用 web 镜像）：只代理 `/open/v1/*` 与 `/livez` → ctrl:19301，其余 404 | `${OPEN_BIND_IP}:${OPEN_HOST_PORT}` → 443 |
| `pg` | 账本（`hub_run` / `hub_target` / `hub_blob` / `hub_object`） | 仅 compose 网络 |

管理面（19300）与 PG（5432）**不映射宿主端口**：浏览器只跟 web 说话。
开放面是**另一份契约**（`/open/v1/*`）：令牌同样由 wist-cred 签发，但角色是 `download`
且必须声明 `resources.components`。它走**独立入口** `open`（crt 的 19301 只在 compose
网络内）：`OPEN_DOMAIN` 追加到 web 叶证书的 SAN，`OPEN_PUBLIC_BASE_URL` 是对外基址
（OpenAPI servers + TLS 探活都用它），`ctrl` 挂载 `identity/web` 只给探活做信任锚。

## 部署

```bash
# 1) 现场值（可选）：写 ops-prj 的 values/<系统>/sys_value.yml，再：
gops sys localize          # 生成 .env + 渲染 configs/（含 web TLS 证书、密钥、目录）；需要 gx
gops run start             # docker compose up；需要 gops >= 2.7（sys perms）

# 2) 首次登录
#    浏览器打开 https://localhost:19443/
#    把 identity/web/public/web-ca.crt.pem 导入信任库（只需一次，之后换叶零动作）
#    break-glass 口令在 .wist/sec-value.yml 的 SEC_WIST_HUB_ADMIN_TOKEN（由 localize 生成）
```

PG 账本的表结构由 ctrl 启动时自动迁移（`sqlx::migrate!`），不需要单独的 migrate 容器。

`gops run start` 之前 `gops sys localize` 必须跑过：`configs/` 是渲染产物，
`identity/` 里的 web TLS 证书也由它生成（没有证书 nginx 起不来）。

生产站点可用 `WEB_TLS_CERT_FILE` + `WEB_TLS_KEY_FILE` 指向外部公开证书（如 Let's Encrypt 的
`fullchain.pem` / `privkey.pem`）：配置后 localize 只校验并同步证书，不再生成网页自签 CA / 叶；
文件缺失、证书与私钥不匹配或证书过期会直接失败。

### 目录归属

| 路径 | 谁写 | 入库 |
|---|---|---|
| `configs/ctrl/wist-hub-ctrl.toml` | `gx run localize`（`sys/configs/ctrl/*.tpl`） | ❌ |
| `configs/ctrl/wist-hub-ctrl.d/sources.toml` | localize 首次生成种子；之后现场维护（**升级不覆盖**） | ❌ |
| `configs/ctrl/wist-hub-ctrl.d/targets.toml` | localize 首次生成种子；之后现场维护（**升级不覆盖**） | ❌ |
| `configs/ctrl/wist-hub-ctrl.d/<component>.toml` | **ctrl**（Web「添加源」），运行期覆盖层 | ❌ |
| `configs/web/nginx.conf` | `gx run localize`（`sys/configs/web/*.tpl`） | ❌ |
| `identity/web/` | `sys/scripts/init-web-tls.sh`（外部证书同步，或默认 CA + 叶） | ❌（contract） |
| `identity/hub/cred/` | wist-cred 接入命令（join.sh） | ❌（contract） |
| `data/ctrl/credentials.json` | ctrl（摘要表，只存 sha256） | ❌（backup） |
| `data/ctrl/trust-bundle.json` | ctrl（cred 推送的 trust bundle / issuer keyset） | ❌（backup） |
| `data/ctrl/secrets.json` | ctrl（cred 推送的安全资源密文信封） | ❌（backup） |
| `data/ctrl/secret.key` | ctrl（订阅者 X25519 私钥，0600，自动生成） | ❌（backup） |
| `.wist/sec-value.yml` | `init-stack.sh` 生成口令；运维补云凭据 | ❌ |

## 密钥（`.wist/sec-value.yml`，0640）

> 文件里的键**带不带 `SEC_` 前缀都行**：orion-sec 会把键大写并补上 `SEC_`
> （`normalize_sec_key`），栈脚本也按同一口径匹配。惯例是写小写原名（`tcr_username`）。
> 纯数字的值要加引号（YAML 会把它解析成 number，`gops` 拒收非字符串）。



| 键 | 谁生成 | 作用 |
|---|---|---|
| `SEC_WIST_HUB_ADMIN_TOKEN` | `init-stack.sh`（幂等） | break-glass 管理口令（Web 登录的应急入口） |
| `SEC_WIST_HUB_PG_PASSWORD` | `init-stack.sh`（幂等） | 账本库口令（唯一由 gops 注入 compose 的密钥） |
| `SEC_TCR_USERNAME` / `SEC_TCR_PASSWORD` | 运维 | TCR push 凭据；**两个都在**首次 localize 才生成 `targets.toml` 种子 |
| `SEC_TX_COS_SECRET_ID` / `SEC_TX_COS_SECRET_KEY` | 运维 | COS 上传 / 预签名；**两个都在**种子里才带 `binary_packages`（COS） |
| `SEC_S3_ACCESS_KEY_ID` / `SEC_S3_SECRET_ACCESS_KEY` | 运维 | S3 上传 / 预签名；**两个都在**种子里才带 `binary_packages`（S3） |
| `SEC_GITHUB_TOKEN` | 运维 | 读 Release 资产（`contents:read`）；配了才渲染 `[github]` 并在 sources 种子里开 `releases = true` |

渲染是按「密钥是否真的配了」条件化的：缺哪一段就不渲染哪一段，ctrl 照常启动
（只同步镜像、不做包），不会因为少一个密钥拒绝启动。**补完密钥后跑一次 `gops sys localize`**
（重渲染 `configs/`）再 `gops run start` 即生效。

## 接入 wist-cred（管理面凭据）

ctrl 是 wist-cred 的验证方（X）：cred 通过 mTLS 把授权摘要推到 `:3103`，ctrl 只存 sha256；
管理面认 `Authorization: Bearer wcr_…`，`read` 角色能认证但进不了管理面（403）。
开放面（`/open/v1/*`）认 `download` 角色，且凭据必须带 `resources.components`。

令牌有效期由 cred 签发时决定（`issue.max_ttl_seconds`）：模板默认**不**配置
`max_ttl_by_role`，避免在验证侧把 cred 签的长效令牌提前截断（配了则按 `issued_at + 上限`
截断，多角色取最小；改配置后需重新 localize 并重启 ctrl 才生效）。

**零信任**：两个面都是逐请求验凭据；绑定内网 IP / 防火墙只是纵深防御。唯一匿名路由是
`/livez`（只回 `{"status":"ok"}`），容器健康检查也用它（`/healthz` 现在要令牌）。

1. 在 cred 页面建认证系统（名字就是 audience）：**`wist-hub`**；
   收数地址填 `https://<本机>:${CREDENTIALS_HOST_PORT}/api/v1/internal/credentials`。
2. 在栈根跑接入命令：

   ```bash
   curl -fsSLk 'https://<cred>:4444/enroll/<券>/join.sh' \
     | bash -s -- --insecure --dir './identity/hub/cred' --roles admin,read,download
   ```

3. 再跑一次 `gops sys localize`（检测到 `identity/hub/cred/cred.toml` 后渲染 `[credentials]`
   与 `[open]`），然后 `gops run start`（或 `gops run stop && gops run start`）。

   > 接入命令同时下发 `trust-bundle-signing.pub` / `issuer-root.pub`（P-384）；这两个公钥在
   > 进程**启动期**加载。首次接入或重新接入后需重启一次 ctrl，之后 cred 会继续推送
   > trust bundle / issuer keyset（落盘 `data/ctrl/trust-bundle.json`），管理面支持
   > Ed25519 与 ECDSA P-384 双格式签名记录。
   > 安全资源（cred 推送的密文信封）同样在启动期装配：密文落盘 `data/ctrl/secrets.json`、
   > 订阅者私钥 `data/ctrl/secret.key`（自动生成 0600）；cred 心跳读 `/healthz` 的
   > `secret_public_key` 自动登记公钥。

4. 验收：带令牌请求 `https://localhost:19443/healthz` 的 `credentials.registered` 非 0
   （同时可看 `trust_bundle_revision` / `issuer_keys_generation` / `supported_signature_algorithms`）；
   用 `wcr_…`（admin）登 Web 应 200，用 `read` 角色应 403；
   开放面用 `download` 角色（带 `resources.components`）请求 `/open/v1/meta` 应 200。

## 门禁

```bash
./dev/lint.sh                                  # shellcheck（warning + 反引号）
bash dev/tests/env-example-drift.test.sh       # .env.example ↔ sys/merged_vars.yml ↔ vars.yml
docker compose --env-file .env.example -f sys/docker-compose.yml --project-directory . config >/dev/null
gops sys localize                              # 含脚本与模板渲染
```

## 发布

镜像只来自 CI：`wist-hub-ctrl` / `wist-hub-web` 各自推 `v*.*.*` tag 由流水线构建并推到
`ghcr.io/dayu-sec`；本栈只发**部署包**（`git archive`，不含现场态），现场用
`gops prj upgrade` 升级。升级前见 `sys-prj.yml` 的 `protect` / `contract` / `backup` 声明。

## 部署位置

香港主机（只出不进）：管理面只绑回环 / VPN；不出公网入站。见设计稿 §11.1。
