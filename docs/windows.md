# claude-cage on Windows

`windows/claude-cage.ps1` installs and launches claude-cage on Windows 10
version 1903 (build 18362) or newer and on Windows 11, x86-64 only.

## Quick start

1. Get the project folder onto a local drive (`git clone` or a ZIP).
2. Double-click `windows\install.cmd`, or run in PowerShell:

   ```powershell
   powershell -ExecutionPolicy Bypass -File windows\claude-cage.ps1
   ```

3. Confirm the User Account Control prompts. If Windows asks for a restart,
   restart: the installation continues by itself after you sign in.
4. Wait for the image build (the first one takes a long time).
5. Start **Start menu → claude-cage → Claude Desktop**.

Run the installer again at any time to update: it copies the project into
WSL again, rebuilds the image and recreates the shortcuts.

## What the installer does

| Step | Details | Needs administrator |
|---|---|---|
| Check the system | build ≥ 18362; on 1903/1909 revision ≥ 1049 (KB4566116); x86-64; hardware virtualization | no |
| Windows features | `Microsoft-Windows-Subsystem-Linux` and `VirtualMachinePlatform` through `dism.exe`; restart when Windows asks for it | yes (UAC) |
| WSL 2 | build ≥ 19044: `wsl --update` (current WSL with WSLg); older builds: the standalone WSL 2 kernel package | yes (UAC) |
| WSL distribution | Ubuntu 24.04 root file system from `cloud-images.ubuntu.com`, checked against `SHA256SUMS`, imported as `claude-cage` into `%LOCALAPPDATA%\claude-cage\wsl` | no |
| Provisioning | `windows/wsl-setup.sh`: Linux user with UID 1000, `wsl.conf` (default user, systemd), Docker Engine and the Compose plugin from `download.docker.com`, a copy of the project in `/opt/claude-cage` with LF line endings | no (root inside WSL only) |
| Display | WSLg when it is available; otherwise VcXsrv (`winget install marha.VcXsrv`) | no |
| Firewall | one inbound rule, TCP proxy port (and 6000 for VcXsrv), only from the WSL network adapter | yes (UAC) |
| Image and container | `claude-cage.sh build` and `up` inside WSL | no |
| Start menu | folder **claude-cage**: Claude Desktop, Firefox, Brave, Dolphin, Konsole, Kate, Shell, Stop claude-cage; icons are taken from the image | no |

Administrator rights are requested only for the three marked steps. All
other steps run as the current user, because WSL distributions are
registered per user.

The installer does **not** use Docker Desktop. Docker Engine runs inside the
dedicated WSL distribution, so it works on every supported Windows 10 build,
does not need a Docker Desktop licence and does not interfere with an
existing Docker Desktop installation.

## Mirrors and the speed check

Before anything is downloaded, the installer probes every source of every
download: each one fetches up to 1 MB of a real file within 6 seconds. The
sources that answer are ranked by measured speed and tried fastest first;
an interrupted download resumes from where it stopped, also from another
mirror of the same file and in a later run.

| Download | Sources (first = official) | Integrity |
|---|---|---|
| Ubuntu 24.04 WSL image | cloud-images.ubuntu.com and 4 mirrors; releases.ubuntu.com (`ubuntu-24.04.x-wsl-amd64.wsl`) and 6 mirrors | `SHA256SUMS`, taken from the official site first |
| WSL 2 kernel (Windows 10 before 21H2) | Microsoft's blob storage, `aka.ms` short link | no checksum is published; the package is signed by Microsoft, the installer does not check it |
| Ubuntu packages (apt, inside WSL) | archive.ubuntu.com and 7 mirrors | apt signatures |
| Docker Engine (apt, inside WSL) | download.docker.com and 4 mirrors; Ubuntu's `docker.io` as the last resort | key accepted only with Docker's fingerprint `9DC8 5822 9FC7 DD38 854A E2D8 8D81 803C 0EBF CD88` |
| Docker Hub (image build) | `mirror.gcr.io` and 2 more pull-through mirrors, ranked by response time; Docker Hub itself as fallback | image digests |
| Image build (`compose.dockerfile`) | Manjaro mirrors, AUR, GitHub (Brave), npm registries (Claude Code), Docker Hub | only checked and reported: they are fixed in the Dockerfile |

The full lists are in `windows/mirrors.ps1`. Check the sources without
installing anything:

```powershell
.\windows\claude-cage.ps1 mirrors
```

Use your own source instead of the probe (one URL or a space-separated
list, in PowerShell before the installer):

```powershell
$env:CLAUDE_CAGE_UBUNTU_URL = 'https://mirror.example/ubuntu-24.04.5-wsl-amd64.wsl'
$env:CLAUDE_CAGE_APT_MIRROR = 'http://mirror.example/ubuntu'
$env:CLAUDE_CAGE_DOCKER_REPO = 'https://mirror.example/docker-ce/linux/ubuntu'
$env:CLAUDE_CAGE_REGISTRY_MIRRORS = 'https://mirror.gcr.io'
```

