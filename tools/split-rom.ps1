<#
.SYNOPSIS
    Divide un archivo de ROM (.bin, .iso, etc.) en partes menores a un
    tamaño máximo, listas para subir a GitHub sin necesitar Git LFS, y
    registra el juego en el catálogo data/games/games.json.

.DESCRIPTION
    Genera archivos "<nombre>.partNNN" y un manifiesto "rom.manifest.json"
    dentro de data/games/<Slug>/. El navegador (index.html) lee
    data/games/games.json para listar los juegos disponibles y, al elegir
    uno, descarga sus partes en orden y las une en memoria antes de
    arrancar el emulador.

.PARAMETER InputFile
    Ruta al archivo original (ej: rom-source\a.bin).

.PARAMETER Slug
    Identificador corto y único del juego (sin espacios), ej: "digimon-world".
    Se usa como nombre de carpeta dentro de data/games/.

.PARAMETER GameName
    Nombre visible del juego en el selector. Por defecto, igual a -Slug.

.PARAMETER Core
    Núcleo de EmulatorJS a usar (psx, snes, nes, genesis, etc). Por defecto "psx".

.PARAMETER Color
    Color de acento de la UI del emulador para este juego. Por defecto "#0066ff".

.PARAMETER Bios
    Ruta (relativa a la raíz del sitio) al archivo BIOS a usar. Por defecto
    "data/bios/scph5501.bin" (BIOS de PS1 SCPH-5501).

.PARAMETER MaxPartMB
    Tamaño máximo de cada parte en MB. Por defecto 90 (deja margen bajo
    el límite duro de 100MB de GitHub sin LFS).

.EXAMPLE
    .\tools\split-rom.ps1 -InputFile "rom-source\a.bin" -Slug "digimon-world" -GameName "Digimon World (USA)"

.EXAMPLE
    .\tools\split-rom.ps1 -InputFile "rom-source\ff7.bin" -Slug "ff7" -GameName "Final Fantasy VII (USA)" -MaxPartMB 80
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$InputFile,

    [Parameter(Mandatory = $true)]
    [string]$Slug,

    [string]$GameName,

    [string]$Core = "psx",

    [string]$Color = "#0066ff",

    [string]$Bios = "data/bios/scph5501.bin",

    [int]$MaxPartMB = 90
)

$ErrorActionPreference = "Stop"

if ($Slug -notmatch '^[a-z0-9][a-z0-9-]*$') {
    Write-Error "Slug invalido: '$Slug'. Usa minusculas, numeros y guiones (ej: digimon-world)."
    exit 1
}

if (-not $GameName) { $GameName = $Slug }

if (-not (Test-Path -LiteralPath $InputFile -PathType Leaf)) {
    Write-Error "No se encontro el archivo de entrada: $InputFile"
    exit 1
}

