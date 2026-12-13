#!/usr/bin/env bash
# 备料 ctrl 配置的**渲染值**（`gx.tpl` 的输入）—— 由 `gx run localize` 调用。
#
# 用法：
#   sys/scripts/init-hub-config.sh
#
# 产出（幂等；内容不变就不碰 mtime，避免每次 localize 都触发容器重启）：
#   configs/ctrl/warp-hub-ctrl.value.json   ctrl 配置模板的渲染值
#
# 值从哪来：**栈根 `.env`**（`gops sys localize` 生成，含 `values/<系统>/sys_value.yml`
# 的现场覆盖），显式环境变量优先（gops localize 会把合并后的值直接注入流程环境）。
#
# 这里**没有密钥**：模板里的 `${SEC_…}` 原样保留，由 ctrl 启动时从 `.wist/sec-value.yml`
# 展开。密钥不该出现在渲染值 / 渲染产物里 —— 那两份都会被备份、被 find、被人看。
#
# 条件开关（`targets_enabled` / `cos_enabled` / `releases_enabled` / `cred_enabled`）
# 只看“密钥 / 材料是否真的在”：缺哪一段就不渲染哪一段，服务照常启动。这比让
# `Config::load` 因为一个空占位符直接拒启要好 —— 现场能先看到 Web，再补密钥。
#
# 为什么必须是脚本而不是在 GXL 里 printf：
#   GXL 字符串字面量**不做转义还原**（`\"` 会原样留下反斜杠），而命令由 `/bin/sh -c`
#   执行、Debian/Ubuntu 的 /bin/sh 是 **dash**（printf 不认 `\"`）→ 反斜杠写进文件 →
#   非法 JSON → `gx.tpl` 报 `parse json data file`，localize 中断；macOS 上 sh 是 bash
#   （printf 吃掉反斜杠）所以看不出问题 —— 典型「本机好好的、上云就炸」。
set -euo pipefail

# `set -e` 的静默退出是排查黑洞：脚本半途死掉、stderr 空白。
trap 'echo "$0 失败：第 ${LINENO} 行（退出码 $?）" >&2' ERR

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

# 现场值：栈根 `.env`（显式环境变量优先）
# shellcheck source=lib/env-defaults.sh
. "${SCRIPT_DIR}/lib/env-defaults.sh"
load_env_defaults "${STACK_ROOT}"

CONFIG_DIR="${STACK_ROOT}/configs/ctrl"
VALUE_FILE="${CONFIG_DIR}/warp-hub-ctrl.value.json"
SEC_FILE="${STACK_ROOT}/.wist/sec-value.yml"
CRED_FILE="${STACK_ROOT}/identity/hub/cred/cred.toml"

note() { echo "  $*"; }
die() {
  echo "错误：$*" >&2
  exit 1
}

# 校验是**为了不写出「看着成了」的坏配置**：值来自环境变量，一个多打的分号就会让
# `docker compose up` 之后才在服务启动日志里炸（而那时 localize 早就报成功了）。
need() {
  local key="$1"
  local value="${!key:-}"
  [ -n "${value}" ] || die "${key} 为空：先跑 \`gops sys localize\`（它生成栈根 .env），或看 \`values/<系统>/sys_value.yml\`"
  printf '%s' "${value}"
}

# 标识符 / 端口 / 正则：只挡会破坏 JSON 的字符
text_like() {
  local key="$1" value="$2"
  case "${value}" in
    *'"'* | *\\*) die "${key} 含引号或反斜杠，无法安全写进渲染值：'${value}'" ;;
    *$'\n'*) die "${key} 含换行" ;;
  esac
  printf '%s' "${value}"
}

port_like() {
  local key="$1" value="$2"
  case "${value}" in
    '' | *[!0-9]*) die "${key} 不是整数：'${value}'" ;;
  esac
  printf '%s' "${value}"
}

bool_like() {
  local key="$1" value="$2"
  case "${value}" in
    true | TRUE | 1 | yes | on) printf 'true' ;;
    false | FALSE | 0 | no | off) printf 'false' ;;
    *) die "${key} 不是布尔值：'${value}'（只接受 true/false/1/0/yes/no/on/off）" ;;
  esac
}

# 密钥文件里某个键是否有非空值（键大小写不敏感，去外层引号）。
# 只认识 `KEY: value` 这种 YAML 简单标量 —— 与 sys-prj.yml 的约束一致。
sec_has() {
  local wanted="$1" line name value
  [ -f "${SEC_FILE}" ] || return 1
  while IFS= read -r line || [ -n "${line}" ]; do
    case "${line}" in '' | '#'*) continue ;; esac
    case "${line}" in *:*) ;; *) continue ;; esac
    name="${line%%:*}"
    value="${line#*:}"
    name="$(printf '%s' "${name}" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')"
    # 与 orion-sec 的 normalize_sec_key 同口径：缺前缀就补 SEC_。
    # 密钥文件里写 `tcr_username` 或 `SEC_TCR_USERNAME` 都算命中。
    case "${name}" in SEC_*) ;; *) name="SEC_${name}" ;; esac
    [ "${name}" = "${wanted}" ] || continue
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    value="${value%\"}"
    value="${value#\"}"
    value="${value%\'}"
    value="${value#\'}"
    [ -n "${value}" ] && return 0
  done <"${SEC_FILE}"
  return 1
}

