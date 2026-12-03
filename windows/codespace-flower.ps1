#Requires -Version 5.1
<#
.SYNOPSIS
    Installer and launcher for codespace-flower on Windows 10 (1903+) and 11.

.DESCRIPTION
    codespace-flower runs inside a dedicated WSL 2 distribution named "codespace-flower"
    (Ubuntu 24.04 with Docker Engine).  GUI applications are shown through
    WSLg; on Windows builds without WSLg an X server (VcXsrv) on Windows is
    used instead.

    install   (default) Enable WSL 2, reboot if needed, create the WSL
              distribution with Docker, build the image, start the container
              and add Start menu shortcuts.  Run it again to update.
              Before each download all sources are probed for availability
              and speed, and the fastest one is used (see mirrors.ps1).
    mirrors   Only probe the download sources and print the results.
    start     Start the container.
    stop      Stop and remove the container.
    shell     Open a bash shell in the container.
    launch    Start an application: claude, firefox, brave, dolphin,
              konsole, kate (used by the Start menu shortcuts).
    flower    Pass the remaining arguments to codespace-flower.sh unchanged,
              for example: flower logs
    uninstall Remove the shortcuts and firewall rules; with -RemoveDistro
              also delete the WSL distribution and everything inside it.

    Administrator rights are requested through User Account Control only for
    the steps that need them: Windows features, the WSL update and the
    firewall rule.  Everything else runs as the current user, because WSL
    distributions are registered per user.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File windows\codespace-flower.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File windows\codespace-flower.ps1 launch claude
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('install', 'mirrors', 'start', 'stop', 'shell', 'launch', 'flower', 'uninstall',
        'elevated')]
    [string]$Command = 'install',
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$Arguments = @(),
    [switch]$Yes,
    [switch]$RemoveDistro,
    [string]$Distro = 'codespace-flower',
    [string]$ElevatedStep = '',
    [string]$ElevatedArgument = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
$MinimumBuild = 18362           # Windows 10 1903: first build with WSL 2
$MinimumRevision1903 = 1049     # WSL 2 was backported to 18362/18363.1049
$StoreWslBuild = 19044          # Windows 10 21H2: Store WSL and WSLg work
$VcXsrvWingetId = 'marha.VcXsrv'
$VcXsrvDownloadPage = 'https://github.com/marchaesen/vcxsrv/releases'
$FirewallRuleName = 'codespace-flower (WSL to Windows)'
$RunOnceName = 'codespace-flower-install'
$DefaultProxyPort = 7800
$XServerPort = 6000

$ScriptPath = $PSCommandPath
$SourceDir = Split-Path -Parent (Split-Path -Parent $ScriptPath)
$DataDir = Join-Path $env:LOCALAPPDATA 'codespace-flower'
$DistroDir = Join-Path $DataDir 'wsl'
$CacheDir = Join-Path $DataDir 'cache'
$IconsDir = Join-Path $DataDir 'icons'
$LogFile = Join-Path $DataDir 'install.log'
$LauncherFile = Join-Path $DataDir 'launch.vbs'
$MenuDir = Join-Path ([Environment]::GetFolderPath('Programs')) 'codespace-flower'
$CodespaceDir = Join-Path $env:USERPROFILE 'Codespace'
$WslFlowerScript = '/opt/codespace-flower/windows/codespace-flower-wsl.sh'
$MirrorFile = Join-Path $CacheDir 'mirrors.env'
$UbuntuImageFile = 'ubuntu-wsl-rootfs.tar.gz'

. (Join-Path $PSScriptRoot 'mirrors.ps1')

# command | shortcut name | description | console window
$MenuEntries = @(
    @('claude', 'Claude Desktop', 'Claude Desktop in the codespace-flower container', $false),
    @('firefox', 'Firefox', 'Firefox in the codespace-flower container', $false),
    @('brave', 'Brave', 'Brave in the codespace-flower container', $false),
    @('dolphin', 'Dolphin', 'Dolphin file manager in the codespace-flower container', $false),
    @('konsole', 'Konsole', 'Konsole terminal in the codespace-flower container', $false),
    @('kate', 'Kate', 'Kate text editor in the codespace-flower container', $false),
    @('shell', 'Shell', 'Bash shell in the codespace-flower container', $true),
    @('stop', 'Stop codespace-flower', 'Stop the codespace-flower container', $true)
)

# Container binaries started by `launch`; see codespace-flower.sh.
$LaunchTargets = @{
    'claude'  = 'claude-desktop'
    'firefox' = 'firefox'
    'brave'   = 'brave'
    'dolphin' = 'dolphin'
    'konsole' = 'konsole'
    'kate'    = 'kate'
}

# wsl.exe writes UTF-16 unless this is set (WSL 0.64+); older versions
# ignore it, so the output is also cleaned of NUL characters below.
$env:WSL_UTF8 = '1'

