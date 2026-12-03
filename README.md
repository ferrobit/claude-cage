<div align="center">

<img src="docs/logo.svg" alt="codespace-flower logo" width="160" height="160">

# codespace-flower

**Claude Desktop in a Manjaro KDE container whose only way to the internet is a single SOCKS5 proxy.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: Linux](https://img.shields.io/badge/platform-Linux-informational?logo=linux&logoColor=white)](#requirements)
[![Docker Compose](https://img.shields.io/badge/Docker-Compose-2496ED?logo=docker&logoColor=white)](https://docs.docker.com/compose/)
[![Manjaro](https://img.shields.io/badge/base-Manjaro-35BF5C?logo=manjaro&logoColor=white)](https://hub.docker.com/r/manjarolinux/base)
[![KDE Plasma](https://img.shields.io/badge/desktop-KDE%20Plasma-1D99F3?logo=kde&logoColor=white)](https://kde.org/plasma-desktop/)
[![mihomo](https://img.shields.io/badge/proxy-mihomo-2BB3A3)](https://github.com/MetaCubeX/mihomo)
[![Shell: Bash](https://img.shields.io/badge/shell-Bash-4EAA25?logo=gnubash&logoColor=white)](codespace-flower.sh)

[Quick start](#quick-start) •
[Usage](#usage) •
[Examples](#examples) •
[How it works](#how-it-works) •
[Proxy port](#changing-the-proxy-port) •
[Timezone & language](#timezone-language-and-geolocation) •
[Notes](#notes-and-limitations)

</div>

---

## Overview

`codespace-flower` runs [Claude Desktop](https://claude.ai/download) inside a Docker
container with a full Manjaro KDE stack. Claude Desktop is installed from the
AUR package [`claude-desktop`](https://aur.archlinux.org/packages/claude-desktop),
and [Claude Code](https://code.claude.com/docs) (the terminal agent) with npm
from the npm package
[`@anthropic-ai/claude-code`](https://www.npmjs.com/package/@anthropic-ai/claude-code).
All internet traffic leaves the container through
[mihomo](https://github.com/MetaCubeX/mihomo), which runs inside the same
container and has exactly one upstream: the host's SOCKS5 proxy on port
`HOST_PROXY_PORT` (see [Changing the proxy port](#changing-the-proxy-port)).
Any other outbound connection is dropped by a firewall.

The container's timezone and language are set explicitly instead of being
inherited from the host, and geolocation and WebRTC leaks are blocked, so
websites cannot recover the host's real position.

## Features

- 🖥️ **Full KDE desktop stack** — Dolphin, Konsole, Kate, Ark, Firefox and
  Brave, rendered on the host's X11 or Wayland display.
- 🔒 **Single egress path** — mihomo → socat → host SOCKS5; everything else is
  dropped by an `iptables` `OUTPUT` policy.
- 🌎 **Configurable location** — timezone, language and geolocation are set
  explicitly and can be matched to any proxy; see the
  [step-by-step guide](#timezone-language-and-geolocation).
- 🏠 **Isolated home** — a dedicated `~/.config/codespace/home` instead of
  your host home; only `~/Codespace` is shared as a hand-off folder.
- 👤 **Same UID/GID as the host user** — files written by the container belong
  to you.
- 🛡️ **Exit-host hardening** — optional nftables rules for the VPS that hide
  the tunnel from "two-way ping" privacy tests.

## Requirements

- Linux host with Docker Engine and the Docker Compose v2 plugin.
- An X11 or Wayland desktop session; `xhost` is used on X11.
- A SOCKS5 proxy on host port `HOST_PROXY_PORT` (see
  [Changing the proxy port](#changing-the-proxy-port)), reachable from the
  Docker bridge (for example a port published by another container). A
  service bound only to the host's `127.0.0.1` is **not** reachable through
  `host.docker.internal`.
- Several gigabytes of free disk space and direct internet access during
  `docker build`.
- Optional: `/dev/dri` for GPU acceleration.
- Windows 10 version 1903 or newer, or Windows 11: see
  [Windows](#windows); the installer sets up WSL 2 and Docker itself.

## Quick start

```bash
git clone https://github.com/ferrobit/claude-cage.git codespace-flower
cd codespace-flower

./codespace-flower.sh build   # Manjaro KDE + AUR arc-kde-git/claude-desktop + Claude Code (slow the first time)
./codespace-flower.sh up      # start the desktop container
./codespace-flower.sh claude  # launch Claude Desktop on the host display
./codespace-flower.sh claude-code  # or run Claude Code in this terminal
```

> [!IMPORTANT]
> Always run Compose through `codespace-flower.sh`. The wrapper supplies the build
> arguments, runtime groups and container user that `compose.yml` expects.

### Windows

Double-click `windows\install.cmd` (or run
`powershell -ExecutionPolicy Bypass -File windows\codespace-flower.ps1`). It
enables WSL 2, restarts Windows when needed and continues after sign-in,
creates a dedicated `codespace-flower` WSL distribution with Docker Engine, builds
the image, starts the container and adds a **codespace-flower** folder to the
Start menu. Every download is preceded by an availability and speed check of
all its mirrors, and the fastest one is used. Administrator rights are
requested through User Account Control only for the steps that need them.
Details, the proxy setup and limitations:
[docs/windows.md](docs/windows.md).

## Usage

```text
./codespace-flower.sh [--up] <command> [arguments...]
```

| Option | Description |
|---|---|
| `--up` | Start the container first if it is not running, then run the command (GUI commands, `claude-code`, `shell`, `run`) |

| Command | Description |
|---|---|
| `build` | Build the `codespace-flower` image |
| `up` | Start the desktop container (rebuilds the image when needed) |
| `down` | Stop and remove the container |
| `restart` | Recreate the container |
| `ps` | Show container status |
| `logs` | Follow the logs |
| `version` | Show the versions of the scripts, the image and the running container |
| `claude [args...]` | Launch Claude Desktop on the host display |
| `claude-code [args...]` | Run Claude Code in the current terminal; inside `~/Codespace` it starts in the same folder |
| `firefox [args...]` | Launch Firefox |
| `brave [args...]` | Launch Brave |
| `dolphin [args...]` | Launch Dolphin |
| `konsole [args...]` | Launch Konsole |
| `kate [args...]` | Launch Kate |
| `install-menu` | Add a **Codespace** section with the container's applications to the host menu |
| `uninstall-menu` | Remove the **Codespace** section from the host menu |
| `shell` | Open an interactive login shell inside the container |
| `run <command...>` | Run a command inside the container (`exec` is an alias) |

GUI commands run detached and return immediately after launching the
application. Use `./codespace-flower.sh logs` if an application fails to start.
`claude-code` runs in the foreground of the current terminal instead.

Without `--up`, GUI commands, `shell` and `run` stop with an error when the
container is not running. With `--up` the wrapper starts it the same way as
`up`, waits up to 15 seconds for mihomo to accept connections on
`127.0.0.1:7890`, and then runs the command. `--up` goes before the command,
so a desktop shortcut can launch Claude Desktop in one step:

```bash
./codespace-flower.sh --up claude
```

### Versions

The project version lives in the `VERSION` file (for example `1.0.0`).
`codespace-flower.sh` reads it, together with the git commit of the checkout,
and passes both to the build:

- the image is tagged `codespace-flower:<version>` and `codespace-flower:latest`,
  so older versions stay available in `docker image ls`;
- the image gets the OCI labels `org.opencontainers.image.version` and
  `org.opencontainers.image.revision`, which the container inherits;
- `/etc/codespace-flower-release` inside the container holds the version, the
  commit and the Claude Code version.

The container name stays `codespace-flower` without a version, so the scripts
always find it. `version` shows everything at once and warns when the container
still runs an older image:

```bash
./codespace-flower.sh version
docker inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' codespace-flower
./codespace-flower.sh run cat /etc/codespace-flower-release
```

To release a new version, change `VERSION` and run `./codespace-flower.sh restart`.

### Host menu

`install-menu` adds a **Codespace** section to the host's application menu
(next to Office, System, Utilities, …) with Claude Desktop, Firefox, Brave,
Dolphin, Konsole, Kate and a container shell:

```bash
./codespace-flower.sh build   # once, so the icons can be taken from the image
./codespace-flower.sh install-menu
```

Every entry runs `codespace-flower.sh --up <application>`, so the container starts
on demand. Only files in your home directory are written:

| File | Purpose |
|---|---|
| `~/.local/share/applications/codespace-flower-*.desktop` | one entry per application, category `X-Codespace` |
| `~/.local/share/desktop-directories/codespace-flower-codespace.directory` | name and icon of the section |
| `~/.config/menus/applications-merged/codespace-flower-codespace.menu` | XDG menu fragment that creates the section |
| `~/.local/share/codespace-flower/icons/` | icons copied from the image (Claude Desktop, Brave, …) |

The icons are copied from a container that is created from the image but
never started; applications without an icon in the image use the host's icon
theme. The entries use only the `X-Codespace` category, so they do not show
up twice under Internet or Utilities, and they register no file types, so the
host's default browser stays as it is. On KDE the menu cache is rebuilt with
`kbuildsycoca6`; other desktops pick the files up on their own or after the
next login.

The entries contain the absolute path of `codespace-flower.sh`: after moving the
project, run `install-menu` again. `uninstall-menu` removes exactly these
files.

## Examples

**Check that traffic leaves through the proxy:**

```bash
./codespace-flower.sh run ss -ltnp
# 127.0.0.1:<HOST_PROXY_PORT>  socat
# 127.0.0.1:7890               mihomo

./codespace-flower.sh run curl -sS https://ifconfig.me
# the public address of your proxy, not the host's own address
```

**Check installed package versions:**

```bash
./codespace-flower.sh run pacman -Q arc-kde-git claude-desktop nodejs npm
./codespace-flower.sh run claude --version
```

**Work on a project with Claude Code:**

```bash
mkdir -p ~/Codespace/project
cd ~/Codespace/project
/path/to/codespace-flower/codespace-flower.sh --up claude-code
# Claude Code starts in /home/<user>/Codespace/project inside the container
```

`~/Codespace` is the only host folder the container sees, so Claude Code can
work on a project only when it lies under `~/Codespace`. Started from any other
folder, Claude Code opens in the container home. Its sign-in and settings are
kept in `~/.claude` of the container home (`~/.config/codespace/home/.claude`
on the host).

**Hand a file to Claude Desktop:**

```bash
cp ~/Documents/report.pdf ~/Codespace/
./codespace-flower.sh claude
# In Claude Desktop: attach a file → "Codespace (host)" in the sidebar → report.pdf
```

**Update Claude Desktop to the latest AUR version:**

```bash
./codespace-flower.sh build --pull --no-cache
./codespace-flower.sh restart
```

**Update Claude Code or pin its version:**

Claude Code is installed in the root-owned global npm directory, so it cannot
update itself (`DISABLE_AUTOUPDATER=1` is set in the image). A changed
`CODESPACE_FLOWER_CODE_VERSION` rebuilds only the Claude Code layer and the layers
after it; a version number, `latest` or `stable` is accepted. The default
`latest` is resolved when the layer is built, so for a newer release either
set a version or build with `--no-cache`:

```bash
CODESPACE_FLOWER_CODE_VERSION=2.1.334 ./codespace-flower.sh build
./codespace-flower.sh restart
```

`CODESPACE_FLOWER_NPM_REGISTRIES` lists the npm registries that the build tries in
order, by default `https://registry.npmjs.org https://registry.npmmirror.com`.
To use only the mirror:

```bash
CODESPACE_FLOWER_NPM_REGISTRIES=https://registry.npmmirror.com ./codespace-flower.sh build
```

**Update Brave to a newer release:**

Take the version and the SHA-256 from
`brave-browser-<version>-linux-amd64.zip.sha256` on the
[release page](https://github.com/brave/brave-browser/releases), put them into
`BRAVE_VERSION` and `BRAVE_SHA256` in `compose.dockerfile`, then:

```bash
./codespace-flower.sh build
./codespace-flower.sh restart
```

**Open a shell for troubleshooting:**

```bash
./codespace-flower.sh shell
./codespace-flower.sh logs
```

## How it works

```mermaid
flowchart LR
    subgraph flower["codespace-flower container"]
        apps["Claude Desktop<br/>Firefox / Brave<br/>CLI tools"] -->|"HTTP / SOCKS5<br/>127.0.0.1:7890"| mihomo["mihomo"]
        mihomo -->|"SOCKS5<br/>127.0.0.1:HOST_PROXY_PORT"| socat["socat"]
        other["Direct connections"] -.->|"dropped by iptables"| drop(("✕"))
    end
    socat -->|"TCP<br/>host.docker.internal:HOST_PROXY_PORT"| host["Host SOCKS5 proxy"]
    host --> vps["Exit server"]
    vps --> net(("Internet"))
```

### What the image contains

- `manjarolinux/base:latest` with the `plasma-meta` KDE desktop stack,
  Dolphin, Konsole, Kate, Ark and Firefox from the standard Manjaro
  repositories.
- `arc-kde-git` and `claude-desktop`, built from the AUR during
  `docker build` with `makepkg` under a throw-away `aurbuild` user. The
  `claude-desktop` PKGBUILD repackages Anthropic's official Debian build, so
  the image always follows the AUR version and no local `.deb` is needed.
- `nodejs` and `npm` from the Manjaro repositories, and Claude Code installed
  with `npm install -g @anthropic-ai/claude-code` into `/usr/lib/node_modules`
  (command `/usr/bin/claude`). The npm package brings Anthropic's native
  binary as a per-platform optional dependency; on npm 12, which skips
  postinstall steps, the build runs the package's `install.cjs` itself.
- Claude Desktop under `/usr/lib/claude-desktop`, with the package launcher at
  `/usr/bin/claude-desktop`. A wrapper at `/usr/local/bin/claude-desktop`
  (earlier in `PATH`) starts the Electron binary with:
  - `--no-sandbox --no-zygote` — required because Docker blocks unprivileged
    user and PID namespaces here;
  - `--lang=<language>` — the UI language (see
    [Timezone, language and geolocation](#timezone-language-and-geolocation));
  - `--proxy-server=http://127.0.0.1:7890`;
  - `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`.
- Brave under `/opt/brave`, unpacked from the official release ZIP
  (`brave-browser-<version>-linux-amd64.zip` from
  [GitHub](https://github.com/brave/brave-browser/releases)) instead of the
  Manjaro package. The archive is pinned by `BRAVE_VERSION` and `BRAVE_SHA256`
  in `compose.dockerfile` and checked with `sha256sum` during the build. A
  wrapper at `/usr/local/bin/brave` starts the browser with the same four
  groups of flags as Claude Desktop; the KDE menu entry
  (`brave-browser.desktop`) runs the wrapper too.
- A non-root user whose UID/GID match the host user, so files in the container
  home (`~/.config/codespace/home`) are owned by you on the host.
- The static `mihomo` binary copied from `metacubex/mihomo:latest`, plus
  `socat`, the configuration in `container/mihomo/config.yaml` and the
  entrypoint in `container/mihomo/entrypoint.sh`. Both helpers start with the
  container and restart automatically if they exit.

### Network model

mihomo is embedded in `codespace-flower`: it is not a separate service, and the
container does not join another container's network. No ports are published,
and no extra Docker networks are used.

- `container/mihomo/config.yaml` is a template that defines exactly one proxy,
  `host-proxy`, a SOCKS5 upstream at `127.0.0.1:${HOST_PROXY_PORT}`, and the
  single rule `MATCH,host-proxy`. At start the entrypoint fills in the port and
  runs mihomo with the result.
- The entrypoint runs
  `socat TCP-LISTEN:$HOST_PROXY_PORT,bind=127.0.0.1,nodelay ... TCP:host.docker.internal:$HOST_PROXY_PORT,nodelay`,
  so container loopback port `HOST_PROXY_PORT` is the host's published SOCKS5
  service.
  `host.docker.internal` is mapped by
  `extra_hosts: host.docker.internal:host-gateway`.
- mihomo listens on the mixed HTTP/SOCKS5 port `127.0.0.1:7890` with
  `bind-address: 127.0.0.1` and `allow-lan: false`, so it is reachable only
  from the container's loopback.
- `HTTP_PROXY` and `HTTPS_PROXY` (upper and lower case) point to
  `http://127.0.0.1:7890`, and `ALL_PROXY` points to
  `socks5h://127.0.0.1:7890`. Both are the same mihomo listener: the port
  accepts HTTP and SOCKS5. Many clients (Node.js and npm, so Claude Code too,
  wget, Python requests without PySocks) accept only `http://` in
  `HTTP(S)_PROXY`, while curl and Go also read `ALL_PROXY`. Either way the
  hostname goes to the proxy (HTTP `CONNECT` or `socks5h`), so mihomo
  resolves it and applies its rules.
- These variables are global: the same values are in `/etc/environment`
  (pam_env), `/etc/profile.d/99-codespace-flower-proxy.sh` (login shells) and
  `env_keep` in `/etc/sudoers.d/10-codespace-flower-proxy`, so the user and root
  see them alike, including after `sudo`, `sudo -i`, `su` and `su -`.
- The entrypoint installs an `OUTPUT` firewall (the container has
  `cap_add: NET_ADMIN`). It accepts loopback traffic, established replies and
  TCP to the host gateway on port `HOST_PROXY_PORT`, and drops everything
  else. A process that ignores the proxy settings cannot fall back to the
  host's internet connection.
- Claude Desktop is started with `--proxy-server=http://127.0.0.1:7890`,
  because Electron/Chromium does not read the proxy environment variables.
  Firefox gets an enterprise policy at
  `/usr/lib/firefox/distribution/policies.json` that sends HTTP and HTTPS to
  the same listener and locks DNS over HTTPS off.
- Brave gets a managed policy at
  `/etc/brave/policies/managed/codespace-flower.json`: `ProxySettings` sends all
  traffic to the same listener, `WebRtcIPHandling` keeps WebRTC from sending
  UDP past the proxy, `DnsOverHttpsMode` is `off`,
  `DefaultGeolocationSetting` denies location requests and `TorDisabled`
  removes private windows with Tor; `CommandLineFlagSecurityWarningsEnabled`
  hides the warning bar about `--no-sandbox`. Managed policies take precedence
  over command-line flags and the browser settings.

### Low-latency TCP

Small TCP packets are sent at once on every hop inside the container instead
of being held back and merged:

| Hop | Setting | Where |
|---|---|---|
| application → mihomo (`127.0.0.1:7890`) | `TCP_NODELAY`, set by mihomo (the Go runtime enables it by default) | built in |
| mihomo → socat (`127.0.0.1:HOST_PROXY_PORT`) | `TCP_NODELAY` on both ends: mihomo by default, socat by `nodelay` | `container/mihomo/entrypoint.sh` |
| socat → host SOCKS5 (`host.docker.internal:HOST_PROXY_PORT`) | `TCP_NODELAY` by `nodelay` | `container/mihomo/entrypoint.sh` |
| every TCP socket in the container | `net.ipv4.tcp_autocorking: 0` (no kernel-side merging of small writes) | `compose.yml` → `sysctls:` |

`TCP_NODELAY` turns off Nagle's algorithm, which delays a small packet until
the previous one is acknowledged. Without `nodelay`, the socat hop added about
40 ms to every request made of two small writes. The sysctl is limited to the
container's network namespace; the host keeps its own value. Everything
beyond the host's SOCKS5 port (the proxy itself and its exit server) is
outside the container and is not affected.

Check it:

```bash
./codespace-flower.sh run cat /proc/sys/net/ipv4/tcp_autocorking   # 0
./codespace-flower.sh run pgrep -a socat                           # ...,nodelay ...,nodelay
```

## Timezone, language and geolocation

The container never inherits the host's timezone or language: both are set
explicitly in the image and in `compose.yml`. Websites compare the timezone,
the language and any geolocation they can read with the location of the IP
address they see, so set these values to match the country of your proxy's
exit address.

> [!NOTE]
> The values that ship with the repository are listed below so you know what
> to search for. Replace them with your own; the example values used in this
> guide are `Europe/Berlin`, `de_DE.UTF-8` and `de-DE`.

### Step 1. Choose the values

| Value | Format | Example | How to find it |
|---|---|---|---|
| Timezone | IANA name | `Europe/Berlin` | `timedatectl list-timezones` on the host |
| System locale | `<lang>_<REGION>.UTF-8` | `de_DE.UTF-8` | `./codespace-flower.sh run grep -i de_DE /etc/locale.gen` |
| Language list | `<lang>_<REGION>:<lang>` | `de_DE:de` | built from the locale |
| Browser language tag | `<lang>-<REGION>` | `de-DE` | built from the locale |
| Coordinates (optional) | latitude, longitude | `52.52`, `13.405` | any map service |

### Step 2. Timezone

| File | Setting | What it controls | Shipped value |
|---|---|---|---|
| `compose.dockerfile` | `ENV TZ=…` | image timezone: `/etc/localtime` and `/etc/timezone` are built from `${TZ}` | `America/Sao_Paulo` |
| `compose.yml` | `environment:` → `TZ:` | runtime `TZ` variable (takes precedence over `/etc/localtime`) | `America/Sao_Paulo` |

Keep both values identical. The build checks that
`/usr/share/zoneinfo/${TZ}` exists and stops with an error on a misspelled
name. One command replaces both values:

```bash
sed -i 's|America/Sao_Paulo|Europe/Berlin|g' compose.yml compose.dockerfile
```

### Step 3. Language and locale

Only two variables are set by hand, in two files:

| File | Setting | What it controls | Shipped value |
|---|---|---|---|
| `compose.dockerfile` | `ENV LANG` | system locale of the image | `en_US.UTF-8` |
| `compose.dockerfile` | `ENV LANGUAGE` | message translation order | `en_US:en` |
| `compose.yml` | `environment:` → `LANG` | runtime locale (`LC_ALL` is a YAML alias of it) | `en_US.UTF-8` |
| `compose.yml` | `environment:` → `LANGUAGE` | runtime translation order | `en_US:en` |

Everything else is derived from them, so do not edit it:

| Derived setting | Source | When |
|---|---|---|
| `ENV LC_ALL` | `${LANG}` | build |
| `/etc/locale.gen` entry and `locale-gen` | `${LANG}`; the build fails if `/etc/locale.gen` has no such locale | build |
| `/etc/locale.conf` | `${LANG}`, `${LC_ALL}` | build |
| Firefox policy `"RequestedLocales"` | `${LANG}` → language tag (`de_DE.UTF-8` → `de-DE`) | build |
| Claude Desktop `--lang` | `${LANG}` → language tag | every launch |
| Brave `--lang` | `${LANG}` → language tag | every launch |
| KDE `~/.config/plasma-localerc` | `${LANG}`, `${LANGUAGE}` (seeded by `container/mihomo/entrypoint.sh`) | first container start |

Keep the values in `compose.dockerfile` and `compose.yml` identical. The
replacement order matters (`en_US:en` first), so use exactly this command:

```bash
sed -i -e 's|en_US:en|de_DE:de|g' -e 's|en_US\.UTF-8|de_DE.UTF-8|g' \
    compose.yml compose.dockerfile
```

For a language other than English, also extend the `pacman -S` list in
`compose.dockerfile`:

- `firefox-i18n-<lang>` (for example `firefox-i18n-de`) — the Firefox
  language pack; without it `RequestedLocales` falls back to English;
- `noto-fonts-cjk` — required for Chinese, Japanese and Korean text.

Brave needs no extra package: its interface translations ship in the
release ZIP.

Optionally, pin the language list that Firefox sends to websites by adding
this entry to the `"Preferences"` block of the Firefox policy:

```json
"intl.accept_languages": {
  "Value": "de-DE, de",
  "Status": "locked"
}
```

### Step 4. Geolocation

By default geolocation is blocked everywhere:

- **Firefox.** The enterprise policy in `compose.dockerfile`
  (`/usr/lib/firefox/distribution/policies.json` in the image) locks these
  preferences:

  | Preference | Locked value | Effect |
  |---|---|---|
  | `geo.enabled` | `false` | no `navigator.geolocation` API |
  | `permissions.default.geo` | `2` | location requests are denied |
  | `media.peerconnection.enabled` | `false` | WebRTC is off, so no address leak |
  | `media.peerconnection.ice.proxy_only` | `true` | WebRTC may only use the proxy |
  | `browser.region.update.enabled` | `false` | no region detection by IP |
  | `browser.region.network.url` | `""` | no region detection service |
  | `network.captive-portal-service.enabled` | `false` | no probes outside the proxy |
  | `network.connectivity-service.enabled` | `false` | no probes outside the proxy |
  | `network.trr.mode` | `5` | DNS over HTTPS is off |

- **Brave.** The managed policy in `compose.dockerfile`
  (`/etc/brave/policies/managed/codespace-flower.json` in the image) sets:

  | Policy | Value | Effect |
  |---|---|---|
  | `DefaultGeolocationSetting` | `2` | location requests are denied |
  | `WebRtcIPHandling` | `disable_non_proxied_udp` | WebRTC may only use the proxy |
  | `DnsOverHttpsMode` | `off` | DNS over HTTPS is off |
  | `ProxySettings` | `fixed_servers`, `http://127.0.0.1:7890` | every request goes through mihomo |
  | `TorDisabled` | `true` | no private windows with Tor |
  | `CommandLineFlagSecurityWarningsEnabled` | `false` | no warning bar about `--no-sandbox` |

  The wrapper also adds
  `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`.

- **Claude Desktop.** Electron (the framework Claude Desktop is built on) has
  no location source of its own: it needs a Google API key, which is not set.
  The wrapper adds `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`,
  so WebRTC cannot send UDP past the proxy.

Keeping geolocation blocked is the recommended setup. If a site needs a
location, Firefox can report **fixed coordinates** instead (Brave has no such
setting, so keep it blocked there). Replace the
`geo.enabled` and `permissions.default.geo` entries in the Firefox policy with
the block below (inside the Dockerfile's `printf` every line stays wrapped in
single quotes):

```json
"geo.enabled": { "Value": true, "Status": "locked" },
"permissions.default.geo": { "Value": 0, "Status": "locked" },
"geo.provider.use_geoclue": { "Value": false, "Status": "locked" },
"geo.provider.network.url": {
  "Value": "data:application/json,{\"location\":{\"lat\":52.52,\"lng\":13.405},\"accuracy\":1000}",
  "Status": "locked"
}
```

> [!CAUTION]
> Never enable geolocation without `geo.provider.use_geoclue: false`. The
> container shares the host's system D-Bus (`/run/dbus/system_bus_socket`),
> so Firefox could ask the host's GeoClue service for the **real** location.

### Step 5. Apply the changes

```bash
# let the entrypoint seed the new KDE locale
rm -f ~/.config/codespace/home/.config/plasma-localerc
./codespace-flower.sh build
./codespace-flower.sh restart
```

`seed_kde_locale` never overwrites an existing `plasma-localerc`, so delete it
first. Restart Claude Desktop, Firefox and Brave after the container is
recreated.

### Step 6. Verify

```bash
./codespace-flower.sh run date                          # local time with the new UTC offset
./codespace-flower.sh run cat /etc/timezone             # Europe/Berlin
./codespace-flower.sh run readlink -f /etc/localtime    # /usr/share/zoneinfo/Europe/Berlin
./codespace-flower.sh run locale                        # de_DE.UTF-8 everywhere
```

In Firefox:

- `about:policies` → the policy is listed as **Active**;
- `about:support` → **Internationalization & Localization** shows the new
  locale;
- in the web console (`Ctrl+Shift+K`):

  ```js
  Intl.DateTimeFormat().resolvedOptions().timeZone  // "Europe/Berlin"
  navigator.languages                               // ["de-DE", "de"]
  "geolocation" in navigator                        // false while geolocation is blocked
  ```

In Brave:

- `brave://policy` → the six policies are listed with status **OK**;
- `brave://settings/languages` → the new language is at the top (a profile
  created before the change keeps its old list; add the language there by
  hand);
- in DevTools (`Ctrl+Shift+J`):

  ```js
  Intl.DateTimeFormat().resolvedOptions().timeZone  // "Europe/Berlin"
  navigator.languages                               // starts with "de-DE"
  ```

  Brave's fingerprinting protection may shorten `navigator.languages` to the
  first language. `navigator.geolocation` exists, but every request is denied.

### Limits

- These settings cannot change your public IP address: its geolocation is
  decided by the proxy's exit server.
- Google and similar services can still infer a location from account
  history, cookies or sign-in information. The container home in
  `~/.config/codespace/home` starts fresh, but signing in carries that history
  with you; use separate accounts if that matters.

## Hiding the tunnel from the exit host

The [2ip.io](https://2ip.io/) privacy test includes a check called
**"Defining tunnel (two way ping)"**. It does not run in the browser: the test
server pings the address it sees (your proxy's public address) and treats an ICMP
echo or timestamp reply as evidence of a tunnel. It also sends OpenVPN-style
UDP probes to well-known ports and treats an ICMP "unreachable" answer as a
sign of a blocking firewall. Nothing inside `codespace-flower` can affect those
probes, so the exit VPS silently drops them:

- [`container/harden/lan-harden.nft`](container/harden/lan-harden.nft) adds a separate
  nftables table (`inet lan_harden`) that drops inbound `echo-request`,
  `timestamp-request` and `address-mask-request`, plus UDP probes on ports
  `500`, `1194`, `1701`, `1723`, `4500` and `51820`. None of these ports are
  in use; the AmneziaWG endpoint uses another UDP port and stays open.
- [`container/harden/lan-harden.service`](container/harden/lan-harden.service) loads that
  table at boot. It never flushes the ruleset, so Docker's tables and the real
  services are untouched.
- [`container/harden/install-harden.sh`](container/harden/install-harden.sh) copies both
  files to the VPS over SSH and enables the service.

Install it (and re-apply after rebuilding the VPS):

```bash
KEY=~/.ssh/vps.pem ./container/harden/install-harden.sh root@<VPS-IP>
```

`KEY` defaults to `container/harden/vps.pem`; that file is ignored by git,
never commit it. Then check from the host:

```bash
ping -c 2 -W 3 <VPS-IP>                             # 100% packet loss, no reply
./codespace-flower.sh run curl -sS https://ipinfo.io/ip  # still <VPS-IP> through the proxy
```

## GUI and home directory

The container has its own home directory: the host's
`~/.config/codespace/home` is mounted at `/home/$USER`. The host X11/Wayland, D-Bus, audio and GPU devices are shared
with the container. Before launching an application, the wrapper allows the
current host user through `xhost` (X11 only) and exposes the host
`XAUTHORITY` file as a single read-only mount — never the whole home
directory.

Because the home is separate, container applications start with fresh
profiles: the first time you launch Claude Desktop, Firefox or Brave, you
will need to sign in again. Copy any configuration you want into
`~/.config/codespace/home` yourself; it stays on the host after the container
is removed. What appears there and how to reset it is described in
[docs/container-home.md](docs/container-home.md).

The host's `~/Codespace` is the only exception. It is bind-mounted read-write
at the same path (`/home/$USER/Codespace`) and bookmarked as
**Codespace (host)** in the standard file dialog (the entry is seeded in
`~/.config/gtk-3.0/bookmarks`). Files placed there on the host can be opened
and saved from Claude Desktop; no other host folder is visible.

Both folders are created by `./codespace-flower.sh up` (and `restart`) if they do
not exist yet, owned by your host user.

> [!TIP]
> To give Claude read-only access to the hand-off folder, change `:rw` to
> `:ro` on the `~/Codespace` mount in `compose.yml`.

## Configuration

| What | Where |
|---|---|
| Upstream SOCKS5 port (`HOST_PROXY_PORT`) | environment variable or `.env`; see [Changing the proxy port](#changing-the-proxy-port) |
| Local mixed proxy port (`7890`) | `container/mihomo/config.yaml`, `compose.yml`, `compose.dockerfile` |
| Timezone, language, geolocation | see [Timezone, language and geolocation](#timezone-language-and-geolocation) |
| Container home (`~/.config/codespace/home`) | `compose.yml` → `volumes:`, `codespace-flower.sh` → `ensure_home` |
| Brave release (`BRAVE_VERSION`, `BRAVE_SHA256`) | `compose.dockerfile` |
| Shared host folder (`~/Codespace`) | `compose.yml` → `volumes:`, `codespace-flower.sh` → `ensure_home`, `container/mihomo/entrypoint.sh` (file-dialog bookmark) |
| GPU device (`/dev/dri`) | `compose.yml` → `devices:` |
| Container host name (`workspace.corp.local`) | `compose.yml` → `hostname:` |

If the host's SOCKS5 proxy requires authentication, add the credentials to
`host-proxy` in `container/mihomo/config.yaml`. `socat` forwards raw TCP, so
no other change is needed:

```yaml
proxies:
  - name: host-proxy
    type: socks5
    server: 127.0.0.1
    port: ${HOST_PROXY_PORT}
    username: <user>
    password: <password>
    udp: false
```

> [!WARNING]
> Do not commit real proxy credentials. Keep them in a local, uncommitted copy
> of the file.

## Changing the proxy port

The host's SOCKS5 port is set in one place: the `HOST_PROXY_PORT` environment
variable. When it is not set, `compose.yml` uses the default `7800`. The
entrypoint applies the value everywhere it is needed: the socat forward, the
egress firewall rule and the generated mihomo configuration.

**For one run** — set the variable when starting the container:

```bash
HOST_PROXY_PORT=1080 ./codespace-flower.sh restart
```

**Permanently** — export it in your shell profile, or put it into `.env` next
to `compose.yml` (the file is ignored by git):

```bash
echo 'HOST_PROXY_PORT=1080' > .env
./codespace-flower.sh restart
```

No image rebuild is needed: the port is read when the container starts. A
value set in the shell takes precedence over `.env`.

Check it:

```bash
./codespace-flower.sh run printenv HOST_PROXY_PORT        # 1080
./codespace-flower.sh run grep 'port:' /var/lib/mihomo/config.yaml
./codespace-flower.sh run curl -sS https://ifconfig.me    # the proxy's public address
```

> [!NOTE]
> To change the default itself, edit the single line
> `HOST_PROXY_PORT: ${HOST_PROXY_PORT:-7800}` in `compose.yml`.

## Notes and limitations

- **Long first build.** The first build downloads a large KDE stack, compiles
  `arc-kde-git` and builds `claude-desktop` from the AUR. Expect a
  multi-gigabyte image. The Dockerfile pins a small set of Manjaro mirrors,
  because the mirror list in the base image can be stale relative to the other
  mirrors (pacman then requests package versions that no mirror still has).
  The Claude Code layer runs `pacman -Syu` for the same reason: a cached
  layer's package database can be older than the mirrors.
- **Build needs direct internet.** Building `claude-desktop` downloads
  Anthropic's official `.deb` from `downloads.claude.ai` and verifies it
  against the PKGBUILD checksum; the Brave release ZIP comes from `github.com`
  and is checked against `BRAVE_SHA256`; Claude Code comes from the npm
  registries in `CODESPACE_FLOWER_NPM_REGISTRIES`. The container proxy does not
  exist yet at that point.
- **Persistent home.** `~/.config/codespace/home` persists across
  `down`/`up`. It lives outside the project directory, so it never ends up in
  git.
- **Shared session bus.** Single-instance applications (Dolphin, Kate, …)
  share the host D-Bus session, so launching one from the container may focus
  an already-running host instance instead of opening a second one.
- **Not a sandbox for hostile code.** The container user has passwordless
  `sudo`; this is a convenience setup.
- **Brave runs without its own sandbox.** Brave starts with `--no-sandbox`,
  because Docker blocks the user namespaces its sandbox needs. The policy
  `CommandLineFlagSecurityWarningsEnabled: false` only hides the warning bar
  about this flag; the browser is still unsandboxed inside the container.
- **Wayland.** `XDG_RUNTIME_DIR`, `/tmp/.X11-unix` and the host Xauthority file
  are used for GUI access. On a pure Wayland session the `WAYLAND_DISPLAY`
  socket is shared through `XDG_RUNTIME_DIR`: Electron, Firefox and Brave use
  Wayland, while Qt/KDE applications use XWayland (`QT_QPA_PLATFORM=xcb`).
- **Device groups.** The `group_add` GIDs in `compose.yml` default to common
  values. The wrapper overrides them with the host's actual `video`, `render`,
  `audio` and `input` groups, and the image is built with matching GIDs, so
  `docker exec -u` can still open `/dev/dri` and audio devices.
- **No GPU.** On a host without `/dev/dri`, remove the `devices:` entry from
  the `codespace-flower` service in `compose.yml`; rendering falls back to
  software.

## Upgrading from claude-cage

The project used to be called claude-cage. The new scripts look for a
container, an image and menu files named `codespace-flower`, so remove the old
ones once. The container home (`~/.config/codespace/home`) and `~/Codespace`
keep their names, so nothing inside them is lost.

```bash
docker rm -f claude-cage
docker image rm claude-cage
rm -f ~/.local/share/applications/claude-cage-*.desktop \
    ~/.local/share/desktop-directories/claude-cage-codespace.directory \
    ~/.config/menus/applications-merged/claude-cage-codespace.menu
rm -rf ~/.local/share/claude-cage
./codespace-flower.sh up
./codespace-flower.sh install-menu
```

Settings in the environment move from `CLAUDE_CAGE_*` to `CODESPACE_FLOWER_*`
(for example `CLAUDE_CAGE_CODE_VERSION` becomes `CODESPACE_FLOWER_CODE_VERSION`).
On Windows see [docs/windows.md](docs/windows.md#upgrading-from-claude-cage).

## Project layout

```text
codespace-flower/
├── codespace-flower.sh          # host-side wrapper (lifecycle, GUI and shell commands)
├── compose.yml                  # codespace-flower desktop container
├── VERSION                      # project version: image tag and labels
├── compose.dockerfile           # Manjaro KDE + AUR arc-kde-git/claude-desktop + Claude Code (npm)
├── .dockerignore                # build context: Dockerfile + container/mihomo/ only
├── docs/
│   ├── container-home.md        # contents of the container home, how to reset it
│   ├── windows.md               # Windows installer: steps, proxy, troubleshooting
│   ├── logo.svg                 # project logo (vector)
│   ├── logo.png                 # project logo, 512 px raster
│   ├── social-preview.svg       # GitHub social preview source (needs the Inter font)
│   └── social-preview.png       # 1280 × 640 image for Settings → Social preview
├── windows/
│   ├── install.cmd              # double-click wrapper for codespace-flower.ps1
│   ├── codespace-flower.ps1     # Windows installer and launcher (WSL 2, UAC, Start menu)
│   ├── mirrors.ps1              # download sources, speed probe, mirror selection
│   ├── wsl-setup.sh             # provisions the codespace-flower WSL distribution
│   ├── codespace-flower-wsl.sh  # WSL-side wrapper around codespace-flower.sh
│   └── compose.wsl.yml          # Compose override: WSLg sockets, Windows proxy host
└── container/
    ├── mihomo/
    │   ├── config.yaml          # embedded mihomo configuration template
    │   └── entrypoint.sh        # proxy helpers, egress firewall, desktop seeding
    └── harden/                  # optional exit-VPS hardening (nftables + systemd)
        ├── install-harden.sh
        ├── lan-harden.nft
        └── lan-harden.service
```

## License

Distributed under the [MIT License](LICENSE).

## Disclaimer

This is an unofficial community project and is not affiliated with or
endorsed by Anthropic. "Claude" is a trademark of Anthropic. Claude Desktop is
downloaded from Anthropic's servers during the build and is subject to
Anthropic's own terms.
