#!/bin/bash
# Runs once, when the image is built: removes the Webmin modules that have no
# use in this container. To keep one more module, add its directory name, as
# seen in the address of its pages, to KEEP and rebuild the image.
set -euo pipefail

WEBMIN_DIR=/usr/share/webmin
CONFIG_DIR=/etc/webmin

KEEP="
acl
acme
backup-config
bind8
change-user
filemin
servers
shell
webmin
webmincron
webminlog
xterm
"

# Not shown in the menu, but the modules above need their code: for example,
# bind8 needs servers, which needs mailboxes ("Read User Mail").
HIDE="
cron
init
inittab
mailboxes
mount
net
proc
software
system-status
useradmin
"

for name in ${KEEP} ${HIDE}; do
  if [ ! -f "${WEBMIN_DIR}/${name}/module.info" ]; then
    echo >&2 "error: Webmin has no module named ${name}"
    exit 1
  fi
done

for info in "${WEBMIN_DIR}"/*/module.info; do
  name="$(basename "$(dirname "${info}")")"
  if grep -qx "${name}" <<< "${HIDE}"; then
    grep -q '^hidden=1' "${info}" || echo 'hidden=1' >> "${info}"
  elif ! grep -qx "${name}" <<< "${KEEP}"; then
    rm -rf "${WEBMIN_DIR:?}/${name}" "${CONFIG_DIR:?}/${name}" "/var/webmin/modules/${name}"
  fi
done
rm -f "${CONFIG_DIR}/module.infos.cache"