# A proxy port set on Windows is passed on to WSL (and from there to
# compose.yml) through WSLENV.
if ($env:HOST_PROXY_PORT) {
    if ($env:WSLENV) {
        $env:WSLENV = "$($env:WSLENV):HOST_PROXY_PORT/u"
    } else {
        $env:WSLENV = 'HOST_PROXY_PORT/u'
    }
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Write-Step([string]$Message) {
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Warn([string]$Message) {
    Write-Host "warning: $Message" -ForegroundColor Yellow
}

function Stop-WithError([string]$Message) {
    Write-Host "error: $Message" -ForegroundColor Red
    exit 1
}

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Confirm-Action([string]$Question) {
    if ($Yes) {
        return $true
    }
    $answer = Read-Host "$Question [Y/n]"
    return ($answer -eq '' -or $answer -match '^(y|yes)$')
}

function Get-WindowsBuild {
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $info = Get-ItemProperty -Path $key
    $revision = 0
    if ($info.PSObject.Properties.Name -contains 'UBR') {
        $revision = [int]$info.UBR
    }
    $name = [string]$info.ProductName
    # Windows 11 still reports "Windows 10" in ProductName.
    if ([int]$info.CurrentBuildNumber -ge 22000) {
        $name = $name -replace 'Windows 10', 'Windows 11'
    }
    return [pscustomobject]@{
        Build    = [int]$info.CurrentBuildNumber
        Revision = $revision
        Name     = $name
    }
}

# Quote one argument for a Windows command line (CommandLineToArgvW rules).
function ConvertTo-CommandLineArgument([string]$Value) {
    if ($Value -ne '' -and $Value -notmatch '[\s"]') {
        return $Value
    }
    $escaped = $Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1'
    return "`"$escaped`""
}

# Run a program in this console and return its exit code.  Start-Process
# keeps the console attached (a TTY for `shell`), and nothing the program
# prints ends up in a function's return value.
function Invoke-Native([string]$FilePath, [string[]]$ArgumentList) {
    $line = ($ArgumentList | ForEach-Object { ConvertTo-CommandLineArgument $_ }) -join ' '
    $process = Start-Process -FilePath $FilePath -ArgumentList $line -NoNewWindow -Wait -PassThru
    return $process.ExitCode
}

function Invoke-ElevatedStep([string]$Step, [string]$Argument) {
    switch ($Step) {
        'features' { return (Invoke-ElevatedFeatures) }
        'wsl-update' { return (Invoke-ElevatedWslUpdate) }
        'firewall' { return (Invoke-ElevatedFirewall -Ports $Argument) }
        'remove-firewall' { return (Invoke-ElevatedRemoveFirewall) }
        'hypervisor' { return (Invoke-ElevatedHypervisor) }
    }
    Write-Host "error: unknown elevated step '$Step'" -ForegroundColor Red
    return 1
}

# Run this script again with administrator rights for one step.  UAC shows
# its consent prompt; the call waits for the elevated process and returns its
# exit code.  An already elevated session runs the step directly.
function Invoke-Elevated([string]$Step, [string]$Argument = '') {
    if (Test-Administrator) {
        return (Invoke-ElevatedStep -Step $Step -Argument $Argument)
    }
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$ScriptPath`"",
        'elevated', '-ElevatedStep', $Step)
    if ($Argument -ne '') {
        $arguments += @('-ElevatedArgument', "`"$Argument`"")
    }
    Write-Step "requesting administrator rights for: $Step"
    try {
        $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments `
            -Verb RunAs -Wait -PassThru
    } catch {
        Stop-WithError "administrator rights were not granted (User Account Control)"
    }
    return $process.ExitCode
}

function ConvertTo-WslPath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    if ($full -notmatch '^([A-Za-z]):\\(.*)$') {
        Stop-WithError "only paths on a local drive are supported: $full"
    }
    $drive = $Matches[1].ToLowerInvariant()
    $rest = $Matches[2] -replace '\\', '/'
    return "/mnt/$drive/$rest".TrimEnd('/')
}

function ConvertTo-LinuxUserName([string]$Name) {
    $result = ($Name.ToLowerInvariant() -replace '[^a-z0-9_-]', '')
    if ($result -notmatch '^[a-z_]') {
        $result = "u$result"
    }
    if ($result.Length -gt 32) {
        $result = $result.Substring(0, 32)
    }
    if ($result -eq 'u' -or $result -eq 'root') {
        $result = 'user'
    }
    return $result
}

function Get-ProxyPort {
    if ($env:HOST_PROXY_PORT) {
        return [int]$env:HOST_PROXY_PORT
    }
    $envFile = Join-Path $SourceDir '.env'
    if (Test-Path $envFile) {
        foreach ($line in Get-Content $envFile) {
            if ($line -match '^\s*HOST_PROXY_PORT\s*=\s*"?(\d+)"?\s*$') {
                return [int]$Matches[1]
            }
        }
    }
    return $DefaultProxyPort
}

# ---------------------------------------------------------------------------
# WSL
# ---------------------------------------------------------------------------
function Get-WslExe {
    $path = Join-Path $env:SystemRoot 'System32\wsl.exe'
    if (Test-Path $path) {
        return $path
    }
    return $null
}

function Get-WslDistros {
    $wsl = Get-WslExe
    if (-not $wsl) {
        return @()
    }
    # Windows PowerShell turns redirected stderr into errors under "Stop".
    $ErrorActionPreference = 'Continue'
    $output = & $wsl --list --quiet 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $output) {
        return @()
    }
    return @($output | ForEach-Object { ($_ -replace "`0", '').Trim() } | Where-Object { $_ -ne '' })
}

