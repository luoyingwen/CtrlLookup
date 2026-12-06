param([string]$DistDirectory = (Join-Path $PSScriptRoot 'dist'))

$ErrorActionPreference = 'Stop'
$output = Join-Path $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DistDirectory) 'CtrlLookup'

function Write-ThirdPartyNotices($Destination) {
    $notices = @{}
    foreach ($project in 'src/CtrlLookup', 'tools/CtrlLookup.DictionarySetup') {
        $assets = Get-Content -LiteralPath "$project/obj/project.assets.json" -Raw | ConvertFrom-Json
        foreach ($package in $assets.libraries.PSObject.Properties) {
            if ($package.Value.type -ne 'package') { continue }
            foreach ($file in $package.Value.files) {
                if ($file -notmatch '(^|/)(licen[cs]e|copyright|notice|third[-_. ]?party[-_. ]?notices?)(\.[^/]+)?$') { continue }
                $heading = "$($package.Name)/$file"
                if ($notices.ContainsKey($heading)) { continue }
                $source = foreach ($folder in $assets.packageFolders.PSObject.Properties.Name) {
                    $candidate = Join-Path $folder "$($package.Value.path)/$file"
                    if (Test-Path -LiteralPath $candidate -PathType Leaf) { $candidate; break }
                }
                if (-not $source) { throw "Missing NuGet notice: $heading" }
                $notices[$heading] = [IO.File]::ReadAllText($source)
            }
        }
    }

    $sections = @(
        [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'THIRD-PARTY-NOTICES.txt')).TrimEnd()
        foreach ($heading in ($notices.Keys | Sort-Object)) {
            "===== $heading =====`r`n$($notices[$heading])"
        }
    )
    Set-Content -LiteralPath $Destination -Value ($sections -join "`r`n`r`n") -Encoding UTF8
}

Push-Location $PSScriptRoot
$stage = $null
try {
    dotnet restore CtrlLookup.sln --locked-mode
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    dotnet run --project tests/CtrlLookup.Tests -c Release --no-restore
    if ($LASTEXITCODE) { exit $LASTEXITCODE }

    $id = [guid]::NewGuid().ToString('N')
    $stage = "$output-stage-$id"
    $backup = "$output-backup-$id"
    # Keep the shared desktop runtime requirement; bundle SQLite's native DLL as well.
    $publishOptions = @('-c', 'Release', '-r', 'win-x64', '--no-restore', '--self-contained', 'false',
        '-p:PublishSingleFile=true', '-p:IncludeNativeLibrariesForSelfExtract=true', '-p:DebugType=embedded')
    dotnet publish src/CtrlLookup @publishOptions -o $stage
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    dotnet publish tools/CtrlLookup.DictionarySetup @publishOptions -o (Join-Path $stage 'dictionary-setup')
    if ($LASTEXITCODE) { exit $LASTEXITCODE }

    Copy-Item -LiteralPath 'Setup-Dictionary.cmd', 'Setup-Dictionary.ps1', 'README.md',
        'ECDICT-NOTICE.md', 'CC-CEDICT-NOTICE.md' -Destination $stage
    Write-ThirdPartyNotices (Join-Path $stage 'THIRD-PARTY-NOTICES.txt')

    # Replace the previous publish only once the new package is complete.
    if (Test-Path -LiteralPath $output) {
        try {
            Rename-Item -LiteralPath $output -NewName (Split-Path -Leaf $backup)
        } catch {
            throw "Could not move the previous publish at '$output'. If CtrlLookup is running there, exit it from the tray and retry. $($_.Exception.Message)"
        }
    }
    try {
        Rename-Item -LiteralPath $stage -NewName (Split-Path -Leaf $output)
    } catch {
        if (Test-Path -LiteralPath $backup) {
            Rename-Item -LiteralPath $backup -NewName (Split-Path -Leaf $output)
        }
        throw
    }
    if (Test-Path -LiteralPath $backup) {
        Remove-Item -LiteralPath $backup -Recurse -Force
    }
} finally {
    try {
        if ($stage -and (Test-Path -LiteralPath $stage)) {
            Remove-Item -LiteralPath $stage -Recurse -Force
        }
    } finally {
        Pop-Location
    }
}
