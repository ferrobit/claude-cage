# Download sources of the codespace-flower Windows installer and the probe that
# picks the fastest of them.  Dot-sourced by codespace-flower.ps1.
#
# Every download has a list of equivalent sources.  Before anything is
# downloaded, each source fetches a short piece of a real file (at most
# $ProbeBytes within $ProbeSeconds); sources that answer are ranked by
# measured speed and tried in that order.  Checksums always come from the
# official site first and from a mirror only when the official site does not
# answer.
#
# Overrides (environment variables, one URL or a space-separated list):
#   CODESPACE_FLOWER_UBUNTU_URL         full URL of a WSL root file system (.tar.gz/.wsl)
#   CODESPACE_FLOWER_APT_MIRROR         Ubuntu archive mirror, e.g. http://mirror.example/ubuntu
#   CODESPACE_FLOWER_DOCKER_REPO        Docker apt repository, e.g. https://mirror.example/docker-ce/linux/ubuntu
#   CODESPACE_FLOWER_REGISTRY_MIRRORS   Docker Hub registry mirrors, e.g. https://mirror.gcr.io

$ProbeBytes = 1048576
$ProbeSeconds = 6

# Ubuntu 24.04 WSL root file system, published in two layouts with the same
# contents: cloud-images.ubuntu.com (fixed file name) and releases.ubuntu.com
# (versioned .wsl file).  Both are tar.gz archives that `wsl --import` reads.
$UbuntuCloudFile = 'ubuntu-noble-wsl-amd64-24.04lts.rootfs.tar.gz'
$UbuntuCloudSources = @(
    'https://cloud-images.ubuntu.com/wsl/releases/24.04/current',
    'https://cassini.mirrorservice.org/sites/cloud-images.ubuntu.com/wsl/releases/24.04/current',
    'https://ftp.kaist.ac.kr/ubuntu-cloud-image/wsl/releases/24.04/current',
    'https://free.nchc.org.tw/ubuntu-cloud-images/wsl/releases/24.04/current',
    'https://mirrors.tuna.tsinghua.edu.cn/ubuntu-cloud-images/wsl/releases/24.04/current'
)
$UbuntuReleasePattern = '^ubuntu-24\.04(\.\d+)*-wsl-amd64\.wsl$'
$UbuntuReleaseSources = @(
    'https://releases.ubuntu.com/noble',
    'https://mirror.yandex.ru/ubuntu-releases/noble',
    'https://ftp.halifax.rwth-aachen.de/ubuntu-releases/noble',
    'https://mirrors.mit.edu/ubuntu-releases/noble',
    'https://mirror.cs.princeton.edu/pub/mirrors/ubuntu-releases/noble',
    'https://download.nus.edu.sg/mirror/ubuntu-releases/noble',
    'https://mirrors.tuna.tsinghua.edu.cn/ubuntu-releases/noble'
)

# Standalone WSL 2 kernel for Windows 10 builds before 21H2.  Microsoft
# publishes it in one place only; the short link resolves to the same file
# through another CDN path.
$KernelMsiSources = @(
    'https://wslstorestorage.blob.core.windows.net/wslblob/wsl_update_x64.msi',
    'https://aka.ms/wsl2kernelmsix64'
)

# Ubuntu archive for apt inside WSL.  The probe file is the main package
# index of noble (a few MB), so the measured speed is close to real use.
$AptProbePath = 'dists/noble/main/binary-amd64/Packages.gz'
$AptSources = @(
    'http://archive.ubuntu.com/ubuntu',
    'http://mirror.yandex.ru/ubuntu',
    'http://ftp.halifax.rwth-aachen.de/ubuntu',
    'http://mirrors.mit.edu/ubuntu',
    'http://mirror.math.princeton.edu/pub/ubuntu',
    'http://mirrors.tuna.tsinghua.edu.cn/ubuntu',
    'http://mirrors.ustc.edu.cn/ubuntu',
    'http://ftp.kaist.ac.kr/ubuntu'
)

# Docker Engine apt repository.  The signing key is always checked against
# Docker's published fingerprint inside WSL, so a mirror cannot swap it.
$DockerProbePath = 'dists/noble/stable/binary-amd64/Packages'
$DockerSources = @(
    'https://download.docker.com/linux/ubuntu',
    'https://mirror.yandex.ru/mirrors/docker',
    'https://mirrors.aliyun.com/docker-ce/linux/ubuntu',
    'https://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/ubuntu',
    'https://mirrors.ustc.edu.cn/docker-ce/linux/ubuntu'
)

