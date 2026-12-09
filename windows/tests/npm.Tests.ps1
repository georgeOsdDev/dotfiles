#Requires -Version 7.0
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "..\npm\packages.ps1")
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("dotfiles-npm-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $packagePath = Join-Path $temp "package.json"
    '{"dependencies":{"@playwright/cli":"^0.1.25"}}' |
        Set-Content -LiteralPath $packagePath -Encoding utf8
    foreach ($scenario in @("missing", "installed", "old-node", "inventory-failure", "install-failure")) {
        & {
            $calls = [System.Collections.Generic.List[string]]::new()
            function node.exe {
                $global:LASTEXITCODE = 0
                if ($scenario -eq "old-node") { "v18.20.0" } else { "v24.0.0" }
            }
            function npm.cmd {
                $calls.Add(($args -join " "))
                $global:LASTEXITCODE = 0
                switch ($args[0]) {
                    "list" {
                        if ($scenario -eq "inventory-failure") { $global:LASTEXITCODE = 1 }
                        if ($scenario -eq "installed") {
                            '{"dependencies":{"@playwright/cli":{"version":"0.1.20"}}}'
                        } else { '{"dependencies":{}}' }
                    }
                    "install" {
                        if ($scenario -eq "install-failure") { $global:LASTEXITCODE = 1 }
                    }
                    "prefix" { "C:\npm-global" }
                    default { throw "Unexpected npm command: $args" }
                }
            }
            $failure = $null
            try {
                $prefix = Install-ManagedNpmPackages -PackagePath $packagePath -BackupDirectory $temp
            } catch { $failure = $_ }
            $expectedError = switch ($scenario) {
                "old-node" { "Windows npm packages require Node.js 20 or newer." }
                "inventory-failure" { "Could not inventory global npm packages." }
                "install-failure" { "Could not install npm package @playwright/cli." }
            }
            if ($expectedError) {
                if (-not $failure -or $failure.Exception.Message -ne $expectedError) {
                    throw "Expected an explicit failure for ${scenario}: $failure"
                }
                if ($scenario -in @("old-node", "inventory-failure") -and
                    ($calls | Where-Object { $_ -like "install *" })) {
                    throw "Prerequisite/inventory failures must prevent installation."
                }
            } else {
                if ($failure) { throw $failure }
                if ($prefix -ne "C:\npm-global") { throw "Return npm's configured command directory." }
                $installs = @($calls | Where-Object { $_ -like "install *" })
                if ($scenario -eq "missing" -and
                    ($installs.Count -ne 1 -or $installs[0] -ne "install --global @playwright/cli@^0.1.25")) {
                    throw "Install the missing scoped package with its declared range."
                }
                if ($scenario -eq "installed" -and $installs.Count -ne 0) {
                    throw "Existing packages must not be upgraded."
                }
                foreach ($name in @("npm-before.json", "npm-after.json")) {
                    Get-Content -LiteralPath (Join-Path $temp $name) -Raw | ConvertFrom-Json | Out-Null
                }
            }
        }
    }
    Write-Host "Windows npm regression tests passed."
} finally {
    Remove-Item -LiteralPath $packagePath, (Join-Path $temp "npm-before.json"),
        (Join-Path $temp "npm-after.json") -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $temp
}
