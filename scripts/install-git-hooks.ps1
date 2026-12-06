#Requires -Version 5.1
<#
.SYNOPSIS
  Aktiviert zentrale Git-Hooks (PII/Secrets) für alle Repos unter github_code.

.DESCRIPTION
  Laufzeit-Hooks liegen auf C:/cursor-hooks (nicht OneDrive).
  Vor der Installation: sync-hooks-to-cursor.ps1 (kopiert Skripte aus dem Repo).

.EXAMPLE
  .\sync-hooks-to-cursor.ps1
  .\install-git-hooks.ps1
  .\install-git-hooks.ps1 -Root "C:\Users\me\github_code"
#>
param(
    [string]$Root = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent),
    [string]$HooksDir = "C:\cursor-hooks"
)

$syncScript = Join-Path $PSScriptRoot "sync-hooks-to-cursor.ps1"
if (Test-Path $syncScript) {
    & $syncScript -Destination $HooksDir
} else {
    Write-Warning "sync-hooks-to-cursor.ps1 fehlt - pruefe manuell: $HooksDir"
}

if (-not (Test-Path (Join-Path $HooksDir "pre-commit"))) {
    Write-Error "Hooks nicht gefunden: $HooksDir (sync-hooks-to-cursor.ps1 ausführen)"
    exit 1
}

$HooksDirUnix = ($HooksDir -replace '\\', '/')

Write-Host ""
Write-Host "Hooks-Verzeichnis (Laufzeit): $HooksDir"
Write-Host "Scanne Repos unter: $Root"
Write-Host ""

$installed = 0
$skipped = 0

Get-ChildItem -Path $Root -Directory | ForEach-Object {
    $gitDir = Join-Path $_.FullName ".git"
    if (-not (Test-Path $gitDir)) { return }

    $name = $_.Name
    $marker = Join-Path $_.FullName ".private-homelab-doku-repo"
    Push-Location $_.FullName
    try {
        if (Test-Path $marker) {
            git config --unset core.hooksPath 2>$null | Out-Null
            Write-Host "  --  $name (private homelab doku - no central hooks)" -ForegroundColor DarkGray
            $skipped++
            return
        }
        git config core.hooksPath $HooksDirUnix
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  OK  $name"
            $installed++
        } else {
            Write-Host "  FAIL $name" -ForegroundColor Red
            $skipped++
        }
    } finally {
        Pop-Location
    }
}

Write-Host ""
Write-Host "Fertig: $installed Repos mit Hooks, $skipped Fehler."
Write-Host ""
Write-Host "Hook-Skripte im Repo ändern -> .\scripts\sync-hooks-to-cursor.ps1"
Write-Host "Denylist bearbeiten -> $HooksDir\denylist.txt"
Write-Host ""
Write-Host "Optional: Gitleaks installieren für erweiterten Secret-Scan:"
Write-Host "  winget install Gitleaks.Gitleaks"
Write-Host ""
Write-Host "Einzelnes Repo:  python tools/gix.py protect install"
Write-Host "Deaktivieren:    python tools/gix.py protect uninstall"
