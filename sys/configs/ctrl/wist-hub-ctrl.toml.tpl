# wist-hub-ctrl 配置**模板**（handlebars，由 `gops sys localize` 的 `gx run localize` 渲染）。
# src: `sys/configs/ctrl/wist-hub-ctrl.toml.tpl`
# dst: `configs/ctrl/wist-hub-ctrl.toml`（compose 挂到 /etc/wist-hub/wist-hub-ctrl.toml）
# 渲染值：`configs/ctrl/wist-hub-ctrl.value.json`（`sys/scripts/init-hub-config.sh` 生成）
#
# 两条规矩（与 wist-field-stack / wist-gateway-stack 同一套）：
#   · **部署值**（端口 / PG 库名 / 轮询口径 / 对外基址）写成占位符 ——
#     现场在 `values/<系统>/sys_value.yml` 覆盖，不要改这个文件；
#   · **现场数据**（`[[sources]]` / `[[targets]]`）不在本模板里：由 localize 首次生成
#     `configs/ctrl/wist-hub-ctrl.d/sources.toml`、`targets.toml` 种子，之后不再覆盖，
#     现场直接改那两个数据文件（升级不会冲掉）。
#   · **密钥**写 SEC_ 占位（形如 `SEC_XXX` 加 shell 变量语法）—— 不渲染、不落盘，
#     由 ctrl 启动时从 `.wist/sec-value.yml` 展开。
#     （注释里不要写带花括号的变量占位：`Config::load` 会扫全文件，注释也会被当成未解析变量。）
#
# 条件段（`releases_enabled` / `cred_enabled`）由 `init-hub-config.sh` 按
# “相关密钥是否真的配了 / cred.toml 是否存在”决定：缺省不渲染，服务照常起，
# 不会因为少一个密钥就拒绝启动。

[server]
listen_addr = "0.0.0.0:19300"
# break-glass 管理口令：init-stack.sh 幂等生成，写进 `.wist/sec-value.yml`（0640）。
# 日常入口应该走 `wist-cred` 签发的 `wcr_…`（配了 `[credentials]` 时）；命中这条会打 warn。
token = "${SEC_WIST_HUB_ADMIN_TOKEN}"

[ledger]
# 口令是 SEC_ 占位（不渲染）；库名 / 用户是部署值。
database_url = "postgres://{{pg_user}}:${SEC_WIST_HUB_PG_PASSWORD}@pg:5432/{{pg_db}}"

[poller]
# 只出不进：轮询源 registry 的 tags/list，不依赖 webhook。
enabled = {{poller_enabled}}
interval_secs = {{poller_interval_secs}}
tag_regex = "{{tag_regex}}"
latest_only = {{latest_only}}
max_per_round = 5
# `running` 超过这个秒数视为上次进程崩了留下的，按可重跑处理。
stale_running_secs = 3600

{{#if releases_enabled}}
# 读 GitHub Release 资产（包同步）。私有仓需要 contents:read；公开仓也要 token，
# 否则未认证 API 只有 60 次/小时，轮询会把它打满。
[github]
api = "https://api.github.com"
token = "${SEC_GITHUB_TOKEN}"
{{/if}}

{{#if cred_enabled}}
# 管理面访问凭据（wist-cred 的验证方 X）：材料由接入命令写到 identity/hub/cred/，
# 这里只写一句 file；`[verify]` 里的值不二次抄写（抄一遍就一定会漂）。
[credentials]
file = "/cred/cred.toml"
listen_addr = "0.0.0.0:3103"
# 摘要表落盘（只存 sha256）；trust-bundle.json 落在同目录（cred 推送的信任锚）。
store_path = "/var/lib/wist-hub/credentials.json"
required_roles = ["admin"]
# 角色 → 有效期上限（秒）：不配 = 完全采用 cred 签发的 expires_at（cred 的 issue.max_ttl_seconds 管）。
# 注意：配了会按 issued_at + 上限在验证侧截断，即使 cred 签得更长也会提前失效（多角色取最小）。
# 默认不在这里收紧；如确实要收紧某角色再显式写（例如 max_ttl_by_role = { admin = 2592000 }）。
{{#if cred_trust_anchor_file}}
# 向 cred 暴露的信任证书（cred 主动来拉取）：hosts 留空由 cred 回落为该认证系统登记的 host。
[[credentials.trust_anchors]]
file = "{{cred_trust_anchor_file}}"
{{/if}}
{{/if}}

# 开放面（站点 / 安装脚本）：与控制台分监听。
#
# **这一段始终渲染**：对外基址是部署事实，页面要能显示真实地址（而不是占位符）。
# 但 listener 只有在 `[credentials]` 存在时才启动——Token 只来自 wist-cred，
# 没有 cred 就没有可验证的令牌，端口绑上去也没有意义（`enabled=false`）。
[open]
listen_addr = "0.0.0.0:19301"
required_roles = ["download"]
allow_admin = true
# 对外 TLS 探活的额外信任锚：只信栈自己的 web CA（不是「接受任意证书」）。
probe_ca_file = "/certs/public/web-ca.crt.pem"
# 只写主机名也行（ctrl 运行时补 https://）；空 = 页面用占位符、TLS 探活 not_configured。
public_base_url = "{{open_public_base_url}}"

# ── 源 / 目标：不在本模板里 ──────────────────────────────────────────
# `[[sources]]` 与 `[[targets]]` 都是**现场数据**，由 localize 首次生成到：
#   configs/ctrl/wist-hub-ctrl.d/sources.toml
#   configs/ctrl/wist-hub-ctrl.d/targets.toml
# 之后**不再覆盖**：升级 / 重新 localize 都不会冲掉现场数据，直接改那两个文件即可。
# 该覆盖层会被 ctrl 的 `Config::load` 与主配置合并；Web「添加源」也会写同目录的
# `<component>.toml`（与 sources.toml 一并合并）。