function Test-Distro {
    return ((Get-WslDistros) -contains $Distro)
}

# Run a command in the distribution; the exit code is returned.
function Invoke-Wsl([string[]]$WslArguments, [string]$User = '') {
    $prefix = @('-d', $Distro)
    if ($User -ne '') {
        $prefix += @('-u', $User)
    }
    return (Invoke-Native -FilePath (Get-WslExe) -ArgumentList ($prefix + @('--exec') + $WslArguments))
}

function Invoke-Flower([string[]]$FlowerArguments) {
    return (Invoke-Wsl -WslArguments (@('/bin/bash', $WslFlowerScript) + $FlowerArguments))
}

function Test-StoreWsl {
    $wsl = Get-WslExe
    if (-not $wsl) {
        return $false
    }
    $ErrorActionPreference = 'Continue'
    & $wsl --version *> $null
    return ($LASTEXITCODE -eq 0)
}

function Test-FeatureEnabled([string]$Name) {
    $feature = Get-CimInstance -ClassName Win32_OptionalFeature -Filter "Name='$Name'"
    return ($null -ne $feature -and $feature.InstallState -eq 1)
}

function Test-RebootPending {
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    )
    foreach ($key in $keys) {
        if (Test-Path $key) {
            return $true
        }
    }
    return $false
}

# Continue the installation after the next sign-in.  RunOnce under HKCU runs
# without elevation, as the same user.
function Register-Resume {
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
    $value = "powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File `"$ScriptPath`" install"
    if ($Yes) {
        $value += ' -Yes'
    }
    New-Item -Path $key -Force | Out-Null
    Set-ItemProperty -Path $key -Name $RunOnceName -Value $value
}

function Request-Reboot([string]$Reason) {
    Register-Resume
    Write-Step "$Reason; the installation continues automatically after the restart"
    if (Confirm-Action 'Restart Windows now?') {
        Restart-Computer -Force
    } else {
        Write-Host 'Restart Windows yourself; the installation continues after you sign in.'
    }
    exit 0
}

# ---------------------------------------------------------------------------
# Elevated steps (run in the process started through UAC)
# ---------------------------------------------------------------------------
function Invoke-ElevatedFeatures {
    $restart = $false
    foreach ($feature in @('Microsoft-Windows-Subsystem-Linux', 'VirtualMachinePlatform')) {
        Write-Step "enabling Windows feature $feature"
        $code = Invoke-Native -FilePath 'dism.exe' -ArgumentList @('/online', '/enable-feature',
            "/featurename:$feature", '/all', '/norestart')
        if ($code -eq 3010) {
            $restart = $true
        } elseif ($code -ne 0) {
            return $code
        }
    }
    if ($restart) {
        return 3010
    }
    return 0
}

# WSL 2 needs the Windows hypervisor to start at boot.  Tools such as
# VirtualBox installers or tuning guides often switch it off with
# `bcdedit /set hypervisorlaunchtype off`.  Returns 3010 when it was changed
# (a restart is needed), 0 when it was already on.
function Invoke-ElevatedHypervisor {
    $ErrorActionPreference = 'Continue'
    $output = & bcdedit.exe /enum '{current}' 2>&1 | Out-String
    if ($output -match '(?im)^\s*hypervisorlaunchtype\s+(\S+)') {
        $current = $Matches[1]
    } else {
        $current = 'not set'
    }
    Write-Step "hypervisorlaunchtype: $current"
    if ($current -eq 'Auto') {
        return 0
    }
    $code = Invoke-Native -FilePath 'bcdedit.exe' -ArgumentList @('/set', 'hypervisorlaunchtype', 'auto')
    if ($code -ne 0) {
        return $code
    }
    if ($current -eq 'not set') {
        return 0
    }
    return 3010
}

function Invoke-ElevatedWslUpdate {
    $windows = Get-WindowsBuild
    $wsl = Get-WslExe
    if ($windows.Build -ge $StoreWslBuild -and $wsl) {
        Write-Step 'updating WSL (wsl --update)'
        $code = Invoke-Native -FilePath $wsl -ArgumentList @('--update')
        if ($code -ne 0) {
            $code = Invoke-Native -FilePath $wsl -ArgumentList @('--update', '--web-download')
        }
        if ($code -eq 0) {
            return 0
        }
        Write-Warn 'wsl --update failed; installing the standalone WSL 2 kernel instead'
    }
    $msi = Join-Path $CacheDir 'wsl_update_x64.msi'
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
    $sources = @(Select-Sources -Title 'WSL 2 kernel package' -Urls $KernelMsiSources)
    if ($sources.Count -eq 0 -or -not (Invoke-DownloadAny -Urls $sources -Target $msi)) {
        Write-Host 'error: the WSL 2 kernel package could not be downloaded' -ForegroundColor Red
        return 1
    }
    Write-Step 'installing the WSL 2 kernel'
    $process = Start-Process -FilePath 'msiexec.exe' -Wait -PassThru `
        -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart')
    if ($process.ExitCode -eq 3010) {
        return 0
    }
    return $process.ExitCode
}

