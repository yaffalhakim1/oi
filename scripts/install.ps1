# Installs oi from GitHub Releases on Windows.
#
#   irm https://raw.githubusercontent.com/yaffalhakim1/oi/main/scripts/install.ps1 | iex
#
# Environment:
#   OI_VERSION      version to install, e.g. 0.6.16 (default: the latest release)
#   OI_INSTALL_DIR  install directory (default: %LOCALAPPDATA%\Programs\oi)
#
# Layout:
#   oi.exe                  stable launcher, reads current.txt
#   current.txt             the version to run
#   versions\oi-<v>.exe     real builds
#
# The launcher is the only file in PATH use; updates add a version file and
# flip the pointer, so a running oi never blocks an update.
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$repo = "yaffalhakim1/oi"
$dir = if ($env:OI_INSTALL_DIR) { $env:OI_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA "Programs\oi" }
# PROCESSOR_ARCHITEW6432 is the native CPU when this PowerShell runs emulated.
$arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
$asset = switch ($arch) {
  "AMD64" { "oi-windows-x64.exe" }
  "ARM64" { "oi-windows-arm64.exe" }
  default { throw "oi install: unsupported CPU: $arch" }
}
$launcherAsset = "oi-launcher-" + $asset.Substring(3)

$pinned = $env:OI_VERSION
$base = if ($pinned) { "https://github.com/$repo/releases/download/v$($pinned.TrimStart('v'))" } else { "https://github.com/$repo/releases/latest/download" }

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("oi-install-" + [guid]::NewGuid())
New-Item -ItemType Directory -Force $tmp | Out-Null
try {
  Write-Host "Downloading $base"
  foreach ($name in @($asset, $launcherAsset, "checksums.txt")) {
    Invoke-WebRequest -UseBasicParsing "$base/$name" -OutFile "$tmp\$name"
  }

  $sums = @{}
  foreach ($line in Get-Content "$tmp\checksums.txt") {
    $f = -split $line
    if ($f.Count -eq 2) { $sums[$f[1].TrimStart('*')] = $f[0].ToLower() }
  }
  foreach ($name in @($asset, $launcherAsset)) {
    if (-not $sums[$name]) { throw "oi install: checksums.txt has no entry for $name" }
    $got = (Get-FileHash -Algorithm SHA256 "$tmp\$name").Hash.ToLower()
    if ($got -ne $sums[$name]) { throw "oi install: checksum mismatch for $name" }
  }

  # latest.json names the version; the pinned case already knows it.
  $ver = if ($pinned) { $pinned.TrimStart('v') } else {
    Invoke-WebRequest -UseBasicParsing "$base/latest.json" -OutFile "$tmp\latest.json"
    (Get-Content "$tmp\latest.json" -Raw | ConvertFrom-Json).version
  }
  if (-not $ver) { throw "oi install: latest.json has no version" }

  New-Item -ItemType Directory -Force (Join-Path $dir "versions") | Out-Null
  Move-Item -Force "$tmp\$asset" (Join-Path $dir "versions\oi-$ver.exe")

  $exe = Join-Path $dir "oi.exe"
  if (Test-Path $exe) {
    # The old single-file install is a full build; stop it before replacing it.
    try { & $exe service stop | Out-Null } catch {}
    try { Move-Item -Force $exe "$exe.old" } catch {
      throw "oi install: close every oi window, then run the installer again"
    }
  }
  Move-Item -Force "$tmp\$launcherAsset" $exe
  Set-Content -Path (Join-Path $dir "current.txt") -Value "$ver`n" -NoNewline

  Write-Host "Installed $(& $exe --version) to $dir"
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
if (-not (($userPath -split ";") -contains $dir)) {
  [Environment]::SetEnvironmentVariable("Path", ($(if ($userPath) { "$userPath;" } else { "" }) + $dir), "User")
  $env:Path = "$env:Path;$dir"
  Write-Host "Added $dir to your PATH; open a new terminal to use oi."
}
Write-Host "oi keeps itself up to date (oi update; set `"auto_update`": false in config to stop)."
Write-Host "Tip: install Git for Windows so the agent's shell tool runs bash; otherwise it uses PowerShell."
