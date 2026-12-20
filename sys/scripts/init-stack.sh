#!/usr/bin/env bash
# 栈根运行态备料（幂等）—— 由 `gx run localize` 在渲染完 configs/ 之后调用；
# 也可以人工单跑（它自己读栈根 `.env`，显式环境变量优先）。
#
# 为什么用**栈根**而不是 `sys/`：`gops` 用栈根作为 compose 的 project directory，
# 所以 compose 里的 `./configs/...`、`./.wist` 解析到栈根。
#
# **configs/ 的渲染文件不在这里**：`sys/configs/*.tpl` 由 `gx run localize` 的
# `gx.tpl` 生成；`configs/ctrl/wist-hub-ctrl.d/{sources,targets}.toml` 是只首次生成
# 种子的现场数据文件（由 init-hub-config.sh 负责）。这里只管“不能渲染、只能备料”的东西：
# 目录 / 密钥文件 / cred 材料自检 / 前端 TLS 证书 / 权限。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

note() { echo "  $*"; }

# 现场值从栈根 `.env`（`gops sys localize` 生成）读进来；显式给出的环境变量优先。
# shellcheck source=lib/env-defaults.sh
. "${SCRIPT_DIR}/lib/env-defaults.sh"
load_env_defaults "${STACK_ROOT}"

# ctrl 镜像以 10001:10001 运行（compose 里也显式写了 user）。
CONTAINER_GID="${CONTAINER_GID:-10001}"

# 只读挂载的属组必须是**容器 gid**：Linux 的 bind 不改属主，属组是唯一共享通道。
align_ro_perms() {
  local path="$1" kind="$2"
  if chgrp "${CONTAINER_GID}" "${path}" 2>/dev/null; then
    if [ "${kind}" = "dir" ]; then chmod 2750 "${path}"; else chmod 0640 "${path}"; fi
    return 0
  fi
  # 属组改不了（部署账号不是 root、也不在容器 gid 组里）：
  # 文件仍保持 0640（`secrets.mode` 要求，不能退成 0644）；
  # 目录退到 0755 让容器能穿过（里面只有这一份密钥文件，目录名本身不是秘密）。
  if [ "${kind}" = "dir" ]; then chmod 0755 "${path}"; else chmod 0640 "${path}"; fi
  note "⚠ 无法把 ${path} 的属组改成 ${CONTAINER_GID}（需要 root 或属于该组）"
  note "  → 已保持 0640；Linux 上请以 root 执行 gops sys perms --apply，否则容器（uid 10001）读不到"
  return 1
}

# 1) 运行态目录（栈根）
mkdir -p \
  "${STACK_ROOT}/configs/ctrl" \
  "${STACK_ROOT}/configs/ctrl/wist-hub-ctrl.d" \
  "${STACK_ROOT}/configs/web" \
  "${STACK_ROOT}/configs/open" \
  "${STACK_ROOT}/.wist" \
  "${STACK_ROOT}/identity/web" \
  "${STACK_ROOT}/identity/hub/cred"

