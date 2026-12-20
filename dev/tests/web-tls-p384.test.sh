#!/usr/bin/env bash
# web TLS（`sys/scripts/init-web-tls.sh`）回归：P-384、两级 CA、SAN（含开放面额外域名）、幂等。
#
#   ./dev/tests/web-tls-p384.test.sh
#
# 为什么钉：证书/私钥生成已固化在 `wist-pki` CLI（新生成一律 P-384）；
# 并且前端 CA 一旦重建，所有浏览器都要重新导入 —— 必须「CA 只建一次、叶按需重签」。
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_REAL="$(cd "${HERE}/../.." && pwd)"

# 开发态/CI：优先用已构建的 wist-pki CLI；没有则让脚本走 cargo 回落。
_WIST_PKI_REAL="${STACK_REAL}/../../wist/wist-pki"
if [[ -x "${_WIST_PKI_REAL}/target/debug/wist-pki" ]]; then
  export WIST_PKI_BIN="${_WIST_PKI_REAL}/target/debug/wist-pki"
elif [[ -x "${_WIST_PKI_REAL}/target/release/wist-pki" ]]; then
  export WIST_PKI_BIN="${_WIST_PKI_REAL}/target/release/wist-pki"
elif [[ -f "${_WIST_PKI_REAL}/Cargo.toml" ]]; then
  export WIST_PKI_MANIFEST="${_WIST_PKI_REAL}/Cargo.toml"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*" >&2; }

IDENT="${TMP}/web"
DOMAIN="hub.example.test"
OPEN_DOMAIN="open.example.test"

out="$(bash "${STACK_REAL}/sys/scripts/init-web-tls.sh" "${DOMAIN}" "${IDENT}" "${OPEN_DOMAIN}" 2>&1)" || {
  no "首次生成失败：${out}"
  printf '%s\n' "${out}" >&2
}
CA_CRT="${IDENT}/public/web-ca.crt.pem"
CA_KEY="${IDENT}/private/web-ca.key.pem"
CRT="${IDENT}/public/web-tls.crt.pem"
KEY="${IDENT}/private/web-tls.key.pem"

for f in "${CA_CRT}" "${CA_KEY}" "${CRT}" "${KEY}"; do
  if [[ -f "${f}" ]]; then ok "已生成 $(basename "${f}")"; else no "缺少 ${f}"; fi
done

if [[ -f "${CA_KEY}" ]]; then
  if openssl pkey -in "${CA_KEY}" -text -noout 2>/dev/null | grep -q "Private-Key: (384 bit)"; then
    ok "CA 私钥是 P-384"
  else
    no "CA 私钥不是 P-384"
  fi
fi
if [[ -f "${KEY}" ]]; then
  if openssl pkey -in "${KEY}" -text -noout 2>/dev/null | grep -q "Private-Key: (384 bit)"; then
    ok "叶私钥是 P-384"
  else
    no "叶私钥不是 P-384"
  fi
fi
if [[ -f "${CRT}" && -f "${CA_CRT}" ]]; then
  if openssl verify -CAfile "${CA_CRT}" "${CRT}" >/dev/null 2>&1; then
    ok "叶证书由当前 web CA 签发"
  else
    no "叶证书链校验失败"
  fi
  san="$(openssl x509 -in "${CRT}" -noout -text 2>/dev/null | sed -n '/Subject Alternative Name/,+1p')"
  if grep -q "DNS:${DOMAIN}" <<<"${san}" \
    && grep -q "DNS:localhost" <<<"${san}" \
    && grep -q "IP Address:127.0.0.1" <<<"${san}" \
    && grep -q "DNS:${OPEN_DOMAIN}" <<<"${san}"; then
    ok "叶证书 SAN 含域名 / localhost / 127.0.0.1 / 开放面域名"
  else
    no "叶证书 SAN 不完整：${san}"
  fi
fi

# 幂等：第二次运行 CA 与叶证书都不应变化。
hash_before="$(shasum -a 256 "${CA_CRT}" "${CA_KEY}" "${CRT}" "${KEY}" 2>/dev/null || true)"
out2="$(bash "${STACK_REAL}/sys/scripts/init-web-tls.sh" "${DOMAIN}" "${IDENT}" "${OPEN_DOMAIN}" 2>&1)" || {
  no "第二次运行失败：${out2}"
}
hash_after="$(shasum -a 256 "${CA_CRT}" "${CA_KEY}" "${CRT}" "${KEY}" 2>/dev/null || true)"
if [[ "${hash_before}" == "${hash_after}" ]]; then
  ok "重复运行不改动证书与私钥"
else
  no "重复运行改动了证书或私钥"
fi

# 换域名：CA 保持不变，只重签叶证书（且新 SAN 覆盖新域名）。
hash_ca_before="$(shasum -a 256 "${CA_CRT}" "${CA_KEY}" 2>/dev/null || true)"
hash_leaf_before="$(shasum -a 256 "${CRT}" 2>/dev/null || true)"
NEW_DOMAIN="other.example.test"
bash "${STACK_REAL}/sys/scripts/init-web-tls.sh" "${NEW_DOMAIN}" "${IDENT}" >/dev/null 2>&1 || {
  no "换域名重签失败"
}
hash_ca_after="$(shasum -a 256 "${CA_CRT}" "${CA_KEY}" 2>/dev/null || true)"
hash_leaf_after="$(shasum -a 256 "${CRT}" 2>/dev/null || true)"
if [[ "${hash_ca_before}" == "${hash_ca_after}" ]]; then
  ok "换域名不重建 CA"
else
  no "换域名时重建了 CA"
fi
if [[ "${hash_leaf_before}" != "${hash_leaf_after}" ]]; then
  ok "换域名重签了叶证书"
else
  no "换域名后叶证书没有更新"
fi
if openssl x509 -in "${CRT}" -noout -text 2>/dev/null | grep -q "DNS:${NEW_DOMAIN}"; then
  ok "新叶证书 SAN 含新域名"
else
  no "新叶证书 SAN 缺新域名"
fi

echo
printf '通过 %d，失败 %d\n' "${pass}" "${fail}"
[[ ${fail} -eq 0 ]]
