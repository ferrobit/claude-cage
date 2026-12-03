#!/usr/bin/env bash
#
# Provision the dedicated "codespace-flower" WSL distribution.
#
# Run as root by windows/codespace-flower.ps1 on every install or update:
#
#   wsl-setup.sh <user> <source dir> <Windows Codespace dir> [<mirror file>]
#
#   <user>                  Linux account to create (UID 1000, default user)
#   <source dir>            the project folder on the Windows drive (/mnt/c/...)
#   <Windows Codespace dir> folder in the Windows profile used as ~/Codespace
#   <mirror file>           sources ranked by codespace-flower.ps1, fastest first:
#                           APT_MIRRORS, DOCKER_REPOS, REGISTRY_MIRRORS
#
# The script is idempotent: a second run only updates what changed.
#
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "error: wsl-setup.sh must run as root" >&2
    exit 1
fi
if [ $# -lt 3 ] || [ $# -gt 4 ]; then
    echo "usage: wsl-setup.sh <user> <source dir> <Windows Codespace dir> [<mirror file>]" >&2
    exit 1
fi

FLOWER_USER="$1"
SOURCE_DIR="$2"
CODESPACE_DIR="$3"
MIRROR_FILE="${4:-}"
APT_MIRRORS=""
DOCKER_REPOS=""
REGISTRY_MIRRORS=""
DOCKER_OFFICIAL=https://download.docker.com/linux/ubuntu
DOCKER_KEY=/etc/apt/keyrings/docker.asc
# Docker's release signing key, as published on docs.docker.com.
DOCKER_KEY_FINGERPRINT=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
COMPOSE_MINIMUM=2.24.4
FLOWER_UID=1000
TARGET_DIR=/opt/codespace-flower
DOCKERD_HELPER=/usr/local/sbin/codespace-flower-dockerd
export DEBIAN_FRONTEND=noninteractive

case "$FLOWER_USER" in
    ''|*[!a-z0-9_-]*|[!a-z_]*)
        echo "error: invalid user name '$FLOWER_USER'" >&2
        exit 1
        ;;
esac
if [ -n "$MIRROR_FILE" ] && [ -f "$MIRROR_FILE" ]; then
    # shellcheck disable=SC1090
    . <(tr -d '\r' < "$MIRROR_FILE")
fi
if [ ! -f "$SOURCE_DIR/compose.yml" ]; then
    echo "error: $SOURCE_DIR does not contain compose.yml" >&2
    exit 1
fi

log() {
    printf '==> %s\n' "$*"
}

# Some WSL images ask for a user name on first interactive start.  This
# distribution is provisioned here, so that first-run dialog is disabled.
disable_first_run() {
    if [ -f /etc/wsl-distribution.conf ]; then
        sed -i '/^\[oobe\]/,/^\[/{/^command[[:space:]]*=/d}' /etc/wsl-distribution.conf
    fi
}

# The container image is built with the UID/GID of this user, so it must be
# 1000 like on a typical Linux desktop.  An existing account with UID 1000
# (for example "ubuntu") is renamed.
ensure_user() {
    local existing
    existing="$(getent passwd "$FLOWER_UID" | cut -d: -f1 || true)"
    if [ -n "$existing" ] && [ "$existing" != "$FLOWER_USER" ]; then
        log "renaming user $existing to $FLOWER_USER"
        usermod -l "$FLOWER_USER" -d "/home/$FLOWER_USER" -m "$existing"
        if getent group "$existing" >/dev/null; then
            groupmod -n "$FLOWER_USER" "$existing"
        fi
    elif [ -z "$existing" ]; then
        log "creating user $FLOWER_USER"
        if ! getent group "$FLOWER_UID" >/dev/null; then
            groupadd -g "$FLOWER_UID" "$FLOWER_USER"
        fi
        useradd -m -u "$FLOWER_UID" -g "$FLOWER_UID" -s /bin/bash "$FLOWER_USER"
    fi
    passwd -d "$FLOWER_USER" >/dev/null 2>&1 || true
}

# systemd starts dockerd at boot on WSL 0.67.6 and newer; older WSL ignores
# the key and the helper below starts dockerd instead.
write_wsl_conf() {
    cat > /etc/wsl.conf <<EOF
# Written by codespace-flower windows/wsl-setup.sh.
[boot]
systemd=true

[user]
default=$FLOWER_USER
EOF
}

# Package scripts must not try to start services here: systemd is not PID 1
# until the distribution restarts with the new wsl.conf.
block_service_start() {
    printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
    chmod 0755 /usr/sbin/policy-rc.d
    trap 'rm -f /usr/sbin/policy-rc.d' EXIT
}

# Point apt at one Ubuntu archive mirror.  The original configuration is
# kept once as *.codespace-flower-orig and is the base for every rewrite.
use_apt_mirror() {
    local mirror="${1%/}" file
    for file in /etc/apt/sources.list.d/ubuntu.sources /etc/apt/sources.list; do
        [ -f "$file" ] || continue
        [ -f "$file.codespace-flower-orig" ] || cp -p "$file" "$file.codespace-flower-orig"
        cp -p "$file.codespace-flower-orig" "$file"
        if [ -n "$mirror" ]; then
            sed -i -E "s#https?://(archive|security)\.ubuntu\.com/ubuntu/?#$mirror/#g" "$file"
        fi
    done
}