# Allow TCP from the WSL virtual network adapter to the given ports only.
function Invoke-ElevatedFirewall([string]$Ports) {
    $adapters = @(Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'vEthernet (WSL*' })
    Get-NetFirewallRule -DisplayName $FirewallRuleName -ErrorAction SilentlyContinue |
        Remove-NetFirewallRule
    if ($adapters.Count -eq 0) {
        Write-Warn 'the WSL network adapter was not found; no firewall rule was added'
        return 2
    }
    $portList = @($Ports -split ',' | Where-Object { $_ -ne '' })
    foreach ($adapter in $adapters) {
        Write-Step "allowing TCP $Ports from '$($adapter.Name)'"
        New-NetFirewallRule -DisplayName $FirewallRuleName -Direction Inbound -Action Allow `
            -Protocol TCP -LocalPort $portList -InterfaceAlias $adapter.Name -Profile Any | Out-Null
    }
    return 0
}

function Invoke-ElevatedRemoveFirewall {
    Get-NetFirewallRule -DisplayName $FirewallRuleName -ErrorAction SilentlyContinue |
        Remove-NetFirewallRule
    return 0
}

# ---------------------------------------------------------------------------
# Install steps
# ---------------------------------------------------------------------------
function Assert-System {
    $windows = Get-WindowsBuild
    Write-Step "$($windows.Name), build $($windows.Build).$($windows.Revision)"
    if (-not [Environment]::Is64BitOperatingSystem) {
        Stop-WithError 'a 64-bit Windows is required'
    }
    $arch = $env:PROCESSOR_ARCHITECTURE
    if ($env:PROCESSOR_ARCHITEW6432) {
        $arch = $env:PROCESSOR_ARCHITEW6432
    }
    if ($arch -ne 'AMD64') {
        Stop-WithError "the codespace-flower image is built for x86-64; this machine is $arch"
    }
    if ($windows.Build -lt $MinimumBuild) {
        Stop-WithError 'WSL 2 needs Windows 10 version 1903 (build 18362) or newer'
    }
    if ($windows.Build -lt 19041 -and $windows.Revision -lt $MinimumRevision1903) {
        Stop-WithError ("WSL 2 on Windows 10 1903/1909 needs update KB4566116 " +
            "(build $($windows.Build).$MinimumRevision1903 or newer); run Windows Update first")
    }
    $cpu = @(Get-CimInstance -ClassName Win32_Processor)[0]
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem
    if (-not $computer.HypervisorPresent -and -not $cpu.VirtualizationFirmwareEnabled) {
        Write-Warn ('hardware virtualization looks disabled; enable Intel VT-x / AMD-V (SVM) ' +
            'in the UEFI/BIOS settings if WSL 2 fails to start')
    }
    return $windows
}

# Name of the hypervisor when Windows itself runs in a virtual machine.
function Get-VirtualMachineHost {
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem
    $text = "$($computer.Manufacturer) $($computer.Model)"
    $known = [ordered]@{
        'VirtualBox' = 'VirtualBox|innotek'
        'VMware' = 'VMware'
        'Hyper-V' = 'Microsoft Corporation Virtual Machine'
        'Parallels' = 'Parallels'
        'Xen' = 'Xen'
        'QEMU/KVM' = 'QEMU|KVM|Bochs|Standard PC|RHEV|oVirt|Proxmox'
    }
    foreach ($name in $known.Keys) {
        if ($text -match $known[$name]) {
            return $name
        }
    }
    return ''
}

function Get-NestedVirtualizationHint([string]$Hypervisor) {
    switch ($Hypervisor) {
        'QEMU/KVM' {
            return @(
                'On the Linux host: enable nested virtualization in KVM and give the VM the',
                'host CPU model, then restart the VM:',
                '  cat /sys/module/kvm_intel/parameters/nested   (or kvm_amd; must be Y or 1)',
                '  echo "options kvm_intel nested=1" | sudo tee /etc/modprobe.d/kvm-nested.conf',
                '  virsh edit <vm>: <cpu mode="host-passthrough"/>   (virt-manager: CPU',
                '  "Copy host CPU configuration"; QEMU: -cpu host)')
        }
        'VirtualBox' {
            return @('On the host, with the VM powered off:',
                '  VBoxManage modifyvm "<vm>" --nested-hw-virt on',
                '  (Settings > System > Processor > Enable Nested VT-x/AMD-V)')
        }
        'VMware' {
            return @('In the VM settings: Processors > "Virtualize Intel VT-x/EPT or AMD-V/RVI".')
        }
        'Hyper-V' {
            return @('On the Hyper-V host, with the VM turned off:',
                '  Set-VMProcessor -VMName "<vm>" -ExposeVirtualizationExtensions $true')
        }
        'Parallels' {
            return @('In the VM configuration: CPU & Memory > Advanced > "Enable nested virtualization".')
        }
    }
    return @('Enable nested virtualization for this VM in the host hypervisor settings.')
}

# WSL 2 runs a lightweight VM, so the Windows hypervisor must be running.
# Explain the exact reason when it is not, instead of letting wsl.exe fail
# with HCS_E_HYPERV_NOT_INSTALLED.
function Assert-Hypervisor {
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem
    if ($computer.HypervisorPresent) {
        return
    }
    if (Test-RebootPending) {
        Request-Reboot 'the Windows hypervisor is not running yet; a restart is required'
    }
    $code = Invoke-Elevated -Step 'hypervisor'
    if ($code -eq 3010) {
        Request-Reboot 'the Windows hypervisor was switched on; a restart is required'
    }
    $cpu = @(Get-CimInstance -ClassName Win32_Processor)[0]
    $vm = Get-VirtualMachineHost
    Write-Host ''
    Write-Host 'WSL 2 cannot start: the Windows hypervisor is not running.' -ForegroundColor Red
    if ($vm -ne '') {
        Write-Host "This Windows runs inside a virtual machine ($vm) without nested virtualization."
        Get-NestedVirtualizationHint $vm | ForEach-Object { Write-Host "  $_" }
    } elseif (-not $cpu.VirtualizationFirmwareEnabled) {
        Write-Host 'Hardware virtualization is off. Enable Intel VT-x / AMD-V (SVM) in the'
        Write-Host 'UEFI/BIOS settings, then run the installer again.'
    } else {
        Write-Host 'Restart Windows. If the problem stays, check that "Virtual Machine Platform"'
        Write-Host 'is enabled (optionalfeatures.exe) and that no other software disables Hyper-V.'
    }
    Write-Host 'More: https://aka.ms/enablevirtualization'
    exit 1
}

function Install-WslFeatures {
    $missing = @('Microsoft-Windows-Subsystem-Linux', 'VirtualMachinePlatform' |
        Where-Object { -not (Test-FeatureEnabled $_) })
    if ($missing.Count -eq 0) {
        return
    }
    $code = Invoke-Elevated -Step 'features'
    if ($code -eq 3010) {
        Request-Reboot 'Windows features for WSL 2 were enabled; a restart is required'
    } elseif ($code -ne 0) {
        Stop-WithError "enabling the Windows features failed (exit code $code)"
    }
}

function Install-WslKernel([object]$Windows) {
    if (Test-RebootPending) {
        Request-Reboot 'a pending restart must finish before WSL 2 can be used'
    }
    $wsl = Get-WslExe
    if (-not $wsl) {
        Request-Reboot 'wsl.exe is not available yet; a restart is required'
    }
    $ready = $false
    if ($Windows.Build -ge $StoreWslBuild) {
        $ready = Test-StoreWsl
    } else {
        $ready = Test-Path (Join-Path $env:SystemRoot 'System32\lxss\tools\kernel')
    }
    if (-not $ready) {
        $code = Invoke-Elevated -Step 'wsl-update'
        if ($code -ne 0) {
            Stop-WithError "installing the WSL 2 kernel failed (exit code $code)"
        }
    }
    & $wsl --set-default-version 2 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warn 'wsl --set-default-version 2 failed; the distribution is imported as WSL 2 anyway'
    }
}

function Test-FileHash([string]$Path, [string]$Hash) {
    if (-not (Test-Path $Path)) {
        return $false
    }
    if ($Hash -eq '') {
        Write-Warn "no checksum is known for $Path; it is used unchecked"
        return $true
    }
    return ((Get-FileHash -Algorithm SHA256 -Path $Path).Hash.ToLowerInvariant() -eq $Hash)
}

function Install-Distro {
    if (Test-Distro) {
        Write-Step "WSL distribution '$Distro' already exists"
        return
    }
    New-Item -ItemType Directory -Force -Path $CacheDir, $DistroDir | Out-Null
    $rootfs = Join-Path $CacheDir $UbuntuImageFile
    $sources = @(Resolve-UbuntuImage)
    $valid = $false
    foreach ($source in $sources) {
        if (Test-FileHash -Path $rootfs -Hash $source.Hash) {
            Write-Step "using the cached Ubuntu image $rootfs"
            $valid = $true
            break
        }
    }
    # A cached file that matches no checksum is stale: start from scratch.
    if (-not $valid -and (Test-Path $rootfs)) {
        Remove-Item -Force $rootfs
    }
    for ($index = 0; -not $valid -and $index -lt $sources.Count; $index++) {
        $rest = @($sources[$index..($sources.Count - 1)] | ForEach-Object { $_.Url })
        if (-not (Invoke-DownloadAny -Urls $rest -Target $rootfs)) {
            break
        }
        $match = @($sources | Where-Object { Test-FileHash -Path $rootfs -Hash $_.Hash })
        if ($match.Count -gt 0) {
            $valid = $true
        } else {
            Write-Warn 'checksum mismatch; the file is downloaded again from the next source'
            Remove-Item -Force $rootfs
        }
    }
    if (-not $valid) {
        Stop-WithError 'the Ubuntu WSL image could not be downloaded from any source'
    }
    Write-Step "importing WSL distribution '$Distro' into $DistroDir"
    $code = Invoke-Native -FilePath (Get-WslExe) -ArgumentList @('--import', $Distro, $DistroDir,
        $rootfs, '--version', '2')
    if ($code -ne 0) {
        Stop-WithError 'wsl --import failed'
    }
}

# The setup script is copied with LF line endings first: a git checkout on
# Windows may have converted it to CRLF, which bash cannot run.
function Initialize-Distro([string]$UserName) {
    $source = Join-Path $SourceDir 'windows\wsl-setup.sh'
    $copy = Join-Path $CacheDir 'wsl-setup.sh'
    $text = [IO.File]::ReadAllText($source) -replace "`r`n", "`n"
    [IO.File]::WriteAllText($copy, $text, (New-Object Text.UTF8Encoding($false)))
    New-Item -ItemType Directory -Force -Path $CodespaceDir | Out-Null
    Write-Step "provisioning '$Distro' (packages, Docker Engine, project files)"
    Write-MirrorChoice -Target $MirrorFile
    $code = Invoke-Wsl -User 'root' -WslArguments @('/bin/bash', (ConvertTo-WslPath $copy),
        $UserName, (ConvertTo-WslPath $SourceDir), (ConvertTo-WslPath $CodespaceDir),
        (ConvertTo-WslPath $MirrorFile))
    if ($code -ne 0) {
        Stop-WithError "provisioning the WSL distribution failed (exit code $code)"
    }
    # Restart the distribution so wsl.conf (default user, systemd) applies.
    & (Get-WslExe) --terminate $Distro | Out-Null
}

