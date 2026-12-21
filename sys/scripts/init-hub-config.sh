#!/usr/bin/env bash
# 备料 ctrl 配置的**渲染值**（`gx.tpl` 的输入）—— 由 `gx run localize` 调用。
#
# 用法：
#   sys/scripts/init-hub-config.sh
#
# 产出（幂等；内容不变就不碰 mtime，避免每次 localize 都触发容器重启）：
#   configs/ctrl/wist-hub-ctrl.value.json              ctrl 配置模板的渲染值
#   configs/ctrl/wist-hub-ctrl.d/sources.toml          源数据（**仅不存在时生成种子**）
#   configs/ctrl/wist-hub-ctrl.d/targets.toml          目标数据（**仅不存在时生成种子**）
#
# sources / targets 都是**现场数据**，不是渲染产物：升级 / 重新 localize 都不能覆盖它们。
# 首次 localize 生成种子，之后现场直接改那些文件。
#
# 值从哪来：**栈根 `.env`**（`gops sys localize` 生成，含 `values/<系统>/sys_value.yml`
# 的现场覆盖），显式环境变量优先（gops localize 会把合并后的值直接注入流程环境）。
#
# 这里**没有密钥**：模板里的 `${SEC_…}` 原样保留，由 ctrl 启动时从 `.wist/sec-value.yml`
# 展开。密钥不该出现在渲染值 / 渲染产物里 —— 那两份都会被备份、被 find、被人看。
#
# 条件开关（`targets_enabled` / `cos_enabled` / `releases_enabled` / `cred_enabled`）
# 只看“密钥 / 材料是否真的在”：缺哪一段就不生成/不渲染哪一段，服务照常启动。
# 这比让 `Config::load` 因为一个空占位符直接拒启要好 —— 现场能先看到 Web，再补密钥。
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
VALUE_FILE="${CONFIG_DIR}/wist-hub-ctrl.value.json"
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

# 组装对象根地址（host + bucket + prefix，**不带协议**；协议由 ctrl 固定走 https）：
# - base 为空：按 AWS S3 虚拟主机域名推导；
# - base 非空：自定义 S3 端点（MinIO 等）走 path-style：<host>/<bucket>/<prefix>；
#   若 base 的 host 已经以 <bucket>. 开头，视为虚拟主机地址，不再补 bucket。
object_root_url() {
  local base="$1" bucket="$2" region="$3" prefix="$4" domain bare root
  prefix="${prefix#/}"
  prefix="${prefix%/}"
  if [ -n "${base}" ]; then
    base="${base%/}"
    bare="${base#https://}"
    bare="${bare#http://}"
    case "${bare}" in
      "${bucket}."*) root="${bare}" ;;
      *) root="${bare}/${bucket}" ;;
    esac
  else
    domain="amazonaws.com"
    case "${region}" in cn-*) domain="amazonaws.com.cn" ;; esac
    root="${bucket}.s3.${region}.${domain}"
  fi
  if [ -n "${prefix}" ]; then printf '%s/%s' "${root}" "${prefix}"; else printf '%s' "${root}"; fi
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

mkdir -p "${CONFIG_DIR}" "${CONFIG_DIR}/wist-hub-ctrl.d"

# ── 取值 + 校验 ────────────────────────────────────────────────────────────
PG_DB="$(text_like WIST_HUB_PG_DB "$(need WIST_HUB_PG_DB)")"
PG_USER="$(text_like WIST_HUB_PG_USER "$(need WIST_HUB_PG_USER)")"
POLLER_ENABLED="$(bool_like WIST_HUB_POLLER_ENABLED "$(need WIST_HUB_POLLER_ENABLED)")"
POLLER_INTERVAL="$(port_like WIST_HUB_POLLER_INTERVAL_SECS "$(need WIST_HUB_POLLER_INTERVAL_SECS)")"
TAG_REGEX="$(text_like WIST_HUB_TAG_REGEX "$(need WIST_HUB_TAG_REGEX)")"
LATEST_ONLY="$(bool_like WIST_HUB_LATEST_ONLY "$(need WIST_HUB_LATEST_ONLY)")"