# Docker Hub pull-through mirrors for the image build (metacubex/mihomo,
# manjarolinux/base).  Docker tries them in order and falls back to Docker
# Hub itself.  Only the response time of /v2/ can be measured without
# credentials, so they are ranked by that.
$RegistrySources = @(
    'https://mirror.gcr.io',
    'https://dockerhub.timeweb.cloud',
    'https://docker.m.daocloud.io'
)
$DockerHubProbe = 'https://registry-1.docker.io/v2/'

# Sources used by compose.dockerfile itself.  They are fixed in the
# Dockerfile, so the probe only reports them.
$BuildSources = @(
    @('Manjaro mirror (RWTH Aachen)', 'https://ftp.halifax.rwth-aachen.de/manjaro/stable/core/x86_64/core.db'),
    @('Manjaro mirror (23M)', 'https://mirror.23m.com/manjaro/stable/core/x86_64/core.db'),
    @('Manjaro mirror (TUNA)', 'https://mirrors.tuna.tsinghua.edu.cn/manjaro/stable/core/x86_64/core.db'),
    @('AUR (arc-kde-git, claude-desktop)', 'https://aur.archlinux.org/claude-desktop.git/info/refs?service=git-upload-pack'),
    @('GitHub releases (Brave)', 'brave'),
    @('npm registry (Claude Code)', 'https://registry.npmjs.org/@anthropic-ai%2fclaude-code-linux-x64'),
    @('npm mirror npmmirror (Claude Code)', 'https://registry.npmmirror.com/@anthropic-ai%2fclaude-code-linux-x64'),
    @('Docker Hub', $DockerHubProbe)
)

function Get-Curl {
    return (Join-Path $env:SystemRoot 'System32\curl.exe')
}

function Split-Override([string]$Value) {
    return @($Value -split '\s+' | Where-Object { $_ -ne '' })
}

# Fetch at most $Bytes of $Url within $Seconds and report what arrived.
# `-w` is printed even when curl stops at the time limit (exit code 28), so
# a slow source still gets a speed value.
function Measure-Source([string]$Url, [int]$Bytes = $ProbeBytes, [int]$Seconds = $ProbeSeconds) {
    $ErrorActionPreference = 'Continue'
    $format = '%{http_code} %{size_download} %{time_total} %{speed_download}'
    $output = & (Get-Curl) -s -L -o NUL -r "0-$($Bytes - 1)" --connect-timeout 4 -m $Seconds `
        -w $format $Url 2>$null
    $fields = @("$output".Trim() -split '\s+')
    $result = [pscustomobject]@{
        Url = $Url
        Code = 0
        Bytes = 0
        Seconds = [double]$Seconds
        Speed = 0.0
        Ok = $false
    }
    if ($fields.Count -ge 4) {
        $culture = [Globalization.CultureInfo]::InvariantCulture
        $result.Code = [int]$fields[0]
        $result.Bytes = [long][double]::Parse($fields[1], $culture)
        $result.Seconds = [double]::Parse($fields[2], $culture)
        $result.Speed = [double]::Parse($fields[3], $culture)
    }
    return $result
}

function Format-Speed([double]$Speed) {
    if ($Speed -ge 1048576) {
        return ('{0:N1} MB/s' -f ($Speed / 1048576))
    }
    return ('{0:N0} KB/s' -f ($Speed / 1024))
}

# Probe every URL in turn, print a table and return the working URLs, the
# fastest first.  With -Latency the sources are ranked by response time
# instead of throughput, and HTTP 401 counts as an answer (registries).
function Select-Sources([string]$Title, [string[]]$Urls, [switch]$Latency) {
    Write-Step "checking $Title ($($Urls.Count) sources, up to $($Urls.Count * $ProbeSeconds) s)"
    $results = @()
    foreach ($url in $Urls) {
        # The address is shown before the probe, so a slow source is visible
        # while it is being measured.
        Write-Host "    $url ... " -NoNewline
        if ($Latency) {
            $probe = Measure-Source -Url $url -Bytes 4096 -Seconds $ProbeSeconds
            $probe.Ok = ($probe.Code -eq 200 -or $probe.Code -eq 401)
        } else {
            $probe = Measure-Source -Url $url
            $probe.Ok = (($probe.Code -eq 200 -or $probe.Code -eq 206) -and $probe.Bytes -gt 0)
        }
        if ($probe.Ok -and $Latency) {
            $status = '{0,6:N0} ms' -f ($probe.Seconds * 1000)
        } elseif ($probe.Ok) {
            $status = '{0,10}' -f (Format-Speed $probe.Speed)
        } elseif ($probe.Code -ne 0) {
            $status = "  HTTP $($probe.Code)"
        } else {
            $status = '  no answer'
        }
        Write-Host $status.Trim()
        $results += $probe
    }
    $working = @($results | Where-Object { $_.Ok })
    if ($Latency) {
        $working = @($working | Sort-Object -Property Seconds)
    } else {
        $working = @($working | Sort-Object -Property Speed -Descending)
    }
    return @($working | ForEach-Object { $_.Url })
}

# Download a small text file (checksum lists) from the first source that
# answers.  Returns the text and the URL it came from.
function Get-FirstText([string[]]$Urls) {
    $ErrorActionPreference = 'Continue'
    foreach ($url in $Urls) {
        Write-Host "    $url ... " -NoNewline
        $text = & (Get-Curl) -fsSL --connect-timeout 5 -m 20 $url 2>$null
        if ($LASTEXITCODE -eq 0 -and $text) {
            Write-Host 'ok'
        } else {
            Write-Host "failed (curl exit code $LASTEXITCODE)"
        }
        if ($LASTEXITCODE -eq 0 -and $text) {
            return [pscustomobject]@{ Text = ($text -join "`n"); Url = $url }
        }
    }
    return $null
}

