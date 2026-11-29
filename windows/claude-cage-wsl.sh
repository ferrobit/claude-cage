#!/usr/bin/env bash
#
# WSL-side entry point of claude-cage on Windows.
#
# Runs as the default user of the dedicated "claude-cage" WSL distribution.
# It starts the Docker daemon when needed, prepares the display, audio and
# proxy settings that compose.yml expects on a Linux desktop, and then hands
# every argument over to claude-cage.sh, applying windows/compose.wsl.yml on
# top of compose.yml.
#
# Extra command (used by windows/claude-cage.ps1):
#   export-icons <dir>   copy the application icons out of the image to <dir>
#
# Local settings are read from ~/.config/claude-cage/wsl.env, for example:
#   CLAUDE_CAGE_PROXY_HOST=192.168.1.10   # where the SOCKS5 proxy listens
#   HOST_PROXY_PORT=1080                  # its port (default 7800)
#
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CAGE_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CAGE_SCRIPT="$CAGE_DIR/claude-cage.sh"
SETTINGS_FILE="$HOME/.config/claude-cage/wsl.env"
STATE_DIR="$HOME/.cache/claude-cage"
X_SERVER_PORT=6000

if [ -f "$SETTINGS_FILE" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$SETTINGS_FILE"
    set +a
fi

# The Docker daemon is started through a single root helper that sudo allows
# without a password (see windows/wsl-setup.sh).  With systemd it only checks
# the service; without systemd (older WSL) it starts dockerd itself.
ensure_docker() {
    if docker info >/dev/null 2>&1; then
        return 0
    fi
    if ! sudo -n /usr/local/sbin/claude-cage-dockerd; then
        echo "error: cannot start the Docker daemon in WSL" >&2
        exit 1
    fi
}

# The IP address of Windows as seen from the WSL VM.  In the default NAT
# networking mode it is the VM's default gateway.  In mirrored mode the
# gateway is the LAN router, so the address must be set explicitly.
windows_host() {
    local mode=""
    if [ -n "${CLAUDE_CAGE_PROXY_HOST:-}" ]; then
        printf '%s\n' "$CLAUDE_CAGE_PROXY_HOST"
        return 0
    fi
    if command -v wslinfo >/dev/null 2>&1; then
        mode="$(wslinfo --networking-mode 2>/dev/null || true)"
    fi
    if [ "$mode" = mirrored ]; then
        echo "error: WSL uses mirrored networking; set CLAUDE_CAGE_PROXY_HOST" >&2
        echo "       in $SETTINGS_FILE to an address of the proxy that the" >&2
        echo "       container can reach" >&2
        exit 1
    fi
    { ip route show default 2>/dev/null || true; } | awk '{ print $3; exit }'
}

# Without WSLg the X server runs on Windows (VcXsrv on TCP port 6000).  The
# container's egress firewall only lets the proxy port through, so a local
# relay turns the TCP display into an ordinary X11 Unix socket, which is then
# mounted as /tmp/.X11-unix like on a Linux host.
start_x_relay() {
    local host="$1" socket_dir="$STATE_DIR/x11"
    mkdir -p "$socket_dir"
    if pgrep -u "$(id -u)" -f "UNIX-LISTEN:$socket_dir/X0" >/dev/null 2>&1; then
        return 0
    fi
    rm -f "$socket_dir/X0"
    setsid nohup socat "UNIX-LISTEN:$socket_dir/X0,fork,mode=777" \
        "TCP:$host:$X_SERVER_PORT,nodelay" >/dev/null 2>&1 < /dev/null &
    local attempt
    for attempt in $(seq 1 20); do
        if [ -S "$socket_dir/X0" ]; then
            return 0
        fi
        sleep 0.1
    done
    echo "warning: the X11 relay to $host:$X_SERVER_PORT did not start" >&2
}

prepare_environment() {
    local host runtime_dir
    host="$(windows_host)"
    if [ -z "$host" ]; then
        echo "error: cannot determine the Windows host address" >&2
        exit 1
    fi
    runtime_dir="$STATE_DIR/runtime"
    mkdir -p "$runtime_dir/pulse"
    chmod 700 "$runtime_dir"
    export CAGE_WINDOWS_HOST="$host"
    export CAGE_RUNTIME_DIR="$runtime_dir"
    if [ -S /mnt/wslg/.X11-unix/X0 ]; then
        export CAGE_DISPLAY_MODE=wslg
        export CAGE_X11_DIR=/mnt/wslg/.X11-unix
        if [ -S /mnt/wslg/runtime-dir/wayland-0 ]; then
            export CAGE_WAYLAND_SOCKET=/mnt/wslg/runtime-dir/wayland-0
            export WAYLAND_DISPLAY=wayland-0
        else
            export CAGE_WAYLAND_SOCKET=/dev/null
            export WAYLAND_DISPLAY=
        fi
        if [ -S /mnt/wslg/PulseServer ]; then
            export CAGE_PULSE_SOCKET=/mnt/wslg/PulseServer
        else
            export CAGE_PULSE_SOCKET=/dev/null
        fi
    else
        export CAGE_DISPLAY_MODE=xserver
        start_x_relay "$host"
        export CAGE_X11_DIR="$STATE_DIR/x11"
        export CAGE_WAYLAND_SOCKET=/dev/null
        export CAGE_PULSE_SOCKET=/dev/null
        export WAYLAND_DISPLAY=
    fi
    # The variables below are passed to `docker exec` by claude-cage.sh, so
    # they hold the paths as seen inside the container.
    export DISPLAY=:0
    export XDG_RUNTIME_DIR="/run/user/$(id -u)"
    if [ -n "$WAYLAND_DISPLAY" ]; then
        export XDG_SESSION_TYPE=wayland
    else
        export XDG_SESSION_TYPE=x11
    fi
    export XAUTHORITY="$STATE_DIR/no-xauthority"
    export CLAUDE_CAGE_EXTRA_COMPOSE="$SCRIPT_DIR/compose.wsl.yml"
}

# install-menu copies the icons out of the image; run it against a
# throw-away XDG tree and keep only the raster icons for Windows shortcuts.
export_icons() {
    local target="$1" scratch
    scratch="$(mktemp -d)"
    mkdir -p "$target"
    XDG_DATA_HOME="$scratch/data" XDG_CONFIG_HOME="$scratch/config" bash \
        "$CAGE_SCRIPT" install-menu >/dev/null
    find "$scratch/data/claude-cage/icons" -maxdepth 1 -name '*.png' \
        -exec cp -f {} "$target/" \; 2>/dev/null || true
    rm -rf "$scratch"
}

ensure_docker
prepare_environment

case "${1:-}" in
    export-icons)
        if [ $# -ne 2 ]; then
            echo "error: export-icons requires a target directory" >&2
            exit 1
        fi
        export_icons "$2"
        ;;
    display-mode)
        printf '%s\n' "$CAGE_DISPLAY_MODE"
        ;;
    *)
        exec bash "$CAGE_SCRIPT" "$@"
        ;;
esac
