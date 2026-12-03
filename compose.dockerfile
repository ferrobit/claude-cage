# Manjaro KDE desktop image for codespace-flower.
#
# Build context contains:
#   container/mihomo/   embedded proxy config and entrypoint
#   this file
#
# Claude Desktop is installed from the AUR package `claude-desktop`, which
# repackages Anthropic's official Debian build; no local .deb is needed.
# Claude Code (the terminal agent) is installed with npm from the npm package
# `@anthropic-ai/claude-code`; Node.js and npm come from the Manjaro
# repositories.
#
# The image is intentionally a full KDE environment: plasma-meta plus a
# handful of KDE applications.  It is NOT a Manjaro ISO; manjarolinux/base
# is the official minimal Manjaro rootfs.

# Only the static mihomo binary is taken from the upstream image; mihomo runs
# inside the desktop container, not as a separate service.
FROM metacubex/mihomo:latest AS mihomo

FROM manjarolinux/base:latest

ARG USERNAME=user
ARG USER_UID=1000
ARG USER_GID=1000

# The mirrorlist shipped in the base image can point at a mirror whose package
# database is stale relative to the other mirrors (e.g. it advertises a
# Firefox version whose package file has already been replaced).  Use a small
# set of mirrors that were verified to carry the same repository snapshot.
RUN printf '%s\n' \
        'Server = https://ftp.halifax.rwth-aachen.de/manjaro/stable/$repo/$arch' \
        'Server = https://mirror.23m.com/manjaro/stable/$repo/$arch' \
        'Server = https://mirrors.tuna.tsinghua.edu.cn/manjaro/stable/$repo/$arch' \
        > /etc/pacman.d/mirrorlist

# Host device group IDs.  The image's "video"/"render"/"audio"/"input"
# groups must use the same numeric GIDs as the host so that processes
# started with `docker exec -u` can open /dev/dri and audio devices.
ARG VIDEO_GID=986
ARG RENDER_GID=989
ARG AUDIO_GID=995
ARG INPUT_GID=993

ENV LANG=en_US.UTF-8
ENV LC_ALL=${LANG}
ENV LANGUAGE=en_US:en
ENV TZ=America/Sao_Paulo

# ---------------------------------------------------------------------------
# Base system + KDE
# ---------------------------------------------------------------------------
RUN pacman-key --init \
 && (pacman-key --populate archlinux manjaro || true) \
 && pacman -Syu --noconfirm --needed

RUN pacman -S --noconfirm --needed \
        base-devel \
        git \
        sudo \
        libarchive \
        dbus \
        plasma-meta \
        dolphin \
        konsole \
        kate \
        ark \
        firefox \
        kde-cli-tools \
        kde-gtk-config \
        xdg-utils \
        xdg-desktop-portal \
        xdg-desktop-portal-kde \
        gtk3 \
        libnotify \
        nss \
        nspr \
        at-spi2-core \
        libdrm \
        mesa \
        libxcb \
        libxfixes \
        libxrender \
        libxss \
        libcups \
        libxcomposite \
        libxdamage \
        libxrandr \
        libxkbcommon \
        gdk-pixbuf2 \
        libsecret \
        libxtst \
        libsm \
        libice \
        alsa-lib \
        libpulse \
        breeze \
        breeze-gtk \
        noto-fonts \
        noto-fonts-emoji \
        ttf-dejavu \
        ttf-liberation

# Optional Claude Desktop integrations (the AUR package's optdepends).
# Hard dependencies such as qemu-system-x86, edk2-ovmf and virtiofsd are
# resolved by `makepkg -s` while the AUR package is built.
RUN pacman -S --noconfirm --needed \
        ca-certificates \
        kwallet \
        libayatana-appindicator

