<#
.SYNOPSIS
    Reconstruye un archivo a partir de sus partes (mismo orden que usara
    el navegador) y compara el SHA256 contra el guardado en el manifiesto.
    Sirve para confirmar que la division no corrompio nada antes de subir
    a GitHub, o despues de clonar/pull para confirmar que todo llego bien.

.PARAMETER ManifestPath
    Ruta al rom.manifest.json generado por split-rom.ps1.

.PARAMETER OutputFile
    Si se indica, guarda el archivo reconstruido ahi (por defecto no se
    guarda, solo se verifica el hash en memoria... en disco temporal).
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$ManifestPath,

    [string]$OutputFile
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
    Write-Error "No se encontro el manifiesto: $ManifestPath"
    exit 1
}

$manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json
$dir = Split-Path -Parent (Resolve-Path -LiteralPath $ManifestPath).Path

Write-Host "Archivo original: $($manifest.originalName) ($([Math]::Round($manifest.size / 1MB, 1)) MB)"
Write-Host "Partes esperadas: $($manifest.parts.Count)"

foreach ($p in $manifest.parts) {
    $partPath = Join-Path $dir $p
    if (-not (Test-Path -LiteralPath $partPath -PathType Leaf)) {
        Write-Error "Falta la parte: $partPath"
        exit 1
    }
}

$tempOut = $OutputFile
$removeTemp = $false
if (-not $tempOut) {
    $tempOut = [System.IO.Path]::GetTempFileName()
    $removeTemp = $true
}

$sha256 = [System.Security.Cryptography.SHA256]::Create()
$buffer = New-Object byte[] (1MB)
$outStream = [System.IO.File]::Create($tempOut)
$totalRead = 0

try {
    foreach ($p in $manifest.parts) {
        $partPath = Join-Path $dir $p
        $inStream = [System.IO.File]::OpenRead($partPath)
        try {
            while ($true) {
                $read = $inStream.Read($buffer, 0, $buffer.Length)
                if ($read -eq 0) { break }
                $outStream.Write($buffer, 0, $read)
                $sha256.TransformBlock($buffer, 0, $read, $null, 0) | Out-Null
                $totalRead += $read
            }
        }
        finally {
            $inStream.Close()
        }
    }
}
finally {
    $outStream.Close()
}

$sha256.TransformFinalBlock([byte[]]::new(0), 0, 0) | Out-Null
$hashHex = ($sha256.Hash | ForEach-Object { $_.ToString("x2") }) -join ""

Write-Host ""
Write-Host "Tamano reconstruido: $totalRead bytes (esperado: $($manifest.size))"
Write-Host "SHA256 reconstruido: $hashHex"
Write-Host "SHA256 esperado:     $($manifest.sha256)"

if ($removeTemp) { Remove-Item -LiteralPath $tempOut -Force }

if ($totalRead -eq [int64]$manifest.size -and $hashHex -eq $manifest.sha256) {
    Write-Host ""
    Write-Host "OK: las partes reconstruyen el archivo original exactamente." -ForegroundColor Green
    exit 0
}
else {
    Write-Host ""
    Write-Host "ERROR: la reconstruccion NO coincide con el original." -ForegroundColor Red
    exit 1
}