TCR_REGISTRY="$(text_like WIST_HUB_TCR_REGISTRY "$(need WIST_HUB_TCR_REGISTRY)")"
TCR_DOWNLOAD_REGISTRY="$(text_like WIST_HUB_TCR_DOWNLOAD_REGISTRY "${WIST_HUB_TCR_DOWNLOAD_REGISTRY:-}")"
TCR_NAMESPACE="$(text_like WIST_HUB_TCR_NAMESPACE "$(need WIST_HUB_TCR_NAMESPACE)")"
COS_REGION="$(text_like WIST_HUB_COS_REGION "$(need WIST_HUB_COS_REGION)")"
COS_BUCKET="$(text_like WIST_HUB_COS_BUCKET "$(need WIST_HUB_COS_BUCKET)")"
COS_PREFIX="$(text_like WIST_HUB_COS_PREFIX "$(need WIST_HUB_COS_PREFIX)")"
S3_ENDPOINT="$(text_like WIST_HUB_S3_ENDPOINT "${WIST_HUB_S3_ENDPOINT:-}")"
S3_DOWNLOAD_ENDPOINT="$(text_like WIST_HUB_S3_DOWNLOAD_ENDPOINT "${WIST_HUB_S3_DOWNLOAD_ENDPOINT:-}")"
S3_REGION="$(text_like WIST_HUB_S3_REGION "$(need WIST_HUB_S3_REGION)")"
S3_BUCKET="$(text_like WIST_HUB_S3_BUCKET "$(need WIST_HUB_S3_BUCKET)")"
S3_PREFIX="$(text_like WIST_HUB_S3_PREFIX "${WIST_HUB_S3_PREFIX:-}")"
# 开放面对外基址：可空；去掉末尾 `/`，让拼接的稳定链接不会出现 `//`。
OPEN_PUBLIC_BASE_URL="$(text_like OPEN_PUBLIC_BASE_URL "${OPEN_PUBLIC_BASE_URL:-}")"
OPEN_PUBLIC_BASE_URL="${OPEN_PUBLIC_BASE_URL%/}"

# ── 条件开关：只认“真的配了” ────────────────────────────────────────────
TARGETS_ENABLED=false
if sec_has SEC_TCR_USERNAME && sec_has SEC_TCR_PASSWORD; then
  TARGETS_ENABLED=true
else
  note "SEC_TCR_USERNAME / SEC_TCR_PASSWORD 未配：不生成 targets 数据（只同步镜像不推送）"
fi

COS_ENABLED=false
if [ "${TARGETS_ENABLED}" = true ] && sec_has SEC_TX_COS_SECRET_ID && sec_has SEC_TX_COS_SECRET_KEY; then
  COS_ENABLED=true
else
  note "SEC_TX_COS_SECRET_ID / SEC_TX_COS_SECRET_KEY 未配：不生成 target 的 binary_packages（COS）；可改用 S3"
fi

if [ "${TARGETS_ENABLED}" = true ] && [ "${COS_ENABLED}" != true ]; then
  if ! { sec_has SEC_S3_ACCESS_KEY_ID && sec_has SEC_S3_SECRET_ACCESS_KEY; }; then
    note "SEC_S3_ACCESS_KEY_ID / SEC_S3_SECRET_ACCESS_KEY 未配：targets 种子仍带 S3 占位，ctrl 启动前需补密钥"
  fi
fi

RELEASES_ENABLED=false
if [ "${COS_ENABLED}" = true ] && sec_has SEC_GITHUB_TOKEN; then
  RELEASES_ENABLED=true
elif sec_has SEC_GITHUB_TOKEN; then
  # 有 GitHub token 即可生成带 releases = true 的 sources 种子（地址/桶由现场 targets 数据维护）。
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
  note "    curl -fsSLk 'https://<cred>/enroll/<券>/join.sh' | bash -s -- --insecure --dir './identity/hub/cred' --roles admin,read,download"
fi

