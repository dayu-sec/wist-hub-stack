#!/usr/bin/env bash
# 生成/复用**数据场前端**（field-web 容器）的 TLS 证书 —— **两级**：一张 web CA + 由它签的叶。
#
# 与证据 / 资产服务的证书**分开**：web 只拿自己这套，服务私钥不进 web 容器。
# web 容器把本目录挂到 /certs，nginx 在 443 上用它终止 TLS。
#
# 为什么要两级（而不是自签叶）：
#   自签叶（basicConstraints CA:FALSE）**不能**被当作 CA 信任 —— 浏览器只给"按站点例外"，
#   而例外是按证书绑定的，**证书一换就失效**（换域名 / 到期重签 / 重建 configs 都要重新放行）。
#   改成 CA + 叶后：把 **CA 导入一次**，之后凡是它签的叶浏览器自动接受，换叶零动作。
#
# 用法：
#   scripts/init-web-tls.sh <域名> [身份目录] [额外 SAN，逗号分隔]
#     scripts/init-web-tls.sh field.example.com
#     scripts/init-web-tls.sh localhost identity/web hub.dev.wist.lab
#
# 额外 SAN 用于同一张叶证书同时服务控制台与**开放面入口**（两个监听、两个域名，
# 但共用一套 web CA；浏览器/探活只需要导入一次 CA）。
#
# 生成（幂等）——身份目录下分公开/私密两半（公开进 contract、私密进 backup）：
#   <身份>/public/web-ca.crt.pem     # CA 证书（信任锚）：**只建一次，绝不重生成**
#   <身份>/public/web-tls.crt.pem    # 叶：由 CA 签；缺 / 与当前 CA 不对应 / SAN 缺域名 → 重签
#   <身份>/private/web-ca.key.pem    # CA 私钥（0600 务必备份）；<身份>/private/web-ca.crt.srl 序列号
#
# 浏览器免提示（这一步永远需要人做一次，脚本只把材料递到手上）：
#   把 `web-ca.crt.pem` 导入信任库。Firefox：设置 → 隐私与安全 → 证书 → 查看证书… →
#   证书颁发机构 → 导入 → 勾「信任此 CA 来标识网站」。
#   ⚠️ Firefox **默认不读** macOS 钥匙串：只把 CA 放进钥匙串（Chrome/Safari 会认）而不开
#      `security.enterprise_roots.enabled`，Firefox 照样报警。
#
# 可覆盖 env：
#   CERT_DAYS            叶有效期天数（默认 365）
#   CA_DAYS              CA 有效期天数（默认 3650）
#   WEB_CA_CRT/WEB_CA_KEY 复用**外部 CA**（两者都提供才生效；用于既有 CA 或 KMS/HSM 导出的 CA）
#   WEB_TLS_CERT_FILE / WEB_TLS_KEY_FILE 使用**外部公开证书**（如 Let's Encrypt 的 fullchain +
#     privkey）；两者都配置时只校验并同步到 identity/web，不生成 web CA / 自签叶。
#     配置了一项、文件缺失 / 不可解析 / 已过期 / 证书与私钥不匹配时直接失败（fail-closed）。
set -euo pipefail

# `set -e` 的静默退出是排查黑洞：脚本半途死掉、stderr 空白。
# 任何未被 if/&& 接住的失败都把行号打到 stderr。
# 为什么用 $0 / $? 而不用中间变量：`$(basename "$0")` 是**命令替换**，
# 在同一个字符串里先展开它会把 `$?` 冲成 0（已实测），行号与退出码就都错了。
trap 'echo "$0 失败：第 ${LINENO} 行（退出码 $?）" >&2' ERR


DOMAIN="${1:?用法: $0 <域名> [身份目录] [额外 SAN，逗号分隔]}"
OUT_DIR="${2:-identity/web}"
EXTRA_SANS="${3:-}"
CERT_DAYS="${CERT_DAYS:-365}"
CA_DAYS="${CA_DAYS:-3650}"

PUB="${OUT_DIR}/public"
PRIV="${OUT_DIR}/private"
mkdir -p "${PUB}" "${PRIV}"
CA_CRT="${PUB}/web-ca.crt.pem"
CA_KEY="${PRIV}/web-ca.key.pem"
CRT="${PUB}/web-tls.crt.pem"
KEY="${PRIV}/web-tls.key.pem"
SRL="${PRIV}/web-ca.crt.srl"

