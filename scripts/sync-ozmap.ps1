#Requires -Version 5.1
<#
.SYNOPSIS
    Sincronizador semanal seguro de OZmap -> web/data/report.json y web/data/report.js.
    Respeta estrictamente limit <= 1000, paginacion por cursor (nextUrl/lastSeenId),
    pausas entre peticiones y backoff exponencial ante HTTP 429.

.EXAMPLE
    # Prueba segura solo enriqueciendo el estado ANZOATEGUI (sin descargar 2.9M prospectos)
    .\scripts\sync-ozmap.ps1 -EnrichState "ANZOATEGUI"

.EXAMPLE
    # Sincronizacion completa semanal (ejecutar fuera de horario laboral, ej. domingo 3:00 AM)
    .\scripts\sync-ozmap.ps1 -IncludeProspects
#>
param(
    [string]$EnrichState = "",
    [switch]$IncludeProspects,
    [int]$ProspectLimit = 1000,
    [int]$MaxProspectPages = 3500
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot "src\OzmapClient.ps1")

Import-OzmapEnv -EnvPath (Join-Path $repoRoot ".env")

function Resolve-ProjectState {
    param([string]$ProjectName)
    $n = $ProjectName.Trim().ToUpperInvariant()
    # Normalizar acentos comunes en nombres de estados
    $n = $n.Replace("Á", "A").Replace("É", "E").Replace("Í", "I").Replace("Ó", "O").Replace("Ú", "U")

    $knownMulti = @(
        "REPUBLICA DOMINICANA", "LA GUAIRA", "DELTA AMACURO", "NUEVA ESPARTA",
        "PUERTO ORDAZ", "PUERTO CABELLO", "PUERTO LA CRUZ", "SAN JUAN", "CIUDAD BOLIVAR"
    )
    foreach ($km in $knownMulti) {
        if ($n.StartsWith($km)) { return $km }
    }

    if ($n -match '^([A-Z]+)') {
        $tok = $matches[1]
        if ($tok -eq "MARGARITA") { return "NUEVA ESPARTA (MARGARITA)" }
        return $tok
    }
    return "OTROS"
}