# 向 cred 暴露的信任证书：显式指定优先；未指定且使用自签 web CA 时用 web CA，
# 使用外部公开证书（Let's Encrypt）时默认不暴露。
CRED_TRUST_ANCHOR_FILE="$(text_like CREDENTIALS_TRUST_ANCHOR_FILE "${CREDENTIALS_TRUST_ANCHOR_FILE:-}")"
if [ "${CRED_ENABLED}" = true ] && [ -z "${CRED_TRUST_ANCHOR_FILE}" ] && [ -z "${WEB_TLS_CERT_FILE:-}" ]; then
  CRED_TRUST_ANCHOR_FILE="/certs/public/web-ca.crt.pem"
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
  "cred_trust_anchor_file": "${CRED_TRUST_ANCHOR_FILE}",
  "open_public_base_url": "${OPEN_PUBLIC_BASE_URL:-}",
  "tcr_registry": "${TCR_REGISTRY}",
  "tcr_download_registry": "${TCR_DOWNLOAD_REGISTRY}",
  "tcr_namespace": "${TCR_NAMESPACE}",
  "cos_region": "${COS_REGION}",
  "cos_bucket": "${COS_BUCKET}",
  "cos_prefix": "${COS_PREFIX}",
  "s3_endpoint": "${S3_ENDPOINT}",
  "s3_download_endpoint": "${S3_DOWNLOAD_ENDPOINT}",
  "s3_region": "${S3_REGION}",
  "s3_bucket": "${S3_BUCKET}",
  "s3_prefix": "${S3_PREFIX}"
}
EOF

if cmp -s "${TMP}" "${VALUE_FILE}"; then
  note "render values unchanged: ${VALUE_FILE}"
else
  mv "${TMP}" "${VALUE_FILE}"
  note "render values: ${VALUE_FILE}"
fi
# mv 之后 trap 找不到 TMP 也无害（rm -f）。

# ── 源数据文件：只做一次性种子，已存在绝不覆盖（升级不冲现场数据）────────────
SOURCES_FILE="${CONFIG_DIR}/wist-hub-ctrl.d/sources.toml"
if [ -f "${SOURCES_FILE}" ]; then
  note "sources data kept: ${SOURCES_FILE}（已存在，不覆盖）"
else
  SOURCES_TMP="$(mktemp "${CONFIG_DIR}/wist-hub-ctrl.d/.sources.XXXXXX")"
  emit_source() {
    printf '\n[[sources]]\ncomponent = "%s"\nregistry = "%s"\nrepository = "%s"\n' "$1" "$2" "$3"
    if [ "${RELEASES_ENABLED}" = true ]; then
      printf 'releases = true\n'
    fi
  }
  {
    cat <<'EOF'
# 源数据（**现场数据，升级 / localize 不覆盖**）。首次由 localize 生成种子；
# 之后直接改本文件维护组件清单 / releases 开关；Web「添加源」写同目录其他文件。
EOF
    emit_source "wist-field-api" "ghcr.io" "dayu-sec/wist-field-api"
    emit_source "wist-field-web" "ghcr.io" "dayu-sec/wist-field-web"
    emit_source "wist-field-agentd" "ghcr.io" "dayu-sec/wist-field-agentd"
    emit_source "warp-parse" "ghcr.io" "wp-labs/warp-parse"
    emit_source "wist-atlas" "ghcr.io" "dayu-sec/wist-atlas"
    emit_source "wist-cost" "ghcr.io" "dayu-sec/wist-cost"
    emit_source "wist-harvest" "ghcr.io" "dayu-sec/wist-harvest"
  } >"${SOURCES_TMP}"
  chmod 0644 "${SOURCES_TMP}"
  mv "${SOURCES_TMP}" "${SOURCES_FILE}"
  note "seeded sources data: ${SOURCES_FILE}（之后不再覆盖）"
fi

# ── 目标数据文件：只做一次性种子，已存在绝不覆盖（升级不冲现场数据）────────────
TARGETS_FILE="${CONFIG_DIR}/wist-hub-ctrl.d/targets.toml"
if [ -f "${TARGETS_FILE}" ]; then
  note "targets data kept: ${TARGETS_FILE}（已存在，不覆盖）"