# 摘要表（`store_path`）：只存 sha256，验证侧私有状态。
# ctrl 以 uid 10001 运行；容器需要**可写**这个目录（撤销 / 新推送都要落盘）。
STORE_ABS="${WIST_HUB_STORE_DIR:-./data/ctrl}"
case "${STORE_ABS}" in
  /*) ;;
  *) STORE_ABS="${STACK_ROOT}/${STORE_ABS#./}" ;;
esac
mkdir -p "${STORE_ABS}"
chmod 0777 "${STORE_ABS}"
note "credential store: ${STORE_ABS}"

# 覆盖层（Web「添加源」写这里）：ctrl 以 10001 运行，必须可写。
# 先用 0777 保证能起；`gops sys perms --apply` 会按 compose 的 rw 挂载收紧到 2770 + 容器 gid。
chmod 0777 "${STACK_ROOT}/configs/ctrl/wist-hub-ctrl.d"

note "runtime dirs: ${STACK_ROOT}/configs, ${STACK_ROOT}/.wist, ${STACK_ROOT}/identity"

# 2) 密钥文件：`sys-prj.yml` 声明了 `secrets.file`，**缺文件 `gops run start` 直接拒启**。
SEC_FILE="${STACK_ROOT}/.wist/sec-value.yml"
if [ -f "${SEC_FILE}" ]; then
  align_ro_perms "${SEC_FILE}" file || true
else
  : >"${SEC_FILE}"
  align_ro_perms "${SEC_FILE}" file || true
  note "已创建 ${SEC_FILE}"
fi
align_ro_perms "${STACK_ROOT}/.wist" dir || true

# 部署生成的秘密：**不能有默认值**（默认值等于没有），也不该让人现编 —— 幂等生成。
# 只在键不存在时追加：升级 / 重建不会换掉已在用的口令。
#
# 生成器一律输出**纯 hex**：PG 口令要嵌进 `postgres://user:pass@…`，出现 `+ / =`
# 还得再做 URL 转义，hex 免掉这一层。
gen_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 16
    return 0
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$(date +%s)$$$1" | sha256sum | cut -c1-32
  else
    printf '%s' "$(date +%s)$$$1" | shasum -a 256 | cut -c1-32
  fi
}

# 返回 0 = 本次新生成。
ensure_secret() {
  local name existing
  name="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
  case "${name}" in SEC_*) ;; *) name="SEC_${name}" ;; esac
  # 已存在就跳过：带不带 SEC_ 前缀都算（orion-sec 两种写法等价）。
  for existing in "${name}" "${name#SEC_}"; do
    if grep -qi "^${existing}[[:space:]]*:" "${SEC_FILE}"; then
      return 1
    fi
  done
  printf '%s: %s\n' "${name}" "$(gen_secret "${name}")" >>"${SEC_FILE}"
  align_ro_perms "${SEC_FILE}" file || true
  return 0
}

# break-glass 管理口令：cred 不可用 / 轮换期的入口。
# 事件日志里命中它就会 warn（`source=break_glass`），所以不会被当成日常路径。
if ensure_secret SEC_WIST_HUB_ADMIN_TOKEN; then
  note "已生成 break-glass 管理口令 SEC_WIST_HUB_ADMIN_TOKEN（写入 .wist/sec-value.yml）"
  note "  → Web 登录页可先用它；配好 cred 之后日常应发 wcr_… 凭据"
fi

# PG 口令：**唯一一个需要 gops 注入到 compose** 的秘密（见 sys-prj.yml: secrets.expose.run）。
# `pg` 首次初始化时写进库；之后不再变 —— 要换口令得连库一起重置。
if ensure_secret SEC_WIST_HUB_PG_PASSWORD; then
  note "已生成账本库口令 SEC_WIST_HUB_PG_PASSWORD（写入 .wist/sec-value.yml）"
fi

# 3) cred 接入材料自检（材料由 join.sh 写入 identity/hub/cred/）。
#    没有材料是**正常状态**：渲染的配置里没有 `[credentials]`，管理面只认 break-glass。
CRED_DIR="${STACK_ROOT}/identity/hub/cred"
if [ -f "${CRED_DIR}/server.crt" ] && [ -f "${CRED_DIR}/server.key" ]; then
  note "cred materials: ${CRED_DIR}"
  note "  → 记得跑 gops sys perms --apply（容器以 uid 10001 读 server.key）"
  if [ -f "${CRED_DIR}/cred.toml" ]; then
    audience="$(sed -n 's/^audience[[:space:]]*=[[:space:]]*"\(.*\)"/\1/p' "${CRED_DIR}/cred.toml" | head -1)"
    if [ "${audience}" != "wist-hub" ]; then
      note "  ⚠ cred.toml 的 audience 是 \"${audience:-<空>}\"，不是 wist-hub —— 这份材料属于别的认证系统"
    fi
    if ! grep -q '"admin"' "${CRED_DIR}/cred.toml"; then
      note "  ⚠ cred.toml 的 [verify].roles 里没有 admin：签发出来的令牌一律 403"
    fi
  else
    note "  ⚠ 缺 cred.toml：ctrl 会拒启（[identity] / [verify] 都以它为准）"
  fi
  # trust bundle / issuer keyset 的验签公钥：注册时下发，进程**启动期**加载。
  if [ ! -f "${CRED_DIR}/issuer-root.pub" ]; then
    note "  ⚠ issuer-root.pub 缺失：cred 打开 include_issuer_keys_in_bundle 后，带 keyset 的 bundle 会被拒"
    note "    → 重新跑 cred 接入命令，或从 cred 导出 issuer-root.pub 到该目录"
  fi
  note "  → 首次注册 / 重新接入后重启一次 ctrl，让 trust-bundle-signing.pub / issuer-root.pub 生效"
else
  note "cred materials: 尚未接入（${CRED_DIR} 还没有 server.crt / server.key / client-ca.pem）"
  note "  → 现在只认 .wist 里的 break-glass 口令；接入后在 cred 页面登记"
  note "    收数地址 https://<本机>:${CREDENTIALS_HOST_PORT:-19303}/api/v1/internal/credentials 并跑 join.sh"
fi

# 4) 前端 TLS：唯一浏览器入口在 web 容器里终结，没有证书 nginx 起不来。
#    已有证书则幂等复用（CA 只建一次），并打印「该导哪份 CA」。
DOMAIN="${WEB_DOMAIN:-localhost}"
# 开放面入口共用同一张叶：把 OPEN_DOMAIN 作为额外 SAN，导入一次 web CA 两边都可信。
OPEN_SAN="${OPEN_DOMAIN:-}"
if [ -x "${STACK_ROOT}/sys/scripts/init-web-tls.sh" ]; then
  bash "${STACK_ROOT}/sys/scripts/init-web-tls.sh" "$DOMAIN" "${STACK_ROOT}/identity/web" "$OPEN_SAN" >/dev/null \
    || { echo "  ✗ 生成 web TLS 证书失败（缺 wist-pki？）" >&2; exit 1; }
  note "web TLS: ${STACK_ROOT}/identity/web（SAN: ${DOMAIN},localhost,127.0.0.1${OPEN_SAN:+,${OPEN_SAN}}）"
else
  note "⚠ 缺少 sys/scripts/init-web-tls.sh：web 容器会因缺证书起不来"
fi

# 5) 配置权限：配置里没有密钥（密钥是 `${SEC_…}` 占位 + `.wist/` 里的真值），整目录 0644。
#    不只 `*.toml`：`nginx.conf` 也是渲染产物，容器读者要能读。
#    **排除覆盖层目录**：那是运行期由容器（uid 10001）写的，部署账号无权 chmod，
#    而且它自己的权限由 `gops sys perms --apply` 按 rw 挂载维护。
find "${STACK_ROOT}/configs" -type f \
  ! -path "${STACK_ROOT}/configs/ctrl/wist-hub-ctrl.d/*" \
  -exec chmod 0644 {} +

note "done"
