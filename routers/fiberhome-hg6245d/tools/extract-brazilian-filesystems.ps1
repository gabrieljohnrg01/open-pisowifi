$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$FirmwareDir = Join-Path $Root 'firmware'
$RootfsImage = Join-Path $FirmwareDir 'rootfs.ubifs'
$AppImage = Join-Path $FirmwareDir 'app.ubifs'

$Command = Get-Command 'ubireader_extract_files.exe' -ErrorAction SilentlyContinue
$ExtractorPath = if ($Command) { $Command.Source } else { $null }

if (-not $ExtractorPath) {
    $Candidates = @(
        "$env:LOCALAPPDATA\Programs\Python\Python313\Scripts\ubireader_extract_files.exe",
        "$env:LOCALAPPDATA\Programs\Python\Python315\Scripts\ubireader_extract_files.exe",
        "$env:APPDATA\Python\Python313\Scripts\ubireader_extract_files.exe",
        "$env:APPDATA\Python\Python315\Scripts\ubireader_extract_files.exe"
    )
    foreach ($Candidate in $Candidates) {
        if (Test-Path $Candidate) {
            $ExtractorPath = $Candidate
            break
        }
    }
}

if (-not $ExtractorPath) {
    throw 'ubireader_extract_files.exe was not found. Install ubi_reader for Python 3.13 or 3.15, or add its Scripts folder to PATH.'
}
if (-not (Test-Path $RootfsImage)) { throw "Missing Brazilian rootfs: $RootfsImage" }
if (-not (Test-Path $AppImage)) { throw "Missing Brazilian app: $AppImage" }

$OutputRoot = Join-Path $Root 'extracted-brazilian'
$OutputZip = Join-Path $Root 'Brazilian-HG6245D-filesystem-trees.zip'
if (Test-Path $OutputRoot) { Remove-Item $OutputRoot -Recurse -Force }
if (Test-Path $OutputZip) { Remove-Item $OutputZip -Force }
New-Item -ItemType Directory -Path $OutputRoot | Out-Null

$Targets = @(
    @{ Name = 'rootfs'; Image = $RootfsImage },
    @{ Name = 'app'; Image = $AppImage }
)
foreach ($Target in $Targets) {
    $Destination = Join-Path $OutputRoot $Target.Name
    Write-Host "Extracting Brazilian $($Target.Name) filesystem..." -ForegroundColor Cyan
    & $ExtractorPath -o $Destination $Target.Image
    if ($LASTEXITCODE -ne 0) {
        throw "UBIFS extraction failed for $($Target.Name) (exit code $LASTEXITCODE)."
    }
}

$ManifestPath = Join-Path $OutputRoot 'FILE-MANIFEST.tsv'
$Manifest = Get-ChildItem $OutputRoot -File -Recurse -Force |
    Where-Object { $_.FullName -ne $ManifestPath } |
    ForEach-Object {
        $Hash = Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256
        [PSCustomObject]@{
            RelativePath = $_.FullName.Substring($OutputRoot.Length + 1)
            Length = $_.Length
            SHA256 = $Hash.Hash.ToLowerInvariant()
        }
    }
$Manifest | Export-Csv -LiteralPath $ManifestPath -Delimiter "`t" -NoTypeInformation -Encoding UTF8

Compress-Archive -Path (Join-Path $OutputRoot '*') -DestinationPath $OutputZip -CompressionLevel Optimal
Write-Host ''
Write-Host "Completed: $OutputZip" -ForegroundColor Green
Write-Host 'This archive contains only the Brazilian firmware filesystem trees.'
Write-Host 'Upload the ZIP for the native service/web/CGI inspection.'
