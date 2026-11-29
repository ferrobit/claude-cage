#!/usr/bin/env bash
#
# Provision the dedicated "claude-cage" WSL distribution.
#
# Run as root by windows/claude-cage.ps1 on every install or update:
#
#   wsl-setup.sh <user> <source dir> <Windows Codespace dir>
#
#   <user>                  Linux account to create (UID 1000, default user)
#   <source dir>            the project folder on the Windows drive (/mnt/c/...)
#   <Windows Codespace dir> folder in the Windows profile used as ~/Codespace
#
# The script is idempotent: a second run only updates what changed.
#
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "error: wsl-setup.sh must run as root" >&2
    exit 1
fi
if [ $# -ne 3 ]; then
    echo "usage: wsl-setup.sh <user> <source dir> <Windows Codespace dir>" >&2
    exit 1
fi

CAGE_USER="$1"
SOURCE_DIR="$2"
CODESPACE_DIR="$3"
CAGE_UID=1000
TARGET_DIR=/opt/claude-cage
DOCKERD_HELPER=/usr/local/sbin/claude-cage-dockerd
export DEBIAN_FRONTEND=noninteractive

case "$CAGE_USER" in
    ''|*[!a-z0-9_-]*|[!a-z_]*)
        echo "error: invalid user name '$CAGE_USER'" >&2
        exit 1
        ;;
esac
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
    existing="$(getent passwd "$CAGE_UID" | cut -d: -f1 || true)"
    if [ -n "$existing" ] && [ "$existing" != "$CAGE_USER" ]; then
        log "renaming user $existing to $CAGE_USER"
        usermod -l "$CAGE_USER" -d "/home/$CAGE_USER" -m "$existing"
        if getent group "$existing" >/dev/null; then
            groupmod -n "$CAGE_USER" "$existing"
        fi
    elif [ -z "$existing" ]; then
        log "creating user $CAGE_USER"
        if ! getent group "$CAGE_UID" >/dev/null; then
            groupadd -g "$CAGE_UID" "$CAGE_USER"
        fi
        useradd -m -u "$CAGE_UID" -g "$CAGE_UID" -s /bin/bash "$CAGE_USER"
    fi
    passwd -d "$CAGE_USER" >/dev/null 2>&1 || true
}

# systemd starts dockerd at boot on WSL 0.67.6 and newer; older WSL ignores
# the key and the helper below starts dockerd instead.
write_wsl_conf() {
    cat > /etc/wsl.conf <<EOF
# Written by claude-cage windows/wsl-setup.sh.
[boot]
systemd=true

[user]
default=$CAGE_USER
EOF
}

# Package scripts must not try to start services here: systemd is not PID 1
# until the distribution restarts with the new wsl.conf.
block_service_start() {
    printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
    chmod 0755 /usr/sbin/policy-rc.d
    trap 'rm -f /usr/sbin/policy-rc.d' EXIT
}

install_packages() {
    local codename arch
    block_service_start
    log "installing base packages"
    apt-get update -q
    apt-get install -y -q --no-install-recommends \
        ca-certificates curl gnupg iproute2 iptables procps socat sudo
    if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
        log "installing Docker Engine from download.docker.com"
        # shellcheck disable=SC1091
        codename="$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")"
        arch="$(dpkg --print-architecture)"
        install -m 0755 -d /etc/apt/keyrings
        curl -fsSL --retry 5 https://download.docker.com/linux/ubuntu/gpg \
            -o /etc/apt/keyrings/docker.asc
        chmod a+r /etc/apt/keyrings/docker.asc
        printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] %s %s stable\n' \
            "$arch" https://download.docker.com/linux/ubuntu "$codename" \
            > /etc/apt/sources.list.d/docker.list
        apt-get update -q
        apt-get install -y -q docker-ce docker-ce-cli containerd.io \
            docker-buildx-plugin docker-compose-plugin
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
# Start the Docker daemon in the claude-cage WSL distribution and wait until
# it answers.  Written by claude-cage windows/wsl-setup.sh.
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
echo "claude-cage-dockerd: dockerd did not start; see /var/log/dockerd.log" >&2
exit 1
EOF
    chmod 0755 "$DOCKERD_HELPER"
    printf '%s ALL=(root) NOPASSWD: %s\n' "$CAGE_USER" "$DOCKERD_HELPER" \
        > /etc/sudoers.d/claude-cage
    chmod 0440 /etc/sudoers.d/claude-cage
    usermod -aG docker "$CAGE_USER"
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
    local home="/home/$CAGE_USER"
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
    chown -h "$CAGE_USER:$CAGE_USER" "$home/Codespace" 2>/dev/null || true
    mkdir -p "$home/.config/codespace/home/Codespace" "$home/.config/claude-cage"
    chown -R "$CAGE_USER:$CAGE_USER" "$home/.config"
}

disable_first_run
ensure_user
write_wsl_conf
install_packages
select_iptables
install_dockerd_helper
sync_sources
link_codespace
log "WSL distribution is ready for $CAGE_USER"