function Install-XServer {
    $exe = Join-Path $env:ProgramFiles 'VcXsrv\vcxsrv.exe'
    if (Test-Path $exe) {
        return $exe
    }
    Write-Step 'this Windows build has no WSLg; installing the VcXsrv X server'
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($winget) {
        Invoke-Native -FilePath $winget.Source -ArgumentList @('install', '--id', $VcXsrvWingetId,
            '-e', '--accept-package-agreements', '--accept-source-agreements', '--silent') | Out-Null
    }
    if (-not (Test-Path $exe)) {
        Write-Warn "install VcXsrv from $VcXsrvDownloadPage, then run the installer again"
        Start-Process $VcXsrvDownloadPage
        exit 1
    }
    return $exe
}

# Shortcuts run a small VBScript through wscript.exe, so GUI applications
# start without a console window.  The script keeps wsl.exe attached while
# the application runs, which also keeps the WSL distribution alive.
function Write-Launcher([string]$DisplayMode, [string]$XServer) {
    $lines = @(
        "' Written by codespace-flower windows\codespace-flower.ps1.",
        'Option Explicit',
        'Dim shell, command, index',
        'Set shell = CreateObject("WScript.Shell")'
    )
    if ($DisplayMode -eq 'xserver') {
        $lines += @(
            'Dim service, processes',
            'Set service = GetObject("winmgmts:\\.\root\cimv2")',
            'Set processes = service.ExecQuery("SELECT * FROM Win32_Process WHERE Name = ''vcxsrv.exe''")',
            'If processes.Count = 0 Then',
            "    shell.Run """"""$XServer"""" :0 -multiwindow -clipboard -wgl -ac"", 0, False",
            '    WScript.Sleep 1500',
            'End If'
        )
    }
    $lines += @(
        "command = ""wsl.exe -d $Distro --exec /bin/bash $WslFlowerScript --up run""",
        'For index = 0 To WScript.Arguments.Count - 1',
        '    command = command & " " & WScript.Arguments(index)',
        'Next',
        'shell.Run command, 0, False'
    )
    New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
    [IO.File]::WriteAllLines($LauncherFile, $lines, [Text.Encoding]::ASCII)
}