note() { echo "  $*"; }

if ! command -v openssl >/dev/null 2>&1; then
  echo "缺少 openssl，无法生成 TLS 证书" >&2
  exit 1
fi

# ⓪ 外部公开证书（Let's Encrypt 等）：显式配置时只用外部证书，不再自签。
EXTERNAL_CERT="${WEB_TLS_CERT_FILE:-}"
EXTERNAL_KEY="${WEB_TLS_KEY_FILE:-}"
if [[ -n "$EXTERNAL_CERT" || -n "$EXTERNAL_KEY" ]]; then
  if [[ -z "$EXTERNAL_CERT" || -z "$EXTERNAL_KEY" ]]; then
    echo "WEB_TLS_CERT_FILE 与 WEB_TLS_KEY_FILE 必须同时配置" >&2
    exit 1
  fi
  for file in "$EXTERNAL_CERT" "$EXTERNAL_KEY"; do
    if [[ ! -r "$file" ]]; then
      echo "外部 TLS 文件不存在或不可读：$file" >&2
      exit 1
    fi
  done
  if ! openssl x509 -in "$EXTERNAL_CERT" -noout >/dev/null 2>&1; then
    echo "外部 TLS 证书无法解析：$EXTERNAL_CERT" >&2
    exit 1
  fi
  if ! openssl pkey -in "$EXTERNAL_KEY" -noout >/dev/null 2>&1; then
    echo "外部 TLS 私钥无法解析：$EXTERNAL_KEY" >&2
    exit 1
  fi
  if ! openssl x509 -in "$EXTERNAL_CERT" -noout -checkend 0 >/dev/null 2>&1; then
    echo "外部 TLS 证书已过期：$EXTERNAL_CERT" >&2
    exit 1
  fi
  cert_pub="$(openssl x509 -in "$EXTERNAL_CERT" -noout -pubkey 2>/dev/null || true)"
  key_pub="$(openssl pkey -in "$EXTERNAL_KEY" -pubout 2>/dev/null || true)"
  if [[ -z "$cert_pub" || -z "$key_pub" || "$cert_pub" != "$key_pub" ]]; then
    echo "外部 TLS 证书与私钥不匹配：$EXTERNAL_CERT / $EXTERNAL_KEY" >&2
    exit 1
  fi
  cp -f "$EXTERNAL_CERT" "$CRT"
  cp -f "$EXTERNAL_KEY" "$KEY"
  chmod 0640 "$CRT" "$KEY"
  note "使用外部证书：$EXTERNAL_CERT"
  note "已同步到 ${CRT} / ${KEY}（不生成 web CA / 自签叶）"
  exit 0
fi

# SAN 读取/判定只在 scripts/lib/tls-san.sh 实现（兼容 macOS 自带 LibreSSL；与 stackcheck 同口径）。
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TLS_SAN_LIB="${SCRIPT_DIR}/lib/tls-san.sh"
if [[ ! -f "$TLS_SAN_LIB" ]]; then
  echo "缺少 ${TLS_SAN_LIB}（安装包不完整）" >&2
  exit 1
fi
# shellcheck source=lib/tls-san.sh
. "$TLS_SAN_LIB"

# ① web CA（信任锚；只建一次，绝不重生成 —— 重生成 = 换锚 = 每台浏览器都要重新导入）
if [[ -n "${WEB_CA_CRT:-}" && -n "${WEB_CA_KEY:-}" ]]; then
  # 导入外部 CA（nginx 固定引用 public/private 下的文件名，故复制而非外链）
  cp -f "$WEB_CA_CRT" "$CA_CRT"
  cp -f "$WEB_CA_KEY" "$CA_KEY"
  chmod 600 "$CA_KEY"
  note "已导入外部 web CA → ${CA_CRT}"
elif [[ -f "$CA_KEY" && -f "$CA_CRT" ]]; then
  note "复用已有 web CA：${CA_CRT}"
else
  openssl req -x509 -newkey rsa:4096 -nodes -sha256 \
    -keyout "$CA_KEY" -out "$CA_CRT" -days "$CA_DAYS" \
    -subj "/CN=Wist Hub Web CA" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1
  chmod 600 "$CA_KEY"
  note "已建 web CA（信任锚，私钥务必备份）：${CA_CRT}"