# ---------------------------------------------------------------------------
# AUR packages: arc-kde-git and claude-desktop
#
# makepkg refuses to run as root, so create a throw-away user, build the
# packages with sudo/makepkg, then remove that user again.  A dedicated UID far
# away from typical host UIDs keeps the image independent of the build host.
#
# `claude-desktop` repackages Anthropic's official .deb: its PKGBUILD downloads
# the archive and installs the payload under /usr/lib/claude-desktop.  Build
# dependencies (qemu-system-x86, edk2-ovmf, virtiofsd, ...) are installed by
# `makepkg -s`.
# ---------------------------------------------------------------------------
RUN set -eux; \
    useradd -m -u 60000 -U -s /bin/bash aurbuild; \
    printf 'aurbuild ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/aurbuild; \
    chmod 440 /etc/sudoers.d/aurbuild; \
    for pkg in arc-kde-git claude-desktop; do \
        ok=0; \
        for i in 1 2 3 4 5; do \
            if runuser -u aurbuild -- bash -lc \
                "set -e; rm -rf /tmp/$pkg; cd /tmp; git clone --depth=1 https://aur.archlinux.org/$pkg.git; cd $pkg; makepkg -si --noconfirm --needed"; then \
                ok=1; break; \
            fi; \
            echo "$pkg build attempt $i failed, retrying"; \
            sleep 5; \
        done; \
        [ "$ok" = 1 ]; \
        rm -rf "/tmp/$pkg"; \
    done; \
    rm -f /etc/sudoers.d/aurbuild; \
    userdel -r aurbuild 2>/dev/null || true; \
    groupdel aurbuild 2>/dev/null || true

# ---------------------------------------------------------------------------
# Claude Desktop wrapper
#
# The AUR package installs /usr/bin/claude-desktop (a launcher that selects the
# Wayland backend and reads ~/.config/claude-desktop-flags.conf) and the
# Electron payload at /usr/lib/claude-desktop.  A wrapper earlier in PATH keeps
# the proxy and sandbox flags in force even when that optional flags file is
# missing or edited.
# ---------------------------------------------------------------------------
RUN set -eux; \
    test -x /usr/lib/claude-desktop/claude-desktop; \
    mkdir -p /usr/local/bin; \
    printf '%s\n' \
        '#!/bin/sh' \
        '# Electron/Chromium sandbox is unreliable inside plain Docker.' \
        '# --no-zygote is required when unprivileged user namespaces are blocked.' \
        '# Internet access must go through the embedded mihomo listener.' \
        '# --lang is derived from LANG (de_DE.UTF-8 -> de-DE); disabling non-proxied UDP' \
        '# stops WebRTC from leaking the container or host address.' \
        'lang_tag="$(printf "%s" "${LANG%%[.@]*}" | tr _ -)"' \
        'exec /usr/lib/claude-desktop/claude-desktop \' \
        '    --no-sandbox --no-zygote --ozone-platform-hint=auto \' \
        '    --proxy-server=http://127.0.0.1:7890 \' \
        '    --lang="${lang_tag}" \' \
        '    --force-webrtc-ip-handling-policy=disable_non_proxied_udp \' \
        '    "$@"' \
        > /usr/local/bin/claude-desktop; \
    chmod 755 /usr/local/bin/claude-desktop