# Wrap a PNG into an .ico file (PNG-compressed icon, Windows Vista and
# newer).  The image is scaled to 256 x 256 first.
function Convert-PngToIco([string]$Png, [string]$Ico) {
    Add-Type -AssemblyName System.Drawing
    $source = [Drawing.Image]::FromFile($Png)
    try {
        $bitmap = New-Object Drawing.Bitmap(256, 256)
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.DrawImage($source, 0, 0, 256, 256)
        $graphics.Dispose()
        $stream = New-Object IO.MemoryStream
        $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
        $bitmap.Dispose()
    } finally {
        $source.Dispose()
    }
    $data = $stream.ToArray()
    $file = [IO.File]::Create($Ico)
    try {
        $writer = New-Object IO.BinaryWriter($file)
        $writer.Write([UInt16]0)
        $writer.Write([UInt16]1)
        $writer.Write([UInt16]1)
        $writer.Write([byte]0)
        $writer.Write([byte]0)
        $writer.Write([byte]0)
        $writer.Write([byte]0)
        $writer.Write([UInt16]1)
        $writer.Write([UInt16]32)
        $writer.Write([UInt32]$data.Length)
        $writer.Write([UInt32]22)
        $writer.Write($data)
        $writer.Flush()
    } finally {
        $file.Dispose()
    }
}