fi

# SAN 串：主域名 + localhost + 127.0.0.1 + 额外域名（开放面入口）
SAN_ENTRIES="DNS:${DOMAIN},DNS:localhost,IP:127.0.0.1"
SAN_NAMES="${DOMAIN} localhost"
if [[ -n "$EXTRA_SANS" ]]; then
  IFS=',' read -r -a extra_list <<< "$EXTRA_SANS"
  for item in "${extra_list[@]}"; do
    item="${item//[[:space:]]/}"
    [[ -n "$item" ]] || continue
    SAN_ENTRIES="${SAN_ENTRIES},DNS:${item}"
    SAN_NAMES="${SAN_NAMES} ${item}"
  done
fi

# ② 叶证书（由 CA 签发；缺 / 与当前 CA 不对应 / SAN 缺域名 → 重签）
#    SAN 固定带上 localhost 与 127.0.0.1：`https://localhost:8443` 是现场最常用的入口。
leaf_ok=0
if [[ -f "$CRT" && -f "$KEY" ]] \
  && openssl verify -CAfile "$CA_CRT" "$CRT" >/dev/null 2>&1; then
  # SAN 是否覆盖域名：判定在 scripts/lib/tls-san.sh（精确相等 / `*.a.b` 只覆盖一层）。
  # 这里以前是 `openssl x509 -ext ... | grep -q "DNS:${DOMAIN}"`，两个毛病：
  #   1. LibreSSL（macOS 自带，升级流程用的就是它）不认 `-ext` → 永远判「不覆盖」→ 每轮重签；
  #   2. 子串匹配：SAN 为 `x.${DOMAIN}.evil.net` 也算命。
  # 读不出 SAN（rc=2）告警并重签（幂等），不静默放过也不静默退出。
  san_rc=0
  for name in $SAN_NAMES; do
    wist_san_covers_domain "$CRT" "$name" || { san_rc=$?; break; }
  done
  case "$san_rc" in
    0) leaf_ok=1 ;;
    2) echo "  [WARN] 读不出叶证书 SAN（openssl: $(wist_openssl_desc)），按「缺域名」重签：${CRT}" >&2 ;;
  esac
fi
if [[ "$leaf_ok" == 1 ]]; then
  note "叶证书已由当前 CA 签发且含域名 ${SAN_NAMES}，跳过：${CRT}"
else
  if [[ -f "$CRT" ]]; then
    note "已有叶证书与当前 CA 不对应或缺域名（${SAN_NAMES}），重签"
  fi
  if [[ ! -f "$KEY" ]]; then
    openssl genrsa -out "$KEY" 2048 >/dev/null 2>&1
    chmod 600 "$KEY"
  fi
  ext="${PRIV}/.leaf.ext"
  csr="${PRIV}/.leaf.csr"
  cat >"$ext" <<EOF
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=${SAN_ENTRIES}
EOF
  openssl req -new -key "$KEY" -out "$csr" -subj "/CN=${DOMAIN}" >/dev/null 2>&1
  openssl x509 -req -in "$csr" -CA "$CA_CRT" -CAkey "$CA_KEY" \
    -CAserial "$SRL" -CAcreateserial \
    -out "$CRT" -days "$CERT_DAYS" -sha256 -extfile "$ext" >/dev/null 2>&1
  rm -f "$csr" "$ext"
  note "已用 web CA 签发叶证书：${CRT}（SAN: ${SAN_NAMES}）"
fi

# ③ 把"要让浏览器免提示该导哪一份"递到手上（每轮都打：没导过的机器就是靠这几行做的）
# 指纹读不出也不能让整轮 localize 静默失败（升级流程靠退出码判定）。
fp=""
if ! fp="$(openssl x509 -in "$CA_CRT" -noout -fingerprint -sha256 2>/dev/null | sed 's/.*=//')"; then
  fp="<读不出：$(wist_openssl_desc)>"
fi
echo
echo "浏览器免提示：导入这份 CA（只需一次，之后换叶零动作） ——"
echo "  ${CA_CRT}"
echo "  sha256 ${fp}"
echo "  Firefox：设置 → 隐私与安全 → 证书 → 查看证书… → 证书颁发机构 → 导入，勾「信任此 CA 来标识网站」"