# Firefox does not read proxy environment variables.  An enterprise policy
# forces all browser traffic through the embedded mihomo listener, including
# DNS (the HTTP CONNECT proxy receives hostnames, not pre-resolved addresses).
#
# Geolocation is blocked outright: there is no usable GPS/network location in
# the container, and a granted request could reveal the host's real position.
# WebRTC is disabled so it cannot leak a non-proxied UDP address.  Region
# detection, captive-portal probes, connectivity checks and DoH are turned off
# because they would either bypass the proxy or reveal the real location.
RUN set -eux; \
    lang_tag="$(printf '%s' "${LANG%%[.@]*}" | tr _ -)"; \
    mkdir -p /usr/lib/firefox/distribution; \
    printf '%s\n' \
        '{' \
        '  "policies": {' \
        '    "Proxy": {' \
        '      "Mode": "manual",' \
        '      "Locked": true,' \
        '      "HTTPProxy": "127.0.0.1:7890",' \
        '      "UseHTTPProxyForAllProtocols": true,' \
        '      "SSLProxy": "127.0.0.1:7890",' \
        '      "FTPProxy": "127.0.0.1:7890",' \
        '      "Passthrough": "localhost, 127.0.0.1, ::1"' \
        '    },' \
        '    "DNSOverHTTPS": {' \
        '      "Enabled": false,' \
        '      "Locked": true' \
        '    },' \
        '    "RequestedLocales": ["'"${lang_tag}"'"],' \
        '    "Preferences": {' \
        '      "geo.enabled": {' \
        '        "Value": false,' \
        '        "Status": "locked"' \
        '      },' \
        '      "permissions.default.geo": {' \
        '        "Value": 2,' \
        '        "Status": "locked"' \
        '      },' \
        '      "media.peerconnection.enabled": {' \
        '        "Value": false,' \
        '        "Status": "locked"' \
        '      },' \
        '      "media.peerconnection.ice.proxy_only": {' \
        '        "Value": true,' \
        '        "Status": "locked"' \
        '      },' \
        '      "browser.region.update.enabled": {' \
        '        "Value": false,' \
        '        "Status": "locked"' \
        '      },' \
        '      "browser.region.network.url": {' \
        '        "Value": "",' \
        '        "Status": "locked"' \
        '      },' \
        '      "network.captive-portal-service.enabled": {' \
        '        "Value": false,' \
        '        "Status": "locked"' \
        '      },' \
        '      "network.connectivity-service.enabled": {' \
        '        "Value": false,' \
        '        "Status": "locked"' \
        '      },' \
        '      "network.trr.mode": {' \
        '        "Value": 5,' \
        '        "Status": "locked"' \
        '      }' \
        '    }' \
        '  }' \
        '}' \
        > /usr/lib/firefox/distribution/policies.json

# ---------------------------------------------------------------------------
# Brave
#
# Brave is installed from the official release ZIP on GitHub instead of the
# Manjaro package, so it does not depend on the state of the pacman database.
# The archive is pinned by version and SHA-256; to update, take both values
# from brave-browser-<version>-linux-amd64.zip.sha256 on the release page.
# Its runtime libraries (gtk3, nss, alsa-lib, libxss, ...) are already
# installed for Claude Desktop.
#
# A wrapper named `brave` starts the browser binary with the sandbox,
# language, proxy and WebRTC flags.  chrome-sandbox loses its setuid bit:
# the browser runs with --no-sandbox, so the helper is never used.
# ---------------------------------------------------------------------------
ARG BRAVE_VERSION=1.100.59
ARG BRAVE_SHA256=54ef4f65ba3b6fa6ed767820e005d606196fc9b78b65cc6da68cfea2eb7c0a75
RUN set -eux; \
    file="brave-browser-${BRAVE_VERSION}-linux-amd64.zip"; \
    curl -fsSL --retry 5 -o "/tmp/${file}" \
        "https://github.com/brave/brave-browser/releases/download/v${BRAVE_VERSION}/${file}"; \
    printf '%s  %s\n' "${BRAVE_SHA256}" "/tmp/${file}" | sha256sum -c -; \
    rm -rf /opt/brave; \
    mkdir -p /opt/brave; \
    bsdtar -xf "/tmp/${file}" -C /opt/brave; \
    rm -f "/tmp/${file}"; \
    test -x /opt/brave/brave; \
    chmod 0755 /opt/brave/chrome-sandbox; \
    printf '%s\n' \
        '#!/bin/sh' \
        '# The Chromium sandbox needs user namespaces, which plain Docker blocks.' \
        '# --no-zygote is required when unprivileged user namespaces are blocked.' \
        '# Internet access must go through the embedded mihomo listener.' \
        '# --lang is derived from LANG (de_DE.UTF-8 -> de-DE); disabling non-proxied UDP' \
        '# stops WebRTC from leaking the container or host address.' \
        'lang_tag="$(printf "%s" "${LANG%%[.@]*}" | tr _ -)"' \
        'export CHROME_VERSION_EXTRA=stable' \
        'exec /opt/brave/brave \' \
        '    --no-sandbox --no-zygote --ozone-platform-hint=auto \' \
        '    --proxy-server=http://127.0.0.1:7890 \' \
        '    --lang="${lang_tag}" \' \
        '    --force-webrtc-ip-handling-policy=disable_non_proxied_udp \' \
        '    "$@"' \
        > /usr/local/bin/brave; \
    chmod 755 /usr/local/bin/brave; \
    printf '%s\n' \
        '[Desktop Entry]' \
        'Version=1.0' \
        'Type=Application' \
        'Name=Brave' \
        'GenericName=Web Browser' \
        'Comment=Access the Internet' \
        'Exec=/usr/local/bin/brave %U' \
        'Icon=/opt/brave/product_logo_256.png' \
        'StartupWMClass=brave-browser' \
        'Terminal=false' \
        'Categories=Network;WebBrowser;' \
        'MimeType=text/html;application/xhtml+xml;x-scheme-handler/http;x-scheme-handler/https;' \
        > /usr/share/applications/brave-browser.desktop

