#Requires -Version 5.1
<#
.SYNOPSIS
  Kopiert Hook-Skripte aus dem Repo nach C:/cursor-hooks (Laufzeit, nicht OneDrive).

.DESCRIPTION
  Überschreibt: pre-commit, pre-push, scan-*.sh, cache-lib.sh, allowlist.txt, denylist.example.txt
  denylist.txt: nur wenn Ziel fehlt, oder mit -SyncDenylist aus dem Repo nachziehen.

.EXAMPLE
  .\sync-hooks-to-cursor.ps1
  .\sync-hooks-to-cursor.ps1 -SyncDenylist
#>
param(
    [string]$Destination = "C:\cursor-hooks",
    [switch]$SyncDenylist
)

$Source = Join-Path (Split-Path $PSScriptRoot -Parent) "git-hooks"
if (-not (Test-Path $Source)) {
    Write-Error "Quelle fehlt: $Source"
    exit 1
}

New-Item -ItemType Directory -Force -Path $Destination | Out-Null

$always = @(
    "pre-commit",
    "pre-push",
    "scan-lib.sh",
    "cache-lib.sh",
    "scan-commit-once.sh",
    "allowlist.txt",
    "denylist.example.txt"
)

foreach ($name in $always) {
    $src = Join-Path $Source $name
    if (-not (Test-Path $src)) {
        Write-Warning "fehlt in Repo: $name"
        continue
    }
    Copy-Item -Force $src (Join-Path $Destination $name)
    Write-Host "  -> $name"
}

$denySrc = Join-Path $Source "denylist.txt"
$denyDst = Join-Path $Destination "denylist.txt"
if ($SyncDenylist -and (Test-Path $denySrc)) {
    Copy-Item -Force $denySrc $denyDst
    Write-Host "  -> denylist.txt (aus Repo, -SyncDenylist)"
} elseif (-not (Test-Path $denyDst)) {
    if (Test-Path $denySrc) {
        Copy-Item $denySrc $denyDst
        Write-Host "  -> denylist.txt (initial aus Repo)"
    } else {
        Copy-Item (Join-Path $Source "denylist.example.txt") $denyDst
        Write-Host "  -> denylist.txt (aus denylist.example.txt — bitte anpassen)"
    }
} else {
    Write-Host "  -- denylist.txt unverändert (bearbeitest du in $Destination)"
}

Write-Host ""
Write-Host "Ziel: $Destination"