# Try the ranked mirrors until `apt-get update` succeeds; the official
# archive is the last resort.
update_apt() {
    local mirror
    for mirror in $APT_MIRRORS ""; do
        log "apt mirror: ${mirror:-default (archive.ubuntu.com)}"
        use_apt_mirror "$mirror"
        if apt-get update -q -o Acquire::Retries=2 -o Acquire::http::Timeout=20; then
            return 0
        fi
        echo "warning: apt-get update failed with ${mirror:-the default archive}" >&2
    done
    echo "error: apt-get update failed with every mirror" >&2
    exit 1
}

# Download Docker's signing key (official site first, then the mirror) and
# accept it only with the published fingerprint.
fetch_docker_key() {
    local repo="$1" url fingerprint
    install -m 0755 -d /etc/apt/keyrings
    for url in "$DOCKER_OFFICIAL/gpg" "$repo/gpg"; do
        if ! curl -fsSL --retry 2 --connect-timeout 10 -m 60 "$url" -o "$DOCKER_KEY.new"; then
            continue
        fi
        fingerprint="$(gpg --show-keys --with-colons "$DOCKER_KEY.new" 2>/dev/null |
            awk -F: '$1 == "fpr" { print $10 }' | tr -d '\n')"
        case "$fingerprint" in
            *"$DOCKER_KEY_FINGERPRINT"*)
                mv -f "$DOCKER_KEY.new" "$DOCKER_KEY"
                chmod a+r "$DOCKER_KEY"
                return 0
                ;;
        esac
        echo "warning: the Docker key from $url has an unexpected fingerprint" >&2
    done
    rm -f "$DOCKER_KEY.new"
    return 1
}

install_docker_from() {
    local repo="${1%/}" codename arch
    # shellcheck disable=SC1091
    codename="$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")"
    arch="$(dpkg --print-architecture)"
    log "installing Docker Engine from $repo"
    fetch_docker_key "$repo" || return 1
    printf 'deb [arch=%s signed-by=%s] %s %s stable\n' "$arch" "$DOCKER_KEY" "$repo" "$codename" \
        > /etc/apt/sources.list.d/docker.list
    if apt-get update -q -o Acquire::Retries=2 &&
        apt-get install -y -q -o Acquire::Retries=3 docker-ce docker-ce-cli containerd.io \
            docker-buildx-plugin docker-compose-plugin; then
        return 0
    fi
    rm -f /etc/apt/sources.list.d/docker.list
    return 1
}

compose_is_recent() {
    local version
    version="$(docker compose version --short 2>/dev/null | sed 's/^v//')"
    [ -n "$version" ] &&
        [ "$(printf '%s\n%s\n' "$COMPOSE_MINIMUM" "$version" | sort -V | head -n 1)" = "$COMPOSE_MINIMUM" ]
}

install_packages() {
    local repo
    block_service_start
    update_apt
    log "installing base packages"
    apt-get install -y -q -o Acquire::Retries=3 --no-install-recommends \
        ca-certificates curl gnupg iproute2 iptables procps socat sudo
    if command -v docker >/dev/null 2>&1 && compose_is_recent; then
        return 0
    fi
    for repo in $DOCKER_REPOS "$DOCKER_OFFICIAL"; do
        if install_docker_from "$repo" && compose_is_recent; then
            return 0
        fi
        echo "warning: Docker Engine could not be installed from $repo" >&2
    done
    # Last resort: Ubuntu's own packages, served by the apt mirror above.
    log "installing Docker Engine from the Ubuntu archive (docker.io)"
    apt-get install -y -q -o Acquire::Retries=3 docker.io docker-compose-v2
    apt-get install -y -q -o Acquire::Retries=3 docker-buildx ||
        echo "warning: docker-buildx is not available; the legacy builder is used" >&2
    if ! compose_is_recent; then
        echo "error: Docker Compose $COMPOSE_MINIMUM or newer is required" >&2
        exit 1
    fi
}

# Docker Hub mirrors for image pulls, fastest first.  Docker falls back to
# Docker Hub when none of them has an image.
configure_registry_mirrors() {
    local mirror list=""
    for mirror in $REGISTRY_MIRRORS; do
        list="${list:+$list, }\"${mirror%/}\""
    done
    mkdir -p /etc/docker
    printf '{\n  "registry-mirrors": [%s]\n}\n' "$list" > /etc/docker/daemon.json.new
    if cmp -s /etc/docker/daemon.json.new /etc/docker/daemon.json; then
        rm -f /etc/docker/daemon.json.new
        return 0
    fi
    mv -f /etc/docker/daemon.json.new /etc/docker/daemon.json
    log "Docker Hub mirrors: ${REGISTRY_MIRRORS:-none}"
    # A running daemon reads the file only at start.
    if [ "$(ps -p 1 -o comm= 2>/dev/null)" = systemd ]; then
        systemctl try-restart docker.service >/dev/null 2>&1 || true
    elif pgrep -x dockerd >/dev/null 2>&1; then
        pkill -x dockerd || true
    fi
}