# Rutas de salida ancladas a la raiz del repo (carpeta que contiene tools/),
# sin importar desde donde se haya invocado el script.
$repoRoot = Split-Path -Parent $PSScriptRoot
$OutputDir = Join-Path $repoRoot "data/games/$Slug"
if (-not (Test-Path -LiteralPath $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}

$inputResolved = (Resolve-Path -LiteralPath $InputFile).Path
$baseName = [System.IO.Path]::GetFileName($InputFile)
$bufferSize = 1MB
$maxPartBytes = [int64]$MaxPartMB * 1MB
if ($maxPartBytes % $bufferSize -ne 0) {
    Write-Error "MaxPartMB debe ser un numero entero de MB (usa el buffer de 1MB como unidad)."
    exit 1
}

$totalSize = (Get-Item -LiteralPath $inputResolved).Length
$estimatedParts = [Math]::Ceiling($totalSize / $maxPartBytes)

Write-Host "Juego: $GameName (slug: $Slug)"
Write-Host "Archivo de entrada: $baseName ($([Math]::Round($totalSize / 1MB, 1)) MB)"
Write-Host "Tamano maximo por parte: $MaxPartMB MB"
Write-Host "Partes estimadas: $estimatedParts"
Write-Host ""

# Limpiar partes previas de este juego para no dejar restos huerfanos
Get-ChildItem -LiteralPath $OutputDir -Filter "*.part*" -ErrorAction SilentlyContinue | Remove-Item -Force

$sha256 = [System.Security.Cryptography.SHA256]::Create()
$buffer = New-Object byte[] ($bufferSize)
$partNames = New-Object System.Collections.Generic.List[string]

$fs = [System.IO.File]::OpenRead($inputResolved)
$outStream = $null
$bytesRemainingInPart = 0

try {
    while ($fs.Position -lt $fs.Length) {
        if ($null -eq $outStream) {
            $partName = "{0}.part{1:D3}" -f $baseName, ($partNames.Count + 1)
            $partPath = Join-Path $OutputDir $partName
            $outStream = [System.IO.File]::Create($partPath)
            $partNames.Add($partName)
            $bytesRemainingInPart = $maxPartBytes
            Write-Host "Escribiendo $partName..."
        }

        $toRead = [Math]::Min($buffer.Length, $bytesRemainingInPart)
        $read = $fs.Read($buffer, 0, $toRead)
        if ($read -eq 0) { break }

        $outStream.Write($buffer, 0, $read)
        $sha256.TransformBlock($buffer, 0, $read, $null, 0) | Out-Null
        $bytesRemainingInPart -= $read

        if ($bytesRemainingInPart -le 0) {
            $outStream.Close()
            $outStream = $null
        }
    }
}
finally {
    if ($null -ne $outStream) { $outStream.Close() }
    $fs.Close()
}

$sha256.TransformFinalBlock([byte[]]::new(0), 0, 0) | Out-Null
$hashHex = ($sha256.Hash | ForEach-Object { $_.ToString("x2") }) -join ""

$manifest = [ordered]@{
    originalName = $baseName
    size         = $totalSize
    sha256       = $hashHex
    maxPartBytes = $maxPartBytes
    parts        = $partNames
}

$manifestPath = Join-Path $OutputDir "rom.manifest.json"
($manifest | ConvertTo-Json) | Set-Content -LiteralPath $manifestPath -Encoding utf8

Write-Host ""
Write-Host "Listo. $($partNames.Count) partes generadas en '$OutputDir':"
foreach ($p in $partNames) {
    $sz = (Get-Item -LiteralPath (Join-Path $OutputDir $p)).Length
    Write-Host ("  {0}  ({1} MB)" -f $p, [Math]::Round($sz / 1MB, 2))
}
Write-Host "Manifiesto: $manifestPath"
Write-Host "SHA256 original: $hashHex"

# --- Actualizar el catalogo data/games/games.json ---
$catalogPath = Join-Path $repoRoot "data/games/games.json"
$catalog = @()
if (Test-Path -LiteralPath $catalogPath) {
    $existing = Get-Content -LiteralPath $catalogPath -Raw | ConvertFrom-Json
    if ($existing) { $catalog = @($existing) }
}

$catalog = @($catalog | Where-Object { $_.slug -ne $Slug })
$catalog += [ordered]@{
    slug = $Slug
    name = $GameName
    core = $Core
    color = $Color
    bios = $Bios
    dir  = "data/games/$Slug/"
}

# ConvertTo-Json colapsa arrays de un solo elemento a un objeto suelto
# (sin corchetes), lo que rompe el Array.isArray(...) del lado del
# navegador. Forzamos el envoltorio [] cuando queda un unico juego.
$catalogJson = $catalog | ConvertTo-Json
if ($catalog.Count -eq 1) { $catalogJson = "[`n$catalogJson`n]" }
$catalogJson | Set-Content -LiteralPath $catalogPath -Encoding utf8

Write-Host ""
Write-Host "Catalogo actualizado: $catalogPath ($($catalog.Count) juego(s) registrados)"
Write-Host ""
Write-Host "Verifica con: .\tools\verify-parts.ps1 -ManifestPath `"$manifestPath`""