The Ubuntu WSL image is not distributed through BitTorrent: Canonical
publishes torrents only for the desktop and server ISO images. A file
downloaded by any other means can be put into
`%LOCALAPPDATA%\claude-cage\cache\ubuntu-wsl-rootfs.tar.gz`; it is used when
its SHA-256 matches one of the official checksums.

## The proxy

The container still has exactly one way out: the SOCKS5 proxy on
`HOST_PROXY_PORT` (default `7800`). On Windows the proxy runs on Windows, and
the container reaches it through the WSL virtual network:

- the proxy must listen on the WSL network adapter or on all addresses
  (`0.0.0.0`), not only on `127.0.0.1`;
- the installer adds a firewall rule for that port, limited to the WSL
  adapter;
- `host.docker.internal` inside the container points to the Windows side of
  the WSL network (the default gateway of the WSL VM).

Another port: set `HOST_PROXY_PORT` in Windows (it is passed to WSL), or put
`HOST_PROXY_PORT=1080` into the project's `.env` file, then run the installer
again so the firewall rule is updated.

WSL in **mirrored** networking mode (`networkingMode=mirrored` in
`.wslconfig`) has no separate Windows address. In that case write the
address of the proxy into `~/.config/claude-cage/wsl.env` inside WSL:

```sh
CLAUDE_CAGE_PROXY_HOST=192.168.1.10
```

## Commands

```powershell
.\windows\claude-cage.ps1 install           # install or update (default)
.\windows\claude-cage.ps1 mirrors           # probe all download sources, install nothing
.\windows\claude-cage.ps1 start             # start the container
.\windows\claude-cage.ps1 stop              # stop and remove the container
.\windows\claude-cage.ps1 shell             # bash inside the container
.\windows\claude-cage.ps1 cage --up claude-code   # Claude Code in this console
.\windows\claude-cage.ps1 launch claude     # claude, firefox, brave, dolphin, konsole, kate
.\windows\claude-cage.ps1 cage logs         # any claude-cage.sh command
.\windows\claude-cage.ps1 uninstall         # remove shortcuts and the firewall rule
.\windows\claude-cage.ps1 uninstall -RemoveDistro   # also delete the WSL distribution
```

`-Yes` answers every question with yes (unattended install, including the
restart).

## Files

| Location | Contents |
|---|---|
| `%LOCALAPPDATA%\claude-cage\wsl` | virtual disk of the WSL distribution: image, container home, Docker data |
| `%LOCALAPPDATA%\claude-cage\install.log` | log of the last installations |
| `%LOCALAPPDATA%\claude-cage\launch.vbs` | starts applications without a console window |
| `%USERPROFILE%\Codespace` | the hand-off folder: `~/Codespace` in the container |
| Start menu `claude-cage` | shortcuts |

The container home (`~/.config/codespace/home`) stays inside the WSL
distribution, see [container-home.md](container-home.md).

## Differences from a Linux host

- `windows/compose.wsl.yml` is applied on top of `compose.yml`: it removes
  `/dev/dri` and the system D-Bus socket and mounts the WSLg X11, Wayland
  and PulseAudio sockets instead of the host's.
- Rendering is done in software; GPU acceleration through WSLg is not set up.
- Without WSLg (Windows 10 before 21H2) there is no sound, and the X server
  is VcXsrv started with `-ac` (no X access control), reachable only from
  the WSL adapter through the firewall rule.
- An application shortcut keeps a hidden `wsl.exe` running while the
  application is open. When every application is closed, WSL may stop the
  distribution after a while; the next shortcut starts it and the container
  again.

## Troubleshooting

| Symptom | What to do |
|---|---|
| `WSL 2 requires an update to its kernel component` | run the installer again; on Windows 10 before 21H2 it installs the kernel package |
| `Please enable the Virtual Machine Platform` / error `0x80370102` / `HCS_E_HYPERV_NOT_INSTALLED` | the Windows hypervisor is not running. The installer checks this before importing the distribution, switches `hypervisorlaunchtype` back to `auto` if it was off, and prints the cause: VT-x / AMD-V off in UEFI/BIOS, or Windows running in a VM without nested virtualization (with the setting to change for KVM/QEMU, VirtualBox, VMware, Hyper-V or Parallels) |
| No window appears | `.\windows\claude-cage.ps1 cage logs`; without WSLg check that VcXsrv is running |
| No internet inside the container | check that the proxy listens on the WSL adapter: `.\windows\claude-cage.ps1 cage run curl -sS https://ifconfig.me` |
| A download is very slow | `.\windows\claude-cage.ps1 mirrors` shows the speed of every source; set one of the `CLAUDE_CAGE_*` variables above to a faster mirror |
| Docker does not start | `wsl -d claude-cage -u root -- cat /var/log/dockerd.log` (WSL without systemd) or `journalctl -u docker` |