# Brave reads managed policies from /etc/brave/policies/managed.  They take
# precedence over command-line flags and user settings, so the browser UI
# cannot change them.  The proxy also covers DNS (the HTTP CONNECT proxy
# receives hostnames), WebRTC may not send UDP past the proxy, DNS over HTTPS
# is off and geolocation is denied, as in the Firefox policy above.  Private
# windows with Tor are disabled: Tor would try to reach its relays directly,
# which the egress firewall blocks anyway.  The warning bar about the
# --no-sandbox flag is hidden: in this container the flag is expected.
RUN set -eux; \
    mkdir -p /etc/brave/policies/managed; \
    printf '%s\n' \
        '{' \
        '  "ProxySettings": {' \
        '    "ProxyMode": "fixed_servers",' \
        '    "ProxyServer": "http://127.0.0.1:7890",' \
        '    "ProxyBypassList": "localhost;127.0.0.1;[::1]"' \
        '  },' \
        '  "DnsOverHttpsMode": "off",' \
        '  "WebRtcIPHandling": "disable_non_proxied_udp",' \
        '  "DefaultGeolocationSetting": 2,' \
        '  "TorDisabled": true,' \
        '  "CommandLineFlagSecurityWarningsEnabled": false' \
        '}' \
        > /etc/brave/policies/managed/codespace-flower.json; \
    chmod 0755 /etc/brave /etc/brave/policies /etc/brave/policies/managed; \
    chmod 0644 /etc/brave/policies/managed/codespace-flower.json

