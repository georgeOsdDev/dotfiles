# Check managed, installed winget packages; upgrade only with -Apply.
#Requires -Version 7.0
param(
    [switch]$Apply
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$jsonPath = Join-Path $PSScriptRoot "winget-packages.json"
$json = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
if (-not $json.Sources) { throw "No managed winget sources found in $jsonPath." }

function Read-WingetInventory([string]$Path) {
    & winget export --output $Path --include-versions --accept-source-agreements --disable-interactivity |
        Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not inventory installed winget packages: $LASTEXITCODE" }
    $inventory = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if (-not $inventory.PSObject.Properties["Sources"]) {
        throw "The winget inventory has no Sources property."
    }
    return $inventory
}

function Get-InventoryPackage($Inventory, [string]$SourceIdentifier, [string]$Id) {
    $entries = @(
        foreach ($source in $Inventory.Sources) {
            if ($source.SourceDetails.Identifier -eq $SourceIdentifier) {
                $source.Packages | Where-Object PackageIdentifier -EQ $Id
            }
        }
    )
    if ($entries.Count -gt 1) { throw "Multiple installed entries found for $Id; refusing an ambiguous update." }
    if ($entries.Count -eq 1) { return $entries[0] }
}

$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("dotfiles-winget-" + [guid]::NewGuid())
$beforePath = Join-Path $temp "before.json"
$afterPath = Join-Path $temp "after.json"
$stagedPath = Join-Path $PSScriptRoot ("winget-packages-" + [guid]::NewGuid() + ".tmp")
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $before = Read-WingetInventory $beforePath
    $targets = @(
        foreach ($source in $json.Sources) {
            if ([string]::IsNullOrWhiteSpace($source.SourceDetails.Name) -or
                [string]::IsNullOrWhiteSpace($source.SourceDetails.Identifier)) {
                throw "Each managed source must have a name and identifier."
            }
            foreach ($package in $source.Packages) {
                $id = $package.PackageIdentifier
                if ([string]::IsNullOrWhiteSpace($id)) { throw "A managed package has no identifier." }
                $installed = Get-InventoryPackage $before $source.SourceDetails.Identifier $id
                if (-not $installed) {
                    Write-Host "[SKIP] $id is not installed from $($source.SourceDetails.Name)."
                    continue
                }
                [pscustomobject]@{ Package = $package; Source = $source; Installed = $installed }
            }
        }
    )
    $updated = @()
    foreach ($target in $targets) {
        $id = $target.Package.PackageIdentifier
        $sourceName = $target.Source.SourceDetails.Name
        Write-Host "=== $id (installed=$($target.Installed.Version)) ===" -ForegroundColor Cyan
        if (-not $Apply) {
            & winget list --id $id --exact --source $sourceName --upgrade-available `
                --accept-source-agreements --disable-interactivity | Out-Host
            if ($LASTEXITCODE -notin @(0, -1978335212)) {
                throw "Could not check updates for ${id}: $LASTEXITCODE"
            }
            continue
        }

        & winget upgrade --id $id --exact --source $sourceName `
            --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Host
        # APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE is not an installation failure.
        if ($LASTEXITCODE -eq -1978335189) { continue }
        if ($LASTEXITCODE -ne 0) {
            throw "Could not upgrade ${id}: $LASTEXITCODE. The managed JSON is unchanged; earlier upgrades are not rolled back."
        }
        $updated += $target
    }

    if (-not $Apply) {
        Write-Host "Check complete. Run with -Apply to upgrade managed, installed packages."
        return
    }
    if ($updated.Count -eq 0) {
        Write-Host "No packages were upgraded. The managed JSON is unchanged."
        return
    }

    $after = Read-WingetInventory $afterPath
    foreach ($target in $updated) {
        $id = $target.Package.PackageIdentifier
        $installed = Get-InventoryPackage $after $target.Source.SourceDetails.Identifier $id
        if (-not $installed -or [string]::IsNullOrWhiteSpace($installed.Version) -or
            $installed.Version -eq "Unknown" -or $installed.Version -eq $target.Installed.Version) {
            throw "Could not verify an updated installed version for $id. The managed JSON is unchanged."
        }
        $target.Package | Add-Member -NotePropertyName Version -NotePropertyValue $installed.Version -Force
    }
    $json.CreationDate = (Get-Date).ToUniversalTime().ToString("o")
    $json | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $stagedPath -Encoding utf8
    Move-Item -LiteralPath $stagedPath -Destination $jsonPath -Force
    Write-Host "Updated managed JSON from verified installed versions. Review with git diff."
    Write-Host "Reopen affected applications when convenient. WSL is not restarted automatically."
} finally {
    foreach ($path in @($beforePath, $afterPath, $stagedPath)) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    Remove-Item -LiteralPath $temp
}