function Test-PointInRing {
    param(
        [double]$Lng,
        [double]$Lat,
        $Ring
    )
    $inside = $false
    $count = $Ring.Count
    if ($count -lt 3) { return $false }

    $j = $count - 1
    for ($i = 0; $i -lt $count; $i++) {
        $xi = [double]$Ring[$i][0]; $yi = [double]$Ring[$i][1]
        $xj = [double]$Ring[$j][0]; $yj = [double]$Ring[$j][1]

        $intersect = (($yi -gt $Lat) -ne ($yj -gt $Lat)) -and `
            ($Lng -lt (($xj - $xi) * ($Lat - $yi) / (($yj - $yi) + 1e-15) + $xi))
        if ($intersect) { $inside = -not $inside }
        $j = $i
    }
    return $inside
}

function Get-PolygonBBox {
    param($Coords)
    if (-not $Coords -or $Coords.Count -eq 0) { return $null }
    $ring = $Coords[0]
    if (-not $ring -or $ring.Count -lt 3) { return $null }

    $minLng = [double]::PositiveInfinity; $maxLng = [double]::NegativeInfinity
    $minLat = [double]::PositiveInfinity; $maxLat = [double]::NegativeInfinity

    foreach ($pt in $ring) {
        $x = [double]$pt[0]; $y = [double]$pt[1]
        if ($x -lt $minLng) { $minLng = $x }
        if ($x -gt $maxLng) { $maxLng = $x }
        if ($y -lt $minLat) { $minLat = $y }
        if ($y -gt $maxLat) { $maxLat = $y }
    }
    return @{
        MinLng = $minLng; MaxLng = $maxLng
        MinLat = $minLat; MaxLat = $maxLat
        Ring   = $ring
    }
}

Write-Host "[1/5] Obteniendo catalogo de tipos de region..." -ForegroundColor Cyan
$rtResp = Invoke-OzmapGet -Path "/region-types" -Query @{ limit = 100; select = "name" }
$regionTypeMap = @{}
$regionTypesList = @()
foreach ($rt in $rtResp.rows) {
    $regionTypeMap[$rt.id] = $rt.name
    $regionTypesList += [PSCustomObject]@{ id = $rt.id; name = $rt.name }
}

Write-Host "[2/5] Obteniendo listado de proyectos (paginacion por cursor, limit=100)..." -ForegroundColor Cyan
$projectSelect = if ($IncludeProspects) { "name lat lng area" } else { "name lat lng" }
$rawProjects = Get-OzmapAllPages -Path "/projects" -Limit 100 -Select $projectSelect -MaxPages 20
Write-Host "      Proyectos obtenidos: $($rawProjects.Count)"

Write-Host "[3/5] Consultando total global de prospectos (limit=1)..." -ForegroundColor Cyan
$globalProspResp = Invoke-OzmapGet -Path "/prospects" -Query @{ limit = 1; select = "_id" }
$globalProspectsTotal = [int]$globalProspResp.total
Write-Host "      Prospectos globales en OZmap: $globalProspectsTotal"

Write-Host "[4/5] Enriqueciendo proyectos con Regiones y Condominios (limit=1)..." -ForegroundColor Cyan
$stateFilterUpper = $EnrichState.Trim().ToUpperInvariant()
$projectsOut = New-Object System.Collections.ArrayList
$projectPolygons = @{}

$idx = 0
foreach ($p in $rawProjects) {
    $idx++
    $st = Resolve-ProjectState -ProjectName $p.name
    $shouldEnrich = ([string]::IsNullOrWhiteSpace($stateFilterUpper)) -or ($st -eq $stateFilterUpper)

    $condos = $null
    $regionsOut = @()
    $hpVal = $null

    if ($shouldEnrich) {
        $fProj = '[{"property":"project","value":"' + $p.id + '","operator":"="}]'
        $bdResp = Invoke-OzmapGet -Path "/buildings" -Query @{ limit = 1; select = "_id"; filter = $fProj }
        $condos = [int]$bdResp.total

        $regSelect = if ($IncludeProspects) { "name regionType area" } else { "name regionType" }
        $regRows = Get-OzmapAllPages -Path "/regions" -Limit 100 -Select $regSelect -FilterJson $fProj -MaxPages 10
        foreach ($r in $regRows) {
            $rtName = if ($r.regionType -and $regionTypeMap.ContainsKey($r.regionType)) { $regionTypeMap[$r.regionType] } else { "Sin tipo" }
            $regionsOut += [PSCustomObject]@{
                id             = $r.id
                name           = $r.name
                regionTypeId   = $r.regionType
                regionTypeName = $rtName
                hp             = $null
                condominios    = $null
            }
        }

        if ($IncludeProspects -and $p.area -and $p.area.coordinates) {
            $bbox = Get-PolygonBBox -Coords $p.area.coordinates
            if ($bbox) { $projectPolygons[$p.id] = $bbox }
            $hpVal = 0
        }

        Write-Host ("      [{0}/{1}] {2} -> Condominios={3}, Regiones={4}" -f $idx, $rawProjects.Count, $p.name, $condos, $regionsOut.Count)
    }

    [void]$projectsOut.Add([PSCustomObject]@{
        id          = $p.id
        name        = $p.name
        state       = $st
        lat         = $p.lat
        lng         = $p.lng
        enriched    = $shouldEnrich
        hp          = $hpVal
        condominios = $condos
        regions     = $regionsOut
    })
}

if ($IncludeProspects) {
    Write-Host "[5/5] Sincronizando prospectos por cursor (limit=$ProspectLimit, select=coords)..." -ForegroundColor Yellow
    Assert-OzmapLimit -Limit $ProspectLimit
    $nextPath = "/prospects"
    $q = @{ limit = $ProspectLimit; select = "coords" }
    $page = 0
    $processed = 0

    while ($page -lt $MaxProspectPages) {
        $page++
        $resp = Invoke-OzmapGet -Path $nextPath -Query $q -NoCache
        if (-not $resp.rows -or $resp.rows.Count -eq 0) { break }

        foreach ($pr in $resp.rows) {
            $processed++
            if (-not $pr.coords -or $pr.coords.Count -lt 2) { continue }
            $lng = [double]$pr.coords[0]
            $lat = [double]$pr.coords[1]

            foreach ($projObj in $projectsOut) {
                if (-not $projectPolygons.ContainsKey($projObj.id)) { continue }
                $bb = $projectPolygons[$projObj.id]
                if ($lng -lt $bb.MinLng -or $lng -gt $bb.MaxLng -or $lat -lt $bb.MinLat -or $lat -gt $bb.MaxLat) { continue }
                if (Test-PointInRing -Lng $lng -Lat $lat -Ring $bb.Ring) {
                    $projObj.hp = ([int]$projObj.hp) + 1
                }
            }
        }

        if ($page % 25 -eq 0) {
            Write-Host ("      Pagina {0} -> {1} / {2} prospectos procesados..." -f $page, $processed, $globalProspectsTotal)
        }

        if ($resp.hasNextPage -and $resp.nextUrl) {
            $nextPath = $resp.nextUrl
            $q = @{}
        } else {
            break
        }
    }
} else {
    Write-Host "[5/5] Omitiendo descarga masiva de prospectos (ejecutar con -IncludeProspects fuera de horario laboral)." -ForegroundColor DarkYellow
}

$reportObj = [PSCustomObject]@{
    generatedAt          = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    sourceInstance       = $script:OzmapConfig.BaseUrl
    prospectsSynced      = [bool]$IncludeProspects
    globalProspectsTotal = $globalProspectsTotal
    enrichedStateFilter  = $EnrichState
    regionTypes          = $regionTypesList
    projects             = $projectsOut
}

$dataDir = Join-Path $repoRoot "web\data"
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null

$jsonPath = Join-Path $dataDir "report.json"
$jsPath = Join-Path $dataDir "report.js"

$jsonText = $reportObj | ConvertTo-Json -Depth 8 -Compress
[System.IO.File]::WriteAllText($jsonPath, $jsonText, [System.Text.UTF8Encoding]::new($false))
[System.IO.File]::WriteAllText($jsPath, "window.OZMAP_REPORT = $jsonText;", [System.Text.UTF8Encoding]::new($false))

Write-Host "OK -> Snapshot guardado en $jsonPath y $jsPath" -ForegroundColor Green