function Get-SumsEntries([string]$Text) {
    $result = @{}
    foreach ($line in ($Text -split "`n")) {
        if ($line -match '^([0-9a-fA-F]{64})\s+\*?(\S+)\s*$') {
            $result[$Matches[2]] = $Matches[1].ToLowerInvariant()
        }
    }
    return $result
}

# ubuntu-24.04.5-wsl-amd64.wsl -> 24.04.5 (24.04 -> 24.04.0) for sorting.
function Get-UbuntuVersion([string]$Name) {
    $text = ($Name -replace '^ubuntu-', '') -replace '-wsl.*$', ''
    if ($text -notmatch '\.\d+\.\d+$') {
        $text = "$text.0"
    }
    return [version]$text
}

# Resolve the Ubuntu root file system: the candidate URLs with the expected
# SHA-256 of each, ranked by the probe.
function Resolve-UbuntuImage {
    $candidates = @()
    $hashes = @{}
    $override = @(Split-Override $env:CODESPACE_FLOWER_UBUNTU_URL)
    $cloud = Get-FirstText ($UbuntuCloudSources | ForEach-Object { "$_/SHA256SUMS" })
    if ($cloud) {
        $entries = Get-SumsEntries $cloud.Text
        if ($entries.ContainsKey($UbuntuCloudFile)) {
            Write-Step "checksums: $($cloud.Url)"
            foreach ($base in $UbuntuCloudSources) {
                $candidates += "$base/$UbuntuCloudFile"
                $hashes["$base/$UbuntuCloudFile"] = $entries[$UbuntuCloudFile]
            }
        }
    }
    $release = Get-FirstText ($UbuntuReleaseSources | ForEach-Object { "$_/SHA256SUMS" })
    if ($release) {
        $entries = Get-SumsEntries $release.Text
        $names = @($entries.Keys | Where-Object { $_ -match $UbuntuReleasePattern } |
            Sort-Object -Property { Get-UbuntuVersion $_ } -Descending)
        if ($names.Count -gt 0) {
            Write-Step "checksums: $($release.Url) ($($names[0]))"
            foreach ($base in $UbuntuReleaseSources) {
                $candidates += "$base/$($names[0])"
                $hashes["$base/$($names[0])"] = $entries[$names[0]]
            }
        }
    }
    foreach ($url in $override) {
        $name = ($url -split '/')[-1]
        $known = @($hashes.Keys | Where-Object { ($_ -split '/')[-1] -eq $name })
        if ($known.Count -gt 0) {
            $hashes[$url] = $hashes[$known[0]]
        } else {
            $hashes[$url] = ''
        }
    }
    if ($override.Count -gt 0) {
        $candidates = $override + $candidates
    }
    if ($candidates.Count -eq 0) {
        Stop-WithError 'no Ubuntu WSL checksum list could be downloaded from any source'
    }
    $ranked = @(Select-Sources -Title 'Ubuntu 24.04 WSL image' -Urls $candidates)
    if ($ranked.Count -eq 0) {
        Stop-WithError 'no source of the Ubuntu WSL image answered; check the internet connection'
    }
    return @($ranked | ForEach-Object { [pscustomobject]@{ Url = $_; Hash = $hashes[$_] } })
}