mkdir -p "${CONFIG_DIR}" "${CONFIG_DIR}/warp-hub-ctrl.d"

# ── 取值 + 校验 ────────────────────────────────────────────────────────────
PG_DB="$(text_like WARP_HUB_PG_DB "$(need WARP_HUB_PG_DB)")"
PG_USER="$(text_like WARP_HUB_PG_USER "$(need WARP_HUB_PG_USER)")"
POLLER_ENABLED="$(bool_like WARP_HUB_POLLER_ENABLED "$(need WARP_HUB_POLLER_ENABLED)")"
POLLER_INTERVAL="$(port_like WARP_HUB_POLLER_INTERVAL_SECS "$(need WARP_HUB_POLLER_INTERVAL_SECS)")"
TAG_REGEX="$(text_like WARP_HUB_TAG_REGEX "$(need WARP_HUB_TAG_REGEX)")"
LATEST_ONLY="$(bool_like WARP_HUB_LATEST_ONLY "$(need WARP_HUB_LATEST_ONLY)")"

TCR_REGISTRY="$(text_like WARP_HUB_TCR_REGISTRY "$(need WARP_HUB_TCR_REGISTRY)")"
TCR_NAMESPACE="$(text_like WARP_HUB_TCR_NAMESPACE "$(need WARP_HUB_TCR_NAMESPACE)")"
COS_REGION="$(text_like WARP_HUB_COS_REGION "$(need WARP_HUB_COS_REGION)")"
COS_BUCKET="$(text_like WARP_HUB_COS_BUCKET "$(need WARP_HUB_COS_BUCKET)")"
COS_PREFIX="$(text_like WARP_HUB_COS_PREFIX "$(need WARP_HUB_COS_PREFIX)")"
# 开放面对外基址：可空；去掉末尾 `/`，让拼接的稳定链接不会出现 `//`。
OPEN_PUBLIC_BASE_URL="$(text_like OPEN_PUBLIC_BASE_URL "${OPEN_PUBLIC_BASE_URL:-}")"
OPEN_PUBLIC_BASE_URL="${OPEN_PUBLIC_BASE_URL%/}"

# ── 条件开关：只认“真的配了” ────────────────────────────────────────────
TARGETS_ENABLED=false
if sec_has SEC_TCR_USERNAME && sec_has SEC_TCR_PASSWORD; then
  TARGETS_ENABLED=true
else
  note "SEC_TCR_USERNAME / SEC_TCR_PASSWORD 未配：不渲染 [[targets]]（只同步镜像不推送）"
fi

COS_ENABLED=false
if [ "${TARGETS_ENABLED}" = true ] && sec_has SEC_TX_COS_SECRET_ID && sec_has SEC_TX_COS_SECRET_KEY; then
  COS_ENABLED=true
else
  note "SEC_TX_COS_SECRET_ID / SEC_TX_COS_SECRET_KEY 未配：不渲染 [targets.storage]（不同步 Release 包）"
fi

RELEASES_ENABLED=false
if [ "${COS_ENABLED}" = true ] && sec_has SEC_GITHUB_TOKEN; then
  RELEASES_ENABLED=true
else
  note "SEC_GITHUB_TOKEN 未配：不开启 Release 资产同步（未认证 GitHub API 只有 60 次/小时）"
fi

CRED_ENABLED=false
if [ -f "${CRED_FILE}" ]; then
  CRED_ENABLED=true
else
  note "没有 ${CRED_FILE}：不渲染 [credentials]，管理面只认 break-glass 口令"
  note "  → 跑接入命令后再 localize 一次即可切到 wcr_… 凭据："
  note "    curl -fsSLk 'https://<cred>/enroll/<券>/join.sh' | bash -s -- --dir './identity/hub/cred' --roles admin,read,download"
fi

# ── 写渲染值（内容一致就不落盘）────────────────────────────────────────────
TMP="$(mktemp "${CONFIG_DIR}/.value.XXXXXX")"
trap 'rm -f "${TMP}"' EXIT
cat >"${TMP}" <<EOF
{
  "pg_db": "${PG_DB}",
  "pg_user": "${PG_USER}",
  "poller_enabled": ${POLLER_ENABLED},
  "poller_interval_secs": ${POLLER_INTERVAL},
  "tag_regex": "${TAG_REGEX}",
  "latest_only": ${LATEST_ONLY},
  "targets_enabled": ${TARGETS_ENABLED},
  "cos_enabled": ${COS_ENABLED},
  "releases_enabled": ${RELEASES_ENABLED},
  "cred_enabled": ${CRED_ENABLED},
  "open_public_base_url": "${OPEN_PUBLIC_BASE_URL:-}",
  "tcr_registry": "${TCR_REGISTRY}",
  "tcr_namespace": "${TCR_NAMESPACE}",
  "cos_region": "${COS_REGION}",
  "cos_bucket": "${COS_BUCKET}",
  "cos_prefix": "${COS_PREFIX}"
}
EOF

if cmp -s "${TMP}" "${VALUE_FILE}"; then
  note "render values unchanged: ${VALUE_FILE}"
else
  mv "${TMP}" "${VALUE_FILE}"
  note "render values: ${VALUE_FILE}"
fi
# mv 之后 trap 找不到 TMP 也无害（rm -f）。