# ---------------------------------------------------------------------------
# Claude Code
#
# Node.js and npm come from the Manjaro repositories.  The package database
# is refreshed in this layer (-Syu): the layers above may come from the build
# cache, and their database can name package files that the mirrors no
# longer have.  The npm package needs Node.js 22 or newer.
#
# `@anthropic-ai/claude-code` installs Anthropic's native binary through a
# per-platform optional dependency, and its postinstall step links it into
# place.  npm 12 skips postinstall steps by default, so the step is run by
# hand when `claude` does not start after the install.  The registries in
# CODESPACE_FLOWER_NPM_REGISTRIES are tried in order; the first one that installs
# the package wins.  Changing CODESPACE_FLOWER_CODE_VERSION (a version number,
# "latest" or "stable") rebuilds this layer with that version.
#
# The global npm directory belongs to root, so Claude Code cannot update
# itself; DISABLE_AUTOUPDATER keeps it from trying.  Update Claude Code by
# rebuilding the image.
# ---------------------------------------------------------------------------
ARG CODESPACE_FLOWER_CODE_VERSION=latest
ARG CODESPACE_FLOWER_NPM_REGISTRIES="https://registry.npmjs.org https://registry.npmmirror.com"
ENV DISABLE_AUTOUPDATER=1
RUN set -eux; \
    pacman -Syu --noconfirm --needed nodejs npm; \
    node -e 'process.exit(Number(process.versions.node.split(".")[0]) < 22 ? 1 : 0)'; \
    ok=0; \
    for registry in ${CODESPACE_FLOWER_NPM_REGISTRIES}; do \
        if npm install -g --registry="${registry}" \
            "@anthropic-ai/claude-code@${CODESPACE_FLOWER_CODE_VERSION}"; then \
            ok=1; break; \
        fi; \
        echo "npm install from ${registry} failed, trying the next registry"; \
    done; \
    [ "$ok" = 1 ]; \
    if ! claude --version; then \
        node "$(npm root -g)/@anthropic-ai/claude-code/install.cjs"; \
    fi; \
    claude --version; \
    npm cache clean --force; \
    rm -rf /root/.npm /root/.claude /root/.claude.json

# ---------------------------------------------------------------------------
# Desktop user matching the host UID/GID
#
# The Manjaro base image already ships a "builder" user with UID 1000.  Remove
# it so it cannot shadow the real desktop account (which usually uses UID 1000).
# ---------------------------------------------------------------------------
RUN set -eux; \
    groupadd -f wheel; \
    groupadd -f video; \
    groupadd -f render; \
    groupadd -f audio; \
    groupadd -f input; \
    groupmod -o -g "${VIDEO_GID}" video; \
    groupmod -o -g "${RENDER_GID}" render; \
    groupmod -o -g "${AUDIO_GID}" audio; \
    groupmod -o -g "${INPUT_GID}" input; \
    userdel -r builder 2>/dev/null || true; \
    groupdel builder 2>/dev/null || true; \
    groupadd -o -g "${USER_GID}" "${USERNAME}"; \
    useradd -o -m -u "${USER_UID}" -g "${USER_GID}" \
        -G wheel,video,render,audio,input -s /bin/bash "${USERNAME}"; \
    printf '%s ALL=(ALL) NOPASSWD: ALL\n' "${USERNAME}" \
        > "/etc/sudoers.d/90-${USERNAME}"; \
    chmod 440 "/etc/sudoers.d/90-${USERNAME}"

# ---------------------------------------------------------------------------
# Embedded mihomo
#
# mihomo listens on container loopback (mixed-port 7890) and sends every
# connection to the host's SOCKS5 proxy.  /etc/mihomo/config.yaml is a
# template; at start the entrypoint fills in HOST_PROXY_PORT (set in
# compose.yml) and forwards container 127.0.0.1:HOST_PROXY_PORT to the same
# port on the host.  No ports are published and the container is not attached
# to any other container's network.  COPY keeps the file modes of the build
# context, so the template is made world-readable explicitly: the entrypoint
# runs as the unprivileged container user.
# ---------------------------------------------------------------------------
COPY --from=mihomo /mihomo /usr/local/bin/mihomo
COPY container/mihomo/config.yaml /etc/mihomo/config.yaml
COPY container/mihomo/entrypoint.sh /usr/local/bin/codespace-flower-entrypoint

RUN set -eux; \
    pacman -S --noconfirm --needed socat; \
    chmod 0755 /usr/local/bin/mihomo /usr/local/bin/codespace-flower-entrypoint; \
    chmod 0755 /etc/mihomo; \
    chmod 0644 /etc/mihomo/config.yaml; \
    mkdir -p /var/lib/mihomo; \
    chown "${USER_UID}:${USER_GID}" /var/lib/mihomo

# Locale used by Qt/GTK applications and the system timezone.
RUN set -eux; \
    sed -i "s/^#${LANG} /${LANG} /" /etc/locale.gen; \
    grep -q "^${LANG} " /etc/locale.gen; \
    locale-gen