elif [ "${TARGETS_ENABLED}" != true ]; then
  note "targets data not seeded: ${TARGETS_FILE}（SEC_TCR_USERNAME / SEC_TCR_PASSWORD 未配）"
  note "  → 配好密钥后重新 localize 会生成种子，或直接手写该文件"
else
  TARGETS_TMP="$(mktemp "${CONFIG_DIR}/wist-hub-ctrl.d/.targets.XXXXXX")"
  trap 'rm -f "${TMP}" "${TARGETS_TMP}"' EXIT
  cat >"${TARGETS_TMP}" <<EOF
# 目标数据（**现场数据，升级 / localize 不覆盖**）。首次由 localize 生成种子；
# 之后直接改本文件维护 target / 镜像地址 / 对象存储地址。
# 密钥保持 SEC_… 占位（注释里不要写花括号，否则 Config::load 会当未解析变量）。

[[targets]]
name = "txc-cn"

[targets.docker_images]
push_registry = "${TCR_REGISTRY}"
# 开放下载返回的镜像服务地址（空 = 与 push_registry 相同）。
down_registry = "${TCR_DOWNLOAD_REGISTRY}"
namespace = "${TCR_NAMESPACE}"
username = "\${SEC_TCR_USERNAME}"
password = "\${SEC_TCR_PASSWORD}"
EOF
  if [ "${COS_ENABLED}" = true ]; then
    COS_PREFIX_CLEAN="${COS_PREFIX#/}"
    COS_PREFIX_CLEAN="${COS_PREFIX_CLEAN%/}"
    COS_WRITE_URL="${COS_BUCKET}.cos.${COS_REGION}.myqcloud.com"
    if [ -n "${COS_PREFIX_CLEAN}" ]; then COS_WRITE_URL="${COS_WRITE_URL}/${COS_PREFIX_CLEAN}"; fi
    cat >>"${TARGETS_TMP}" <<EOF

# 二进制制品包的落点；腾讯的对象存储就是 COS。
# push_endpoint / down_endpoint 是对象根地址（含 bucket 与 prefix）；down_endpoint 空 = 同 push_endpoint。
[targets.binary_packages]
push_endpoint = "${COS_WRITE_URL}"
down_endpoint = ""
secret_id = "\${SEC_TX_COS_SECRET_ID}"
secret_key = "\${SEC_TX_COS_SECRET_KEY}"
EOF
  else
    S3_WRITE_URL="$(object_root_url "${S3_ENDPOINT}" "${S3_BUCKET}" "${S3_REGION}" "${S3_PREFIX}")"
    S3_READ_URL=""
    if [ -n "${S3_DOWNLOAD_ENDPOINT}" ]; then
      S3_READ_URL="$(object_root_url "${S3_DOWNLOAD_ENDPOINT}" "${S3_BUCKET}" "${S3_REGION}" "${S3_PREFIX}")"
    fi
    cat >>"${TARGETS_TMP}" <<EOF

# 二进制制品包的落点；S3 兼容存储。
# push_endpoint / down_endpoint 是对象根地址（含 bucket 与 prefix）；down_endpoint 空 = 同 push_endpoint。
# 现场覆盖 values/<系统>/sys_value.yml 的 WIST_HUB_S3_*；密钥在 .wist：
# SEC_S3_ACCESS_KEY_ID / SEC_S3_SECRET_ACCESS_KEY。
[targets.binary_packages]
push_endpoint = "${S3_WRITE_URL}"
down_endpoint = "${S3_READ_URL}"
secret_id = "\${SEC_S3_ACCESS_KEY_ID}"
secret_key = "\${SEC_S3_SECRET_ACCESS_KEY}"
EOF
  fi
  # 与其它渲染配置同权限（只含 SEC_ 占位，不含密钥）；覆盖层目录本身由 perms 维护。
  chmod 0644 "${TARGETS_TMP}"
  mv "${TARGETS_TMP}" "${TARGETS_FILE}"
  note "seeded targets data: ${TARGETS_FILE}（之后不再覆盖）"
fi
