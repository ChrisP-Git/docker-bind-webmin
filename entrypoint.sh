#!/bin/bash
set -e

# usage: file_env VAR [DEFAULT]
#    ie: file_env 'XYZ_DB_PASSWORD' 'example'
# (will allow for "$XYZ_DB_PASSWORD_FILE" to fill in the value of
#  "$XYZ_DB_PASSWORD" from a file, especially for Docker's secrets feature)
file_env() {
  local var="$1"
  local fileVar="${var}_FILE"
  local def="${2:-}"
  if [ "${!var:-}" ] && [ "${!fileVar:-}" ]; then
    echo >&2 "error: both $var and $fileVar are set (but are exclusive)"
    exit 1
  fi
  local val="$def"
  if [ "${!var:-}" ]; then
    val="${!var}"
  elif [ "${!fileVar:-}" ]; then
    val="$(< "${!fileVar}")"
  fi
  export "$var"="$val"
  unset "$fileVar"
}

file_env 'ROOT_PASSWORD'

WEBMIN_ENABLED=${WEBMIN_ENABLED:-true}
WEBMIN_INIT_SSL_ENABLED=${WEBMIN_INIT_SSL_ENABLED:-true}
WEBMIN_INIT_REDIRECT_PORT=${WEBMIN_INIT_REDIRECT_PORT:-10000}
WEBMIN_INIT_REFERERS=${WEBMIN_INIT_REFERERS:-NONE}
BIND_DOT_ENABLED=${BIND_DOT_ENABLED:-false}
BIND_DOH_ENABLED=${BIND_DOH_ENABLED:-false}

BIND_DATA_DIR=${DATA_DIR}/bind
WEBMIN_DATA_DIR=${DATA_DIR}/webmin

DEFAULTS_DIR=/usr/local/share/defaults

# Private keys that were baked into the image published on 2024-03-31. Anyone
# can extract them from it, so volumes that still hold them get new ones.
LEAKED_KEYS="
52a251de8c94f4bf7882fa212661f347835e650744497796cb53a44cb94a4eaf
7a5fb660fc359e03ffd16476adfb64682c17d9a919bb1849085216607d6909e7
"

# usage: needs_new_key FILE
needs_new_key() {
  [ -s "$1" ] || return 0
  local sum
  sum="$(sha256sum < "$1")"
  [[ "${LEAKED_KEYS}" == *"${sum%% *}"* ]]
}

# usage: set_conf FILE KEY VALUE
set_conf() {
  local file="$1" key="$2" value="$3" tmp
  tmp="$(mktemp)"
  grep -v "^${key}=" "${file}" > "${tmp}" || true
  printf '%s=%s\n' "${key}" "${value}" >> "${tmp}"
  # write in place to keep the owner and mode of the file
  cat "${tmp}" > "${file}"
  rm -f "${tmp}"
}

create_bind_data_dir() {
  mkdir -p "${BIND_DATA_DIR}"

  # populate default bind configuration if it does not exist
  if [ ! -d "${BIND_DATA_DIR}/etc" ]; then
    cp -a "${DEFAULTS_DIR}/bind" "${BIND_DATA_DIR}/etc"
  fi
  rm -rf /etc/bind
  ln -s "${BIND_DATA_DIR}/etc" /etc/bind

  mkdir -p "${BIND_DATA_DIR}/lib"
  rm -rf /var/lib/bind
  ln -s "${BIND_DATA_DIR}/lib" /var/lib/bind

  if needs_new_key /etc/bind/rndc.key; then
    echo "Generating a new rndc key..."
    rm -f /etc/bind/rndc.key
    rndc-confgen -a -c /etc/bind/rndc.key > /dev/null
  fi

  # TSIG and DNSSEC private keys live here: nothing for other users
  chown -R "${BIND_USER}:${BIND_USER}" "${BIND_DATA_DIR}"
  chmod -R u=rwX,g=rwX,o= "${BIND_DATA_DIR}"
}

# Certbot, used by the ACME module of Webmin, keeps its account, certificates
# and private keys here.
create_letsencrypt_dir() {
  mkdir -p "${DATA_DIR}/letsencrypt"
  chown root:root "${DATA_DIR}/letsencrypt"
  chmod 0700 "${DATA_DIR}/letsencrypt"
  rm -rf /etc/letsencrypt
  ln -s "${DATA_DIR}/letsencrypt" /etc/letsencrypt
}

