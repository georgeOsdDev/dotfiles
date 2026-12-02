function Install-ManagedNpmPackages([string]$PackagePath, [string]$BackupDirectory) {
    $nodeVersion = & node.exe --version
    if ($LASTEXITCODE -ne 0 -or $nodeVersion -notmatch '^v(\d+)\.' -or [int]$Matches[1] -lt 20) {
        throw "Windows npm packages require Node.js 20 or newer."
    }
    $packages = Get-Content -LiteralPath $PackagePath -Raw | ConvertFrom-Json
    $before = & npm.cmd list --global --depth=0 --json
    if ($LASTEXITCODE -ne 0) { throw "Could not inventory global npm packages." }
    $installed = $before | ConvertFrom-Json
    $before | Set-Content -LiteralPath (Join-Path $BackupDirectory "npm-before.json") -Encoding utf8
    foreach ($package in $packages.dependencies.PSObject.Properties) {
        if ($installed.dependencies -and $installed.dependencies.PSObject.Properties[$package.Name]) {
            continue
        }
        & npm.cmd install --global "$($package.Name)@$($package.Value)" | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "Could not install npm package $($package.Name)." }
    }
    $after = & npm.cmd list --global --depth=0 --json
    if ($LASTEXITCODE -ne 0) { throw "Could not inventory global npm packages after installation." }
    $after | Set-Content -LiteralPath (Join-Path $BackupDirectory "npm-after.json") -Encoding utf8
    $prefix = & npm.cmd prefix --global
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($prefix)) {
        throw "Could not determine the global npm command directory."
    }
    return $prefix.Trim()
}