# Rank the sources used inside WSL and by the build, and write the choice to
# a file that wsl-setup.sh reads.
function Write-MirrorChoice([string]$Target) {
    $apt = @(Split-Override $env:CODESPACE_FLOWER_APT_MIRROR)
    if ($apt.Count -eq 0) {
        $apt = @(Select-Sources -Title 'Ubuntu package archive (apt)' `
            -Urls ($AptSources | ForEach-Object { "$_/$AptProbePath" }) |
            ForEach-Object { $_.Substring(0, $_.Length - $AptProbePath.Length - 1) })
    }
    $docker = @(Split-Override $env:CODESPACE_FLOWER_DOCKER_REPO)
    if ($docker.Count -eq 0) {
        $docker = @(Select-Sources -Title 'Docker Engine packages' `
            -Urls ($DockerSources | ForEach-Object { "$_/$DockerProbePath" }) |
            ForEach-Object { $_.Substring(0, $_.Length - $DockerProbePath.Length - 1) })
    }
    $registry = @(Split-Override $env:CODESPACE_FLOWER_REGISTRY_MIRRORS)
    if ($registry.Count -eq 0) {
        $registry = @(Select-Sources -Title 'Docker Hub mirrors' -Latency `
            -Urls ($RegistrySources | ForEach-Object { "$_/v2/" }) |
            ForEach-Object { $_.Substring(0, $_.Length - 4) })
    }
    if ($apt.Count -eq 0) {
        Write-Warn 'no Ubuntu archive mirror answered; apt keeps its default'
    }
    if ($docker.Count -eq 0) {
        Write-Warn 'no Docker repository answered; Ubuntu''s docker.io package is used instead'
    }
    $lines = @(
        '# Written by codespace-flower windows\codespace-flower.ps1 (fastest first).',
        "APT_MIRRORS='$($apt -join ' ')'",
        "DOCKER_REPOS='$($docker -join ' ')'",
        "REGISTRY_MIRRORS='$($registry -join ' ')'"
    )
    [IO.File]::WriteAllText($Target, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
}

# Report the sources that compose.dockerfile uses; they cannot be switched
# from here, so a slow one is only a warning.
function Test-BuildSources([string]$Dockerfile) {
    Write-Step ("checking the sources used by the image build " +
        "($($BuildSources.Count) sources, up to $($BuildSources.Count * $ProbeSeconds) s)")
    $brave = 'https://github.com/brave/brave-browser/releases'
    if ((Test-Path $Dockerfile) -and
        ((Get-Content -Raw $Dockerfile) -match '(?m)^ARG BRAVE_VERSION=(\S+)')) {
        $brave = "$brave/download/v$($Matches[1])/brave-browser-$($Matches[1])-linux-amd64.zip"
    }
    foreach ($entry in $BuildSources) {
        $title, $url = $entry
        if ($url -eq 'brave') {
            $url = $brave
        }
        Write-Host "    $title ... " -NoNewline
        if ($url -eq $DockerHubProbe) {
            $probe = Measure-Source -Url $url -Bytes 4096
            $ok = ($probe.Code -eq 200 -or $probe.Code -eq 401)
            $status = '{0,6:N0} ms' -f ($probe.Seconds * 1000)
        } else {
            $probe = Measure-Source -Url $url
            $ok = ($probe.Code -ge 200 -and $probe.Code -lt 400 -and $probe.Bytes -gt 0)
            $status = '{0,10}' -f (Format-Speed $probe.Speed)
        }
        if (-not $ok) {
            $status = '  no answer'
            if ($probe.Code -ne 0) {
                $status = "  HTTP $($probe.Code)"
            }
        }
        Write-Host $status.Trim()
        if (-not $ok) {
            Write-Warn "$title is not reachable; the image build will fail at that step"
        } elseif ($url -ne $DockerHubProbe -and $probe.Bytes -lt $ProbeBytes -and
            $probe.Seconds -ge ($ProbeSeconds - 1)) {
            Write-Warn "$title is slow; the image build will take long"
        }
    }
}

# Download one of $Urls to $Target with resume support; on failure try the
# next source.  The partial file is named after the remote file name, so it
# is resumed from any mirror of the same file (and in a later run), but
# never mixed with a different file.  The caller verifies the checksum.
function Invoke-DownloadAny([string[]]$Urls, [string]$Target) {
    foreach ($url in $Urls) {
        $partial = "$Target.$((($url -split '\?')[0] -split '/')[-1]).partial"
        Write-Step "downloading $url"
        $code = Invoke-Native -FilePath (Get-Curl) -ArgumentList @('-fL', '-C', '-', '--retry', '3',
            '--retry-delay', '3', '--connect-timeout', '10', '--speed-limit', '1024',
            '--speed-time', '60', '-o', $partial, $url)
        if ($code -eq 0 -or ($code -eq 33 -and (Test-Path $partial))) {
            Move-Item -Force -Path $partial -Destination $Target
            return $true
        }
        Write-Warn "download from $url failed (curl exit code $code); trying the next source"
    }
    return $false
}