RUN set -eux; \
    test -f "/usr/share/zoneinfo/${TZ}"; \
    ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime; \
    printf '%s\n' "${TZ}" > /etc/timezone; \
    printf 'LANG=%s\nLC_ALL=%s\n' "${LANG}" "${LC_ALL}" > /etc/locale.conf

# Proxy variables for every user, root included.  Compose sets them for the
# container and for each `docker exec`; the files below keep them wherever
# the environment is reset, all built from the one list in `vars`:
#   /etc/environment                      pam_env: su, su - and other PAM logins
#   /etc/profile.d/99-codespace-flower-proxy.sh  login shells, including sudo -i
#   /etc/sudoers.d/10-codespace-flower-proxy     env_keep: sudo would drop them
# HTTP(S)_PROXY is an HTTP proxy URL and ALL_PROXY a SOCKS5 one (remote DNS);
# both name the same mihomo mixed port.
RUN set -eux; \
    http="http://127.0.0.1:7890"; \
    socks="socks5h://127.0.0.1:7890"; \
    direct="localhost,127.0.0.1,::1"; \
    vars="ALL_PROXY=$socks all_proxy=$socks HTTP_PROXY=$http HTTPS_PROXY=$http"; \
    vars="$vars http_proxy=$http https_proxy=$http NO_PROXY=$direct no_proxy=$direct"; \
    profile=/etc/profile.d/99-codespace-flower-proxy.sh; \
    sudoers=/etc/sudoers.d/10-codespace-flower-proxy; \
    : > "$profile"; \
    names=""; \
    for var in $vars; do \
        printf '%s\n' "$var" >> /etc/environment; \
        printf 'export %s="%s"\n' "${var%%=*}" "${var#*=}" >> "$profile"; \
        names="$names ${var%%=*}"; \
    done; \
    chmod 0644 "$profile" /etc/environment; \
    printf 'Defaults env_keep += "%s"\n' "${names# }" > "$sudoers"; \
    chmod 0440 "$sudoers"; \
    visudo -cf "$sudoers"

WORKDIR /home/${USERNAME}

# ---------------------------------------------------------------------------
# Version stamp
#
# codespace-flower.sh passes the project version (the VERSION file) and the
# git commit.  They become OCI labels on the image, which every container
# created from it inherits, and /etc/codespace-flower-release inside it.  This
# stays the last step, so a new version or commit rebuilds only these layers.
# ---------------------------------------------------------------------------
ARG CODESPACE_FLOWER_VERSION=dev
ARG CODESPACE_FLOWER_REVISION=unknown
LABEL org.opencontainers.image.title="codespace-flower" \
      org.opencontainers.image.description="Manjaro KDE desktop with Claude Desktop and Claude Code" \
      org.opencontainers.image.version="${CODESPACE_FLOWER_VERSION}" \
      org.opencontainers.image.revision="${CODESPACE_FLOWER_REVISION}" \
      org.opencontainers.image.source="https://github.com/ferrobit/claude-cage" \
      org.opencontainers.image.licenses="MIT"
RUN set -eux; \
    { \
        printf 'NAME=codespace-flower\n'; \
        printf 'VERSION=%s\n' "${CODESPACE_FLOWER_VERSION}"; \
        printf 'REVISION=%s\n' "${CODESPACE_FLOWER_REVISION}"; \
        printf 'CLAUDE_CODE=%s\n' "$(claude --version 2>/dev/null | head -n 1)"; \
    } > /etc/codespace-flower-release; \
    chmod 0644 /etc/codespace-flower-release; \
    rm -rf /root/.claude /root/.claude.json

# Start the embedded proxy helpers, then the long-lived desktop-session
# command.  GUI programs are launched with docker exec by the host script.
ENTRYPOINT ["/usr/local/bin/codespace-flower-entrypoint"]
CMD ["sleep", "infinity"]
