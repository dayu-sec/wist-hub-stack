#!/usr/bin/env bash
# 外部公开证书模式回归：
#   WEB_TLS_CERT_FILE / WEB_TLS_KEY_FILE 配置后，init-web-tls.sh 只同步外部证书，
#   不生成 web CA / 自签叶；配置错误必须 fail-closed，不能回落到自签。
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="${ROOT}/sys/scripts/init-web-tls.sh"

if ! command -v openssl >/dev/null 2>&1; then
  echo "缺少 openssl，跳过外部证书测试" >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$*"; }
no() { fail=$((fail + 1)); printf '  FAIL %s\n' "$*" >&2; }

# 生成两套独立的测试证书（证书与私钥不匹配用例用第二把私钥）。
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes -sha384 -days 30 \
  -keyout "${TMP}/cert1.key" -out "${TMP}/cert1.crt" \
  -subj "/CN=hub.example.test" >/dev/null 2>&1
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes -sha384 -days 30 \
  -keyout "${TMP}/cert2.key" -out "${TMP}/cert2.crt" \
  -subj "/CN=hub.example.test" >/dev/null 2>&1

run_tls() {
  local out_dir="$1"
  shift
  WEB_TLS_CERT_FILE="$1" WEB_TLS_KEY_FILE="$2" \
    bash "${SCRIPT}" hub.example.test "${out_dir}" hub.example.test
}

echo "① 配置外部证书时同步证书与私钥，且不生成自签 CA"
out_dir="${TMP}/external"
if run_tls "${out_dir}" "${TMP}/cert1.crt" "${TMP}/cert1.key" >/dev/null 2>&1; then
  if cmp -s "${TMP}/cert1.crt" "${out_dir}/public/web-tls.crt.pem" \
    && cmp -s "${TMP}/cert1.key" "${out_dir}/private/web-tls.key.pem"; then
    ok "证书 / 私钥同步一致"
  else
    no "同步后的证书或私钥与源文件不一致"
  fi
  if [[ ! -e "${out_dir}/public/web-ca.crt.pem" && ! -e "${out_dir}/private/web-ca.key.pem" ]]; then
    ok "未生成 web CA / 自签证书"
  else
    no "外部证书模式下不应生成 web CA"
  fi
else
  no "外部证书模式应成功"
fi

echo "② 幂等：重复执行保持外部证书"
if run_tls "${out_dir}" "${TMP}/cert1.crt" "${TMP}/cert1.key" >/dev/null 2>&1 \
  && cmp -s "${TMP}/cert1.crt" "${out_dir}/public/web-tls.crt.pem"; then
  ok "重复执行保持外部证书"
else
  no "重复执行失败或证书被改写"
fi

echo "③ fail-closed：缺文件不回落到自签"
out_dir="${TMP}/missing"
if run_tls "${out_dir}" "${TMP}/missing.crt" "${TMP}/cert1.key" >/dev/null 2>&1; then
  no "缺少证书文件时应失败"
elif [[ ! -e "${out_dir}/public/web-tls.crt.pem" && ! -e "${out_dir}/public/web-ca.crt.pem" ]]; then
  ok "缺文件直接失败，未生成自签证书"
else
  no "缺文件失败后留下了证书文件"
fi

echo "④ fail-closed：证书与私钥不匹配应失败"
out_dir="${TMP}/mismatch"
if run_tls "${out_dir}" "${TMP}/cert1.crt" "${TMP}/cert2.key" >/dev/null 2>&1; then
  no "证书与私钥不匹配时应失败"
else
  ok "证书与私钥不匹配时失败"
fi

echo "⑤ fail-closed：只配置一项应失败"
out_dir="${TMP}/partial"
if WEB_TLS_CERT_FILE="${TMP}/cert1.crt" WEB_TLS_KEY_FILE="" \
  bash "${SCRIPT}" hub.example.test "${out_dir}" hub.example.test >/dev/null 2>&1; then
  no "只配置证书时应失败"
else
  ok "只配置一项时失败"
fi

echo
printf '通过 %d，失败 %d\n' "${pass}" "${fail}"
[[ ${fail} -eq 0 ]]
