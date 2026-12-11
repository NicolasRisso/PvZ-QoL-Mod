$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $repoRoot
$outExe = Join-Path $repoRoot 'pvz-qol-mod.exe'

try {
    Write-Host 'Running strict Odin check...'
    & odin check src -vet -vet-shadowing -vet-unused -vet-tabs -vet-semicolon -vet-style
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }

    Write-Host 'Running release Odin build...'
    & odin build src -out:pvz-qol-mod.exe -o:speed -extra-linker-flags:"/FORCE:MULTIPLE"
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }

    Write-Host 'All local Odin checks passed.'
}
finally {
    if (Test-Path -LiteralPath $outExe) {
        Remove-Item -LiteralPath $outExe -Force
    }
    Pop-Location
}