# Volumes created by an older image hold the configuration of an older Webmin.
# Run the same upgrade as the Debian package does.
upgrade_webmin_config() {
  local installed
  installed="$(cat /usr/share/webmin/version)"
  if [ "$(cat /etc/webmin/version 2>/dev/null)" == "${installed}" ]; then
    return
  fi
  echo "Upgrading the Webmin configuration to ${installed}..."
  if ! (
    cd /usr/share/webmin
    export config_dir=/etc/webmin var_dir=/var/webmin perl=/usr/bin/perl
    export autoos=1 port=10000 login=root crypt=x ssl=1 atboot='' makeboot=''
    export nochown=1 autothird=1 noperlpath=1 nouninstall=1 nostart=1 nostop=1 nodepsmsg=1
    ./setup.sh
  ) > /var/webmin/setup.log 2>&1 < /dev/null; then
    echo >&2 "warning: the Webmin configuration upgrade failed:"
    tail -n 20 /var/webmin/setup.log >&2
  fi
}

create_webmin_data_dir() {
  mkdir -p "${WEBMIN_DATA_DIR}"

  # populate the default webmin configuration if it does not exist
  if [ ! -d "${WEBMIN_DATA_DIR}/etc" ]; then
    cp -a "${DEFAULTS_DIR}/webmin" "${WEBMIN_DATA_DIR}/etc"
  fi
  rm -rf /etc/webmin
  ln -s "${WEBMIN_DATA_DIR}/etc" /etc/webmin

  # state of the modules, such as the history of certificate requests
  if [ ! -L /var/webmin/modules ]; then
    if [ ! -d "${WEBMIN_DATA_DIR}/modules" ]; then
      cp -a /var/webmin/modules "${WEBMIN_DATA_DIR}/modules"
    fi
    rm -rf /var/webmin/modules
    ln -s "${WEBMIN_DATA_DIR}/modules" /var/webmin/modules
  fi

  upgrade_webmin_config

  if needs_new_key /etc/webmin/miniserv.pem; then
    echo "Generating a new Webmin TLS certificate..."
    local tmp
    tmp="$(mktemp -d)"
    openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 1825 \
      -subj "/CN=$(hostname)" -addext "subjectAltName=DNS:$(hostname),DNS:localhost" \
      -keyout "${tmp}/key" -out "${tmp}/cert" 2> /dev/null
    (umask 077; cat "${tmp}/cert" "${tmp}/key" > /etc/webmin/miniserv.pem)
    rm -rf "${tmp}"
  fi

  # list of modules cached by another version of the image
  rm -f /etc/webmin/module.infos.cache

  # only root runs Webmin; older images left its private key world-readable
  chown -R root:root "${WEBMIN_DATA_DIR}"
  chmod -R go= "${WEBMIN_DATA_DIR}"
}

configure_webmin() {
  local proto
  for proto in ssl2 ssl3 tls1 tls1_1; do
    set_conf /etc/webmin/miniserv.conf "no_${proto}" 1
  done

  # Remember when scheduled functions last ran: otherwise the delay before the
  # next certificate renewal starts again with each new container.
  set_conf /etc/webmin/miniserv.conf webmincron_last "${WEBMIN_DATA_DIR}/miniserv.lastcrons"

  # share the certificates with DoT and DoH, unless the user changed the command
  if ! grep -qs '^letsencrypt_after=' /etc/webmin/acme/config; then
    echo "letsencrypt_after=/usr/local/sbin/deploy-acme-cert" >> /etc/webmin/acme/config
  fi

  # named is the main process of the container and there is no service manager:
  # apply changes with rndc. Stopping named stops the container.
  set_conf /etc/webmin/bind8/config restart_cmd "rndc reload"
  set_conf /etc/webmin/bind8/config start_cmd ""
  set_conf /etc/webmin/bind8/config stop_cmd ""
}

set_root_passwd() {
  if [ -n "${ROOT_PASSWORD}" ]; then
    if [ "${ROOT_PASSWORD}" == "password" ]; then
      echo >&2 "warning: ROOT_PASSWORD is the old public default, please change it"
    fi
    printf 'root:%s\n' "${ROOT_PASSWORD}" | chpasswd
  elif [[ "$(getent shadow root | cut -d: -f2)" != '$'* ]]; then
    local generated
    generated="$(openssl rand -hex 16)"
    printf 'root:%s\n' "${generated}" | chpasswd
    echo "ROOT_PASSWORD is not set. Generated Webmin password for root: ${generated}"
  fi
}

create_pid_dir() {
  mkdir -p /run/named
  chown "root:${BIND_USER}" /run/named
  chmod 0775 /run/named
}

create_bind_cache_dir() {
  mkdir -p /var/cache/bind
  chown "root:${BIND_USER}" /var/cache/bind
  chmod 0775 /var/cache/bind
}

first_init() {
  if [ ! -f "${DATA_DIR}/.initialized" ]; then
    set_conf /etc/webmin/miniserv.conf redirect_port "${WEBMIN_INIT_REDIRECT_PORT}"
    if [ "${WEBMIN_INIT_SSL_ENABLED}" == "false" ]; then
      set_conf /etc/webmin/miniserv.conf ssl 0
    fi
    if [ "${WEBMIN_INIT_REFERERS}" != "NONE" ]; then
      set_conf /etc/webmin/config referers "${WEBMIN_INIT_REFERERS}"
    fi
    touch "${DATA_DIR}/.initialized"
  fi
}

