$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Extractor = Get-Command 'ubireader_extract_files.exe' -ErrorAction SilentlyContinue

if (-not $Extractor) {
    $Candidates = @(
        "$env:LOCALAPPDATA\Programs\Python\Python313\Scripts\ubireader_extract_files.exe",
        "$env:LOCALAPPDATA\Programs\Python\Python315\Scripts\ubireader_extract_files.exe"
    )
    foreach ($Candidate in $Candidates) {
        if (Test-Path $Candidate) {
            $Extractor = Get-Item $Candidate
            break
        }
    }
}

if (-not $Extractor) {
    throw 'ubireader_extract_files.exe was not found. Install ubi_reader in Python 3.13/3.15 or add its Scripts folder to PATH.'
}

$OutputRoot = Join-Path $Root 'extracted-filetrees'
$OutputZip = Join-Path $Root 'RP2725-UBIFS-filetrees.zip'
if (Test-Path $OutputRoot) { Remove-Item $OutputRoot -Recurse -Force }
if (Test-Path $OutputZip) { Remove-Item $OutputZip -Force }
New-Item -ItemType Directory -Path $OutputRoot | Out-Null

$FirmwareSets = @(
    @{ Name = 'Brazilian'; Source = Join-Path $Root 'Brazilian' },
    @{ Name = 'KiTifi-v0.57'; Source = Join-Path $Root 'KiTifi-v0.57' }
)

foreach ($Set in $FirmwareSets) {
    foreach ($Partition in @('rootfs', 'app')) {
        $Image = Join-Path $Set.Source "$Partition.ubifs"
        if (-not (Test-Path $Image)) {
            throw "Missing input partition: $Image"
        }
        $Destination = Join-Path $OutputRoot "$($Set.Name)-$Partition"
        Write-Host "Extracting $($Set.Name) $Partition..." -ForegroundColor Cyan
        & $Extractor.FullName -o $Destination $Image
        if ($LASTEXITCODE -ne 0) {
            throw "UBIFS extraction failed for $Image (exit code $LASTEXITCODE)"
        }
    }
}

Compress-Archive -Path (Join-Path $OutputRoot '*') -DestinationPath $OutputZip -CompressionLevel Optimal
Write-Host ''
Write-Host "Created: $OutputZip" -ForegroundColor Green
Write-Host 'Upload this ZIP so the two firmware filesystem trees can be compared.'