function Export-Icons {
    if (Test-Path $IconsDir) {
        Remove-Item -Recurse -Force $IconsDir
    }
    $raw = Join-Path $CacheDir 'icons'
    if (Test-Path $raw) {
        Remove-Item -Recurse -Force $raw
    }
    New-Item -ItemType Directory -Force -Path $IconsDir, $raw | Out-Null
    $code = Invoke-Flower -FlowerArguments @('export-icons', (ConvertTo-WslPath $raw))
    if ($code -ne 0) {
        Write-Warn 'icons could not be copied from the image; shortcuts use default icons'
    }
    $logo = Join-Path $SourceDir 'docs\logo.png'
    if (Test-Path $logo) {
        Copy-Item -Force $logo (Join-Path $raw 'codespace-flower.png')
    }
    foreach ($png in Get-ChildItem -Path $raw -Filter '*.png' -ErrorAction SilentlyContinue) {
        try {
            Convert-PngToIco -Png $png.FullName -Ico (Join-Path $IconsDir ($png.BaseName + '.ico'))
        } catch {
            Write-Warn "cannot convert icon $($png.Name): $($_.Exception.Message)"
        }
    }
}

function Get-IconFor([string]$Name) {
    foreach ($candidate in @($Name, 'codespace-flower')) {
        $path = Join-Path $IconsDir "$candidate.ico"
        if (Test-Path $path) {
            return "$path,0"
        }
    }
    return "$(Get-WslExe),0"
}

