#Requires -Version 7.0
$ErrorActionPreference = "Stop"
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("dotfiles-winget-tests-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $temp | Out-Null
$scriptPath = Join-Path $temp "update-winget.ps1"
$jsonPath = Join-Path $temp "winget-packages.json"
Copy-Item -LiteralPath (Join-Path $PSScriptRoot "..\update-winget.ps1") -Destination $scriptPath
try {
    foreach ($scenario in @(
        "check", "apply", "no-updates", "inventory-failure", "check-failure",
        "upgrade-failure", "partial-failure", "verification-failure", "after-export-failure", "ambiguous"
    )) {
        & {
            $calls = [System.Collections.Generic.List[object]]::new()
            $inventoryPaths = [System.Collections.Generic.List[string]]::new()
            $state = @{ Exports = 0; Upgrades = 0 }
            $managed = @{
                CreationDate = "original"
                Sources = @(
                    @{
                        SourceDetails = @{ Name = "winget"; Identifier = "main" }
                        Packages = @(
                            @{ PackageIdentifier = "Test.First"; Version = "0.5" },
                            @{ PackageIdentifier = "Test.Missing"; Version = "1.0" }
                        )
                    },
                    @{
                        SourceDetails = @{ Name = "other"; Identifier = "secondary" }
                        Packages = @(@{ PackageIdentifier = "Test.Unpinned" })
                    }
                )
            }
            $managed | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $jsonPath -Encoding utf8
            $original = Get-FileHash -LiteralPath $jsonPath
            function winget {
                $calls.Add(@($args))
                $global:LASTEXITCODE = 0
                switch ($args[0]) {
                    "export" {
                        if ($args -notcontains "--include-versions") { throw "Inventory must include installed versions." }
                        $state.Exports++
                        $path = $args[([array]::IndexOf($args, "--output") + 1)]
                        $inventoryPaths.Add($path)
                        if ($scenario -eq "inventory-failure" -or
                            ($scenario -eq "after-export-failure" -and $state.Exports -eq 2)) {
                            $global:LASTEXITCODE = 1
                            return
                        }
                        $version = if ($state.Exports -eq 2 -and $scenario -ne "verification-failure") {
                            "2.0"
                        } else { "1.0" }
                        $first = @(@{ PackageIdentifier = "Test.First"; Version = $version })
                        if ($scenario -eq "ambiguous") { $first += $first[0] }
                        @{
                            Sources = @(
                                @{
                                    SourceDetails = @{ Identifier = "main" }
                                    Packages = $first + @(@{ PackageIdentifier = "Test.Unmanaged"; Version = "9.0" })
                                },
                                @{
                                    SourceDetails = @{ Identifier = "secondary" }
                                    Packages = @(@{ PackageIdentifier = "Test.Unpinned"; Version = $version })
                                }
                            )
                        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8
                    }
                    "list" {
                        # Human-readable output must never be parsed, including empty results with exit code 0.
                        "No installed package found matching input criteria."
                        if ($scenario -eq "check-failure") { $global:LASTEXITCODE = 1 }
                    }
                    "upgrade" {
                        $state.Upgrades++
                        if ($scenario -eq "no-updates") {
                            $global:LASTEXITCODE = -1978335189
                        } elseif ($scenario -eq "upgrade-failure" -or
                            ($scenario -eq "partial-failure" -and $state.Upgrades -eq 2)) {
                            $global:LASTEXITCODE = 1
                        }
                    }
                    default { throw "Unexpected winget command: $args" }
                }
            }
            $failure = $null
            try {
                & $scriptPath -Apply:($scenario -notin @("check", "check-failure"))
            } catch { $failure = $_ }
            $expectedError = switch ($scenario) {
                "inventory-failure" { "Could not inventory installed winget packages:*" }
                "after-export-failure" { "Could not inventory installed winget packages:*" }
                "check-failure" { "Could not check updates for Test.First:*" }
                "upgrade-failure" { "Could not upgrade Test.First:*" }
                "partial-failure" { "Could not upgrade Test.Unpinned:*" }
                "verification-failure" { "Could not verify an updated installed version for Test.First.*" }
                "ambiguous" { "Multiple installed entries found for Test.First;*" }
            }
            if ($expectedError) {
                if (-not $failure -or $failure.Exception.Message -notlike $expectedError) {
                    throw "Expected an explicit error for ${scenario}: $failure"
                }
            } elseif ($failure) { throw $failure }

            if ($scenario -eq "apply") {
                $result = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
                if ($result.Sources.Count -ne 2 -or $result.Sources[0].Packages.Count -ne 2 -or
                    $result.Sources[0].Packages[0].Version -ne "2.0" -or
                    $result.Sources[0].Packages[1].Version -ne "1.0" -or
                    $result.Sources[1].Packages[0].Version -ne "2.0") {
                    throw "Record actual installed versions only, across all managed sources, including versionless packages."
                }
            } elseif ((Get-FileHash -LiteralPath $jsonPath).Hash -ne $original.Hash) {
                throw "Checks, no-op upgrades and failures must leave the managed JSON byte-for-byte unchanged: $scenario"
            }
            if ($scenario -in @("check", "check-failure", "inventory-failure", "ambiguous") -and $state.Upgrades -ne 0) {
                throw "Checks and preflight failures must not upgrade packages."
            }
            $operations = @($calls | Where-Object { $_[0] -in @("list", "upgrade") })
            foreach ($call in $operations) {
                $id = $call[([array]::IndexOf($call, "--id") + 1)]
                $source = $call[([array]::IndexOf($call, "--source") + 1)]
                $expectedSource = if ($id -eq "Test.First") { "winget" } else { "other" }
                if ($id -notin @("Test.First", "Test.Unpinned") -or $source -ne $expectedSource -or
                    $call -notcontains "--exact" -or $call -notcontains "--disable-interactivity" -or
                    ($call | Where-Object { $_ -in @("--all", "--version", "--include-unknown", "--include-pinned", "--force", "--allow-reboot") })) {
                    throw "Only operate on installed, managed packages with exact IDs and their configured source."
                }
            }
            if ($scenario -in @("check", "apply", "no-updates") -and $operations.Count -ne 2) {
                throw "Both installed managed packages must be processed, without missing/unmanaged packages."
            }
            foreach ($path in $inventoryPaths) {
                if (Test-Path -LiteralPath (Split-Path -Parent $path)) {
                    throw "Private inventories must be removed after success or failure."
                }
            }
            if (Get-ChildItem -LiteralPath $temp -Filter "*.tmp") {
                throw "Staged JSON files must be removed."
            }
        }
    }
    Write-Host "winget update regression tests passed."
} finally {
    Remove-Item -LiteralPath $scriptPath, $jsonPath -Force
    Remove-Item -LiteralPath $temp
}
