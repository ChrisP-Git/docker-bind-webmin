# crispychrispe/bind9-webmin2

Based on Debian 13 (trixie), BIND 9.20 and the current Webmin release. Fork of [sameersbn/docker-bind](https://github.com/sameersbn/docker-bind).

- [Introduction](#introduction)
  - [Contributing](#contributing)
  - [Issues](#issues)
- [Getting started](#getting-started)
  - [Installation](#installation)
  - [Quickstart](#quickstart)
  - [Security](#security)
  - [DNS over TLS and DNS over HTTPS](#dns-over-tls-and-dns-over-https)
  - [Certificates with ACME](#certificates-with-acme)
  - [Webmin modules](#webmin-modules)
  - [Command-line arguments](#command-line-arguments)
  - [Persistence](#persistence)
- [Maintenance](#maintenance)
  - [Publishing](#publishing)
  - [Upgrading](#upgrading)
  - [Shell Access](#shell-access)

# Introduction

`Dockerfile` to create a [Docker](https://www.docker.com/) container image for [BIND](https://www.isc.org/downloads/bind/) DNS server bundled with the [Webmin](http://www.webmin.com/) interface.

BIND is open source software that implements the Domain Name System (DNS) protocols for the Internet. It is a reference implementation of those protocols, but it is also production-grade software, suitable for use in high-volume and high-reliability applications.

## Contributing

If you find this image useful here's how you can help:

- Send a pull request with your awesome features and bug fixes
- Help users resolve their [issues](../../issues?q=is%3Aopen+is%3Aissue).

## Issues

Before reporting your issue please try updating Docker to the latest version and check if it resolves the issue. Refer to the Docker [installation guide](https://docs.docker.com/installation) for instructions.

SELinux users should try disabling SELinux using the command `setenforce 0` to see if it resolves the issue.

If the above recommendations do not help then [report your issue](../../issues/new) along with the following information:

- Output of the `docker version` and `docker info` commands
- The `docker run` command or `docker-compose.yml` used to start the image. Mask out the sensitive bits.
- Please state if you are using [Boot2Docker](http://www.boot2docker.io), [VirtualBox](https://www.virtualbox.org), etc.

# Getting started

## Installation

The image is available on [Dockerhub](https://hub.docker.com/r/crispychrispe/bind9-webmin2) and is the recommended method of installation.

```bash
docker pull crispychrispe/bind9-webmin2:latest
```

Alternatively you can build the image yourself.

```bash
docker build --pull -t crispychrispe/bind9-webmin2 https://github.com/ChrisP-Git/docker-bind-webmin.git
```

## Quickstart

Start BIND using:

```bash
docker run --name bind -d --restart=always \
  --publish 53:53/tcp --publish 53:53/udp --publish 127.0.0.1:10000:10000/tcp \
  --volume /srv/docker/bind:/data \
  crispychrispe/bind9-webmin2:latest
```

*Alternatively, you can use the sample [docker-compose.yml](docker-compose.yml) file to start the container using [Docker Compose](https://docs.docker.com/compose/)*

When the container is started the [Webmin](http://www.webmin.com/) service is also started and is accessible from the web browser at https://localhost:10000. Login to Webmin with the username `root`. The password is, in this order:

- the value of `ROOT_PASSWORD`, or the content of the file named by `ROOT_PASSWORD_FILE` (for Docker secrets);
- otherwise a random password, generated for each new container and printed in its logs: `docker logs bind 2>&1 | grep 'Generated Webmin password'`.

The launch of Webmin can be disabled by adding `--env WEBMIN_ENABLED=false` to the `docker run` command. Note that the `ROOT_PASSWORD` parameter has no effect when the launch of Webmin is disabled.

Read the blog post [Deploying a DNS Server using Docker](http://www.damagehead.com/blog/2015/04/28/deploying-a-dns-server-using-docker/) for an example use case.

## Security

- Webmin is a root shell on the container. The [docker-compose.yml](docker-compose.yml) file publishes it on all the addresses of the host, so that it is reachable from your network at `https://<host address>:10000`. Do not forward this port from the Internet. The `docker run` examples publish it on `127.0.0.1` only: use `--publish 10000:10000/tcp` to open it to your network.
- The Webmin TLS certificate and the `rndc` key are generated on first start and kept in `/data`. To renew them, delete `/data/webmin/etc/miniserv.pem` or `/data/bind/etc/rndc.key` and restart the container.
- The [docker-compose.yml](docker-compose.yml) file drops the Linux capabilities that the image does not need and sets `no-new-privileges`.
- By default BIND answers recursive queries only for its own networks. Behind Docker's NAT, clients can appear to come from the Docker bridge, which is one of them. If port 53 is reachable from the Internet, set `allow-recursion` explicitly, or `recursion no;` for an authoritative-only server.
- Rebuild the image regularly (`make`) to pick up Debian, BIND and Webmin security updates.

## DNS over TLS and DNS over HTTPS

BIND can also answer encrypted queries. Both are disabled by default:

| Variable | Protocol | Port to publish |
|---|---|---|
| `BIND_DOT_ENABLED=true` | DNS over TLS | `853:853/tcp` |
| `BIND_DOH_ENABLED=true` | DNS over HTTPS, at `https://<name>/dns-query` | `443:443/tcp` |

Unencrypted DNS stays available on port 53. The same access rules, such as `allow-recursion`, apply to all protocols.

On first use a self-signed certificate is created in `/data/bind/etc/tls`. Most clients, such as Android's Private DNS and web browsers, refuse it. Get a valid one with the [ACME module](#certificates-with-acme), or replace it by hand: delete the `.managed` file, replace `fullchain.pem` and `privkey.pem`, and restart the container. A certificate installed by hand is never overwritten.

```bash
dig +tls @<host address> example.com
dig +https @<host address> example.com
```

The settings are written to `named.conf.encrypted` and `named.conf.encrypted-options` in `/data/bind/etc` at each start, so do not edit these two files. `named.conf` and the `options` block get an `include` line for them the first time.

## Certificates with ACME

The image includes Certbot, so Webmin can request certificates from Let's Encrypt or another ACME provider. One certificate serves Webmin, DNS over TLS and DNS over HTTPS.

1. In Webmin, open *Webmin > Webmin Configuration > SSL Encryption*, then the *SSL Provider* tab.
2. Enter all the names that clients use, for example `dns.example.com` and `webmin.example.com`.
3. Choose how the provider checks that you control these names:
   - *DNS validation using BIND*: the names must be in a master zone of this server, and the Internet must use this server for that zone. No other port is needed.
   - *Certbot built-in webserver*: the names must point to your public address, and port 80 must reach the container (`80:80/tcp`).
4. Set *Automatic renewal interval* to 1 month, then request the certificate. Without it the certificate is not renewed.

With Let's Encrypt the names must belong to a public domain. For names that only exist on your network, set the address of your own ACME server in *System > ACME Certificates*. That module also shows the renewals, the request history and the logs.

After each request or renewal, the command `/usr/local/sbin/deploy-acme-cert` gives the last certificate to BIND. It ignores certificates from the Let's Encrypt staging server. Webmin runs the renewals, so it must stay enabled. The account, certificates and keys are kept in `/data/letsencrypt`.

## Webmin modules

Only the Webmin modules that are useful in this container are kept: BIND DNS Server, ACME Certificates, Webmin configuration, users, servers index and action log, configuration backup, File Manager and terminals. A few others stay installed but hidden, because these modules use their code. To keep one more, add it to [prune-webmin-modules.sh](prune-webmin-modules.sh) and build the image.

## Command-line arguments

You can customize the launch command of BIND server by specifying arguments to `named` on the `docker run` command. For example the following command prints the help menu of `named` command:

```bash
docker run --name bind -it --rm \
  --publish 53:53/tcp --publish 53:53/udp --publish 127.0.0.1:10000:10000/tcp \
  --volume /srv/docker/bind:/data \
  crispychrispe/bind9-webmin2:latest -h
```

## Persistence

For the BIND to preserve its state across container shutdown and startup you should mount a volume at `/data`.

> *The [Quickstart](#quickstart) command already mounts a volume for persistence.*

SELinux users should update the security context of the host mountpoint so that it plays nicely with Docker:

```bash
mkdir -p /srv/docker/bind
chcon -Rt svirt_sandbox_file_t /srv/docker/bind
```

## Reverse Proxying

If you need to run Webmin behind a reverse-proxy such as Nginx, you can tweak the following environment variables:

* `WEBMIN_INIT_SSL_ENABLED`: If Webmin should be served via SSL or not. Defaults to `true`. 
   If you do the SSL termination at an earlier stage, set this to false.

* `WEBMIN_INIT_REDIRECT_PORT`: The port Webmin is served from. 
   Set this to your reverse proxy port, such as `443`. Defaults to `10000`.

* `WEBMIN_INIT_REFERERS`: Sets the allowed referrers to Webmin. 
   Set this to your domain name of the reverse proxy. Example: `mywebmin.example.com`. 
   Defaults to empty (no referrer).

# Maintenance

## Publishing

The [Docker image](.github/workflows/docker.yml) workflow builds and tests the image for amd64 (Intel, AMD) and arm64 (64-bit ARM, such as a Raspberry Pi with a 64-bit system) on each pull request. When `master` changes, or when the workflow is run by hand, it also publishes it to Docker Hub as `latest` and as `<date>-<commit>`. It needs a `DOCKERHUB_TOKEN` repository secret: a Docker Hub access token with read and write permissions.

## Upgrading

To upgrade to newer releases:

  1. Download the updated Docker image:

  ```bash
  docker pull crispychrispe/bind9-webmin2:latest
  ```

  2. Stop the currently running image:

  ```bash
  docker stop bind
  ```

  3. Remove the stopped container

  ```bash
  docker rm -v bind
  ```

  4. Start the updated image

  ```bash
  docker run --name bind -d \
    [OPTIONS] \
    crispychrispe/bind9-webmin2:latest
  ```

### From an image based on Debian 12 (BIND 9.18)

Back up `/data` first. On first start the container upgrades the Webmin configuration, and replaces the TLS and `rndc` keys if they are the ones that were published in the old image. Then check that:

- your configuration uses no option removed in [BIND 9.20](https://kb.isc.org/docs/bind-920-changes), such as `auto-dnssec` (use `dnssec-policy`). `named` does not start otherwise. You can test it beforehand:

  ```bash
  docker run --rm --volume /copy/of/srv/docker/bind:/data \
    crispychrispe/bind9-webmin2:latest named-checkconf -z
  ```

- `allow-transfer` is set if you have secondary servers: zone transfers are now refused by default.
- `ROOT_PASSWORD` is set if you relied on the default password `password`, which no longer exists.
- Webmin is published on an address you can reach if you use `docker run` (see [Security](#security)).

## Shell Access

For debugging and maintenance purposes you may want access the containers shell. If you are using Docker version `1.3.0` or higher you can access a running containers shell by starting `bash` using `docker exec`:

```bash
docker exec -it bind bash
```
