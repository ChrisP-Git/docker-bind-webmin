#!/bin/bash
# Gives named the last certificate obtained from the ACME module of Webmin.
# The module runs this after each request or renewal ("after" command), and the
# entrypoint runs it at startup with --no-reload.
set -e

TLS_DIR=/etc/bind/tls
LIVE_DIR=/etc/letsencrypt/live
# Present when the files in TLS_DIR were written by this image. Without it they
# are the user's own certificate, which must not be replaced.
MANAGED="${TLS_DIR}/.managed"

# DoT and DoH were never enabled
[ -d "${TLS_DIR}" ] || exit 0

if [ -e "${TLS_DIR}/fullchain.pem" ] && [ ! -e "${MANAGED}" ]; then
  echo "DoT and DoH keep the certificate installed by hand in ${TLS_DIR}"
  exit 0
fi

# Most recent certificate first, ignoring the ones of the test server
source_dir=
while read -r _ file; do
  if ! openssl x509 -in "${file}" -noout -issuer | grep -q '(STAGING)'; then
    source_dir="$(dirname "${file}")"
    break
  fi
done < <(stat -L -c '%Y %n' "${LIVE_DIR}"/*/fullchain.pem 2> /dev/null | sort -rn)

[ -n "${source_dir}" ] || exit 0
if cmp -s "${source_dir}/fullchain.pem" "${TLS_DIR}/fullchain.pem" \
  && cmp -s "${source_dir}/privkey.pem" "${TLS_DIR}/privkey.pem"; then
  exit 0
fi

for name in privkey fullchain; do
  install -o "${BIND_USER:-bind}" -g "${BIND_USER:-bind}" -m 0600 \
    "${source_dir}/${name}.pem" "${TLS_DIR}/${name}.pem.new"
done
mv "${TLS_DIR}/privkey.pem.new" "${TLS_DIR}/privkey.pem"
mv "${TLS_DIR}/fullchain.pem.new" "${TLS_DIR}/fullchain.pem"
touch "${MANAGED}"
echo "DoT and DoH now use the certificate of $(basename "${source_dir}")"

if [ "${1:-}" != "--no-reload" ]; then
  rndc reconfig
fi