# The WSL kernel from the old standalone package lacks some nf_tables
# features.  Fall back to the legacy iptables backend when nft does not work.
select_iptables() {
    if iptables-nft -L -n >/dev/null 2>&1; then
        return 0
    fi
    log "nf_tables is not usable, switching to iptables-legacy"
    update-alternatives --set iptables /usr/sbin/iptables-legacy
    update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy
}

install_dockerd_helper() {
    cat > "$DOCKERD_HELPER" <<'EOF'
#!/bin/sh
# Start the Docker daemon in the codespace-flower WSL distribution and wait until
# it answers.  Written by codespace-flower windows/wsl-setup.sh.
set -eu
if docker info >/dev/null 2>&1; then
    exit 0
fi
if [ "$(ps -p 1 -o comm= 2>/dev/null)" = systemd ]; then
    systemctl start docker.service
else
    mkdir -p /var/log
    if ! pgrep -x dockerd >/dev/null 2>&1; then
        setsid nohup dockerd >>/var/log/dockerd.log 2>&1 < /dev/null &
    fi
fi
attempt=0
while [ "$attempt" -lt 60 ]; do
    if docker info >/dev/null 2>&1; then
        exit 0
    fi
    attempt=$((attempt + 1))
    sleep 0.5
done
echo "codespace-flower-dockerd: dockerd did not start; see /var/log/dockerd.log" >&2
exit 1
EOF
    chmod 0755 "$DOCKERD_HELPER"
    printf '%s ALL=(root) NOPASSWD: %s\n' "$FLOWER_USER" "$DOCKERD_HELPER" \
        > /etc/sudoers.d/codespace-flower
    chmod 0440 /etc/sudoers.d/codespace-flower
    usermod -aG docker "$FLOWER_USER"
    if [ "$(ps -p 1 -o comm= 2>/dev/null)" = systemd ]; then
        systemctl enable docker.service containerd.service >/dev/null 2>&1 || true
    fi
}

# Copy the project onto the Linux file system: the build is much faster
# there, and line endings are normalised in case git on Windows converted
# them to CRLF (bash and the image entrypoint cannot run CRLF scripts).
sync_sources() {
    local file staging="$TARGET_DIR.new"
    log "copying the project to $TARGET_DIR"
    rm -rf "$staging"
    mkdir -p "$staging"
    cp -R "$SOURCE_DIR/." "$staging/"
    rm -rf "$staging/.git"
    rm -rf "$TARGET_DIR"
    mv "$staging" "$TARGET_DIR"
    find "$TARGET_DIR" -type f \( -name '*.sh' -o -name '*.yml' -o -name '*.yaml' \
        -o -name '*.dockerfile' -o -name '*.nft' -o -name '*.service' \
        -o -name '.env' -o -name '.dockerignore' \) -print0 |
        while IFS= read -r -d '' file; do
            sed -i 's/\r$//' "$file"
        done
    chown -R root:root "$TARGET_DIR"
    find "$TARGET_DIR" -type d -exec chmod 0755 {} +
    find "$TARGET_DIR" -type f -exec chmod 0644 {} +
    find "$TARGET_DIR" -type f -name '*.sh' -exec chmod 0755 {} +
}

# ~/Codespace inside WSL points to a folder in the Windows profile, so files
# handed to and from Claude Desktop are visible in Explorer.
link_codespace() {
    local home="/home/$FLOWER_USER"
    mkdir -p "$CODESPACE_DIR" 2>/dev/null || true
    if [ ! -d "$CODESPACE_DIR" ]; then
        echo "warning: $CODESPACE_DIR is not reachable; ~/Codespace stays local" >&2
        return 0
    fi
    if [ -L "$home/Codespace" ]; then
        ln -sfn "$CODESPACE_DIR" "$home/Codespace"
    elif [ -d "$home/Codespace" ]; then
        rmdir "$home/Codespace" 2>/dev/null ||
            echo "warning: $home/Codespace is not empty; it is not linked to Windows" >&2
    fi
    if [ ! -e "$home/Codespace" ]; then
        ln -s "$CODESPACE_DIR" "$home/Codespace"
    fi
    chown -h "$FLOWER_USER:$FLOWER_USER" "$home/Codespace" 2>/dev/null || true
    mkdir -p "$home/.config/codespace/home/Codespace" "$home/.config/codespace-flower"
    chown -R "$FLOWER_USER:$FLOWER_USER" "$home/.config"
}

disable_first_run
ensure_user
write_wsl_conf
install_packages
select_iptables
install_dockerd_helper
configure_registry_mirrors
sync_sources
link_codespace
log "WSL distribution is ready for $FLOWER_USER"