function Install-Shortcuts {
    $shell = New-Object -ComObject WScript.Shell
    if (Test-Path $MenuDir) {
        Remove-Item -Recurse -Force $MenuDir
    }
    New-Item -ItemType Directory -Force -Path $MenuDir | Out-Null
    $wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $powershell = Join-Path $PSHOME 'powershell.exe'
    foreach ($entry in $MenuEntries) {
        $name, $title, $description, $console = $entry
        $shortcut = $shell.CreateShortcut((Join-Path $MenuDir "$title.lnk"))
        if ($console) {
            $shortcut.TargetPath = $powershell
            $shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" $name"
        } else {
            $shortcut.TargetPath = $wscript
            $shortcut.Arguments = "//B //NoLogo `"$LauncherFile`" $($LaunchTargets[$name])"
        }
        $shortcut.WorkingDirectory = $env:USERPROFILE
        $shortcut.Description = $description
        $shortcut.IconLocation = Get-IconFor $name
        $shortcut.Save()
    }
    Write-Step "Start menu folder: $MenuDir"
}

function Invoke-Install {
    New-Item -ItemType Directory -Force -Path $DataDir, $CacheDir | Out-Null
    $windows = Assert-System
    Install-WslFeatures
    Install-WslKernel -Windows $windows
    Assert-Hypervisor
    Install-Distro
    $userName = ConvertTo-LinuxUserName $env:USERNAME
    Initialize-Distro -UserName $userName
    $mode = (& (Get-WslExe) -d $Distro --exec /bin/bash $WslFlowerScript display-mode |
        Select-Object -Last 1)
    if ($LASTEXITCODE -ne 0 -or -not $mode) {
        Stop-WithError 'the Docker daemon in WSL did not start; see /var/log/dockerd.log in WSL'
    }
    $mode = ($mode -replace "`0", '').Trim()
    Write-Step "display mode: $mode"
    $ports = "$(Get-ProxyPort)"
    $xserver = ''
    if ($mode -eq 'xserver') {
        $xserver = Install-XServer
        $ports = "$ports,$XServerPort"
    }
    $code = Invoke-Elevated -Step 'firewall' -Argument $ports
    if ($code -ne 0) {
        Write-Warn "firewall rule for TCP $ports was not added; the proxy may be unreachable"
    }
    Write-Launcher -DisplayMode $mode -XServer $xserver
    Test-BuildSources -Dockerfile (Join-Path $SourceDir 'compose.dockerfile')
    Write-Step 'building the codespace-flower image (the first build takes a long time)'
    if ((Invoke-Flower -FlowerArguments @('build')) -ne 0) {
        Stop-WithError 'the image build failed; see the output above'
    }
    Write-Step 'starting the container'
    if ((Invoke-Flower -FlowerArguments @('up')) -ne 0) {
        Stop-WithError 'the container did not start; run: codespace-flower.ps1 flower logs'
    }
    Export-Icons
    Install-Shortcuts
    Write-Host ''
    Write-Host 'codespace-flower is installed.' -ForegroundColor Green
    Write-Host "  Start menu:   codespace-flower > Claude Desktop"
    Write-Host "  Shared files: $CodespaceDir"
    Write-Host "  Proxy:        a SOCKS5 proxy must listen on TCP $(Get-ProxyPort) on the WSL"
    Write-Host '                network adapter (not only on 127.0.0.1)'
    Write-Host "  Log:          $LogFile"
}

function Invoke-Uninstall {
    if (Test-Path $MenuDir) {
        Remove-Item -Recurse -Force $MenuDir
    }
    Invoke-Elevated -Step 'remove-firewall' | Out-Null
    if ($RemoveDistro -and (Test-Distro)) {
        if (Confirm-Action "Delete the WSL distribution '$Distro' with the image and the container home?") {
            Invoke-Native -FilePath (Get-WslExe) -ArgumentList @('--unregister', $Distro) | Out-Null
        }
    }
    if (Test-Path $LauncherFile) {
        Remove-Item -Force $LauncherFile
    }
    Write-Step 'codespace-flower was removed from the Start menu'
}

function Assert-Installed {
    if (-not (Test-Distro)) {
        Stop-WithError "WSL distribution '$Distro' is missing; run: codespace-flower.ps1 install"
    }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
if (-not [Environment]::Is64BitProcess -and [Environment]::Is64BitOperatingSystem) {
    # 32-bit PowerShell does not see System32\wsl.exe; restart as 64-bit.
    $native = Join-Path $env:SystemRoot 'Sysnative\WindowsPowerShell\v1.0\powershell.exe'
    $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath, $Command) +
        $Arguments + @('-Distro', $Distro)
    if ($Yes) {
        $relaunch += '-Yes'
    }
    if ($RemoveDistro) {
        $relaunch += '-RemoveDistro'
    }
    exit (Invoke-Native -FilePath $native -ArgumentList $relaunch)
}

switch ($Command) {
    'elevated' {
        if (-not (Test-Administrator)) {
            Stop-WithError 'the elevated step must run as administrator'
        }
        New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
        Start-Transcript -Append -Path (Join-Path $DataDir 'elevated.log') | Out-Null
        $code = Invoke-ElevatedStep -Step $ElevatedStep -Argument $ElevatedArgument
        Stop-Transcript | Out-Null
        exit $code
    }
    'install' {
        New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
        Start-Transcript -Append -Path $LogFile | Out-Null
        try {
            Invoke-Install
        } finally {
            Stop-Transcript | Out-Null
        }
    }
    'mirrors' {
        New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
        Resolve-UbuntuImage | Out-Null
        Select-Sources -Title 'WSL 2 kernel package' -Urls $KernelMsiSources | Out-Null
        Write-MirrorChoice -Target $MirrorFile
        Test-BuildSources -Dockerfile (Join-Path $SourceDir 'compose.dockerfile')
        Write-Step "selected mirrors: $MirrorFile"
        Get-Content $MirrorFile | Write-Host
    }
    'start' {
        Assert-Installed
        exit (Invoke-Flower -FlowerArguments @('up'))
    }
    'stop' {
        Assert-Installed
        exit (Invoke-Flower -FlowerArguments @('down'))
    }
    'shell' {
        Assert-Installed
        exit (Invoke-Flower -FlowerArguments @('--up', 'shell'))
    }
    'launch' {
        Assert-Installed
        if ($Arguments.Count -eq 0 -or -not $LaunchTargets.ContainsKey($Arguments[0])) {
            Stop-WithError "launch needs one of: $($LaunchTargets.Keys -join ', ')"
        }
        $target = $LaunchTargets[$Arguments[0]]
        $rest = @($Arguments | Select-Object -Skip 1)
        exit (Invoke-Flower -FlowerArguments (@('--up', 'run', $target) + $rest))
    }
    'flower' {
        Assert-Installed
        exit (Invoke-Flower -FlowerArguments $Arguments)
    }
    'uninstall' {
        Invoke-Uninstall
    }
}