# DNS over TLS (853/tcp) and DNS over HTTPS (443/tcp). The settings are kept in
# two generated files, included from the user's configuration the first time.
configure_encrypted_dns() {
  local options=/etc/bind/named.conf.encrypted-options
  local globals=/etc/bind/named.conf.encrypted
  local tls_dir=/etc/bind/tls
  local enabled=false file current family

  if [ "${BIND_DOT_ENABLED}" == "true" ] || [ "${BIND_DOH_ENABLED}" == "true" ]; then
    enabled=true
  fi
  # never enabled on this volume: leave the configuration alone
  if [ "${enabled}" == "false" ] && [ ! -e "${options}" ]; then
    return
  fi

  echo "// Generated at each start from BIND_DOT_ENABLED and BIND_DOH_ENABLED" \
    | tee "${options}" > "${globals}"

  if [ "${enabled}" == "true" ]; then
    if ! grep -rqsF "\"${options}\"" /etc/bind/ --include='named.conf*'; then
      file="$(grep -lE '^[[:space:]]*options([[:space:]]*\{|[[:space:]]*$)' \
        /etc/bind/named.conf.options /etc/bind/named.conf 2> /dev/null | head -n 1)" || true
      if [ -z "${file}" ]; then
        echo >&2 "error: no options block found in /etc/bind, DoT and DoH are not enabled"
        return
      fi
      OPTIONS_FILE="${options}" perl -0777 -pi -e \
        's/^([ \t]*options\s*\{)/$1\n\tinclude "$ENV{OPTIONS_FILE}";/m' "${file}"
      printf '\ninclude "%s";\n' "${globals}" >> /etc/bind/named.conf
    fi

    mkdir -p "${tls_dir}"
    deploy-acme-cert --no-reload
    if [ ! -s "${tls_dir}/fullchain.pem" ] || [ ! -s "${tls_dir}/privkey.pem" ]; then
      echo "Generating a self-signed certificate for DoT and DoH in ${tls_dir}..."
      openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 1825 \
        -subj "/CN=$(hostname)" -addext "subjectAltName=DNS:$(hostname)" \
        -keyout "${tls_dir}/privkey.pem" -out "${tls_dir}/fullchain.pem" 2> /dev/null
      touch "${tls_dir}/.managed"
    fi

    cat >> "${globals}" <<EOT
tls encrypted-dns {
  cert-file "${tls_dir}/fullchain.pem";
  key-file "${tls_dir}/privkey.pem";
  protocols { TLSv1.2; TLSv1.3; };
};
EOT

    # Any listen-on statement replaces the default one, which is port 53 on all
    # addresses: write it out unless the user has their own.
    current="$(named-checkconf -p 2> /dev/null)" || true
    for family in listen-on listen-on-v6; do
      if ! grep -qE "^[[:space:]]*${family} " <<< "${current}"; then
        echo "${family} port 53 { any; };" >> "${options}"
      fi
      if [ "${BIND_DOT_ENABLED}" == "true" ]; then
        echo "${family} port 853 tls encrypted-dns { any; };" >> "${options}"
      fi
      if [ "${BIND_DOH_ENABLED}" == "true" ]; then
        # "default" is the built-in HTTP endpoint, /dns-query
        echo "${family} port 443 tls encrypted-dns http default { any; };" >> "${options}"
      fi
    done
  fi

  chown -R "${BIND_USER}:${BIND_USER}" "${BIND_DATA_DIR}/etc"
  chmod -R u=rwX,g=rwX,o= "${BIND_DATA_DIR}/etc"
}

create_pid_dir
create_bind_data_dir
create_bind_cache_dir
create_letsencrypt_dir

# allow arguments to be passed to named
if [[ ${1:0:1} = '-' ]]; then
  EXTRA_ARGS="$*"
  set --
elif [[ ${1} == named || ${1} == "$(command -v named)" ]]; then
  EXTRA_ARGS="${*:2}"
  set --
fi

# default behaviour is to launch named
if [[ -z ${1} ]]; then
  if [ "${WEBMIN_ENABLED}" == "true" ]; then
    create_webmin_data_dir
    configure_webmin
    first_init
    set_root_passwd
    unset ROOT_PASSWORD
    echo "Starting webmin..."
    /etc/webmin/start
  fi

  configure_encrypted_dns

  if ! named-checkconf >&2; then
    echo >&2 "error: the BIND configuration is invalid, see the message above."
    echo >&2 "BIND 9.20 removed some options of 9.18: see 'Upgrading' in the README."
  fi

  echo "Starting named..."
  unset ROOT_PASSWORD
  exec "$(command -v named)" -u ${BIND_USER} -g ${EXTRA_ARGS}
else
  exec "$@"
fi
