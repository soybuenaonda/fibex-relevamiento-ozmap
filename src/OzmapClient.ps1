#Requires -Version 5.1
<#
.SYNOPSIS
    Cliente seguro para la API v2 de OZmap siguiendo los limites y buenas practicas oficiales.
    Documentacion: https://ozmap.stoplight.io/docs/ozmap/1e02def2e65d7-api-limits-and-best-practices
#>

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$script:OzmapConfig = @{
    BaseUrl         = $null
    ClientId        = $null
    ClientSecret    = $null
    MaxLimit        = 100
    RequestDelayMs  = 250
    CacheTtlSeconds = 300
    HardApiLimit    = 1000
}

$script:OzmapAuth = @{
    AccessToken = $null
    ObtainedAt  = [datetime]::MinValue
    ExpiresAt   = $null
}

$script:OzmapCache = @{}
$script:LastRequestAt = [datetime]::MinValue

function Import-OzmapEnv {
    param(
        [string]$EnvPath = (Join-Path (Split-Path -Parent $PSScriptRoot) ".env")
    )

    if (-not (Test-Path $EnvPath)) {
        throw "No se encontro el archivo .env en: $EnvPath. Copia .env.example a .env y completa tus credenciales."
    }

    Get-Content -Path $EnvPath -Encoding UTF8 | ForEach-Object {
        $line = $_.Trim()
        if ($line -and -not $line.StartsWith("#")) {
            $eqIndex = $line.IndexOf("=")
            if ($eqIndex -gt 0) {
                $key = $line.Substring(0, $eqIndex).Trim()
                $val = $line.Substring($eqIndex + 1).Trim().Trim('"').Trim("'")
                switch ($key) {
                    "OZMAP_BASE_URL"          { $script:OzmapConfig.BaseUrl = $val.TrimEnd("/") }
                    "OZMAP_CLIENT_ID"         { $script:OzmapConfig.ClientId = $val }
                    "OZMAP_CLIENT_SECRET"     { $script:OzmapConfig.ClientSecret = $val }
                    "OZMAP_MAX_LIMIT"         { $script:OzmapConfig.MaxLimit = [int]$val }
                    "OZMAP_REQUEST_DELAY_MS"  { $script:OzmapConfig.RequestDelayMs = [int]$val }
                    "OZMAP_CACHE_TTL_SECONDS" { $script:OzmapConfig.CacheTtlSeconds = [int]$val }
                }
            }
        }
    }

    if (-not $script:OzmapConfig.BaseUrl -or -not $script:OzmapConfig.ClientId -or -not $script:OzmapConfig.ClientSecret) {
        throw "Faltan OZMAP_BASE_URL, OZMAP_CLIENT_ID o OZMAP_CLIENT_SECRET en .env."
    }

    Assert-OzmapLimit -Limit $script:OzmapConfig.MaxLimit
}

function Assert-OzmapLimit {
    param([int]$Limit)

    if ($Limit -le 0 -or $Limit -gt $script:OzmapConfig.HardApiLimit) {
        throw "ValidationError local: 'limit' ($Limit) debe estar entre 1 y $($script:OzmapConfig.HardApiLimit) segun la politica de OZmap."
    }
}

function Wait-OzmapThrottle {
    if ($script:OzmapConfig.RequestDelayMs -le 0) { return }
    $elapsedMs = ([datetime]::UtcNow - $script:LastRequestAt).TotalMilliseconds
    if ($elapsedMs -lt $script:OzmapConfig.RequestDelayMs) {
        $waitMs = [int][math]::Ceiling($script:OzmapConfig.RequestDelayMs - $elapsedMs)
        if ($waitMs -gt 0) {
            Start-Sleep -Milliseconds $waitMs
        }
    }
    $script:LastRequestAt = [datetime]::UtcNow
}

function Get-OzmapToken {
    param([switch]$ForceRefresh)

    if (-not $ForceRefresh -and $script:OzmapAuth.AccessToken) {
        return $script:OzmapAuth.AccessToken
    }

    $tokenUrl = "$($script:OzmapConfig.BaseUrl)/auth/token"
    $body = @{
        clientId     = $script:OzmapConfig.ClientId
        clientSecret = $script:OzmapConfig.ClientSecret
    } | ConvertTo-Json -Compress

    $headers = @{
        "Accept"       = "application/json"
        "Content-Type" = "application/json"
    }

    Wait-OzmapThrottle
    $resp = Invoke-RestMethod -Method Post -Uri $tokenUrl -Headers $headers -Body $body -TimeoutSec 30

    if (-not $resp.accessToken) {
        throw "No se recibio 'accessToken' desde $tokenUrl."
    }

    $script:OzmapAuth.AccessToken = $resp.accessToken
    $script:OzmapAuth.ObtainedAt = [datetime]::UtcNow
    $script:OzmapAuth.ExpiresAt = $resp.expiresAt

    return $script:OzmapAuth.AccessToken
}

function New-OzmapQueryString {
    param([hashtable]$Params)

    if (-not $Params -or $Params.Count -eq 0) { return "" }
    $pairs = foreach ($k in ($Params.Keys | Sort-Object)) {
        $v = $Params[$k]
        if ($null -ne $v -and "$v" -ne "") {
            "$([System.Uri]::EscapeDataString($k))=$([System.Uri]::EscapeDataString([string]$v))"
        }
    }
    if ($pairs.Count -eq 0) { return "" }
    return "?" + ($pairs -join "&")
}

function Invoke-OzmapGet {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [hashtable]$Query = @{},
        [switch]$NoCache,
        [int]$MaxRetries = 4
    )

    if ($Query.ContainsKey("limit")) {
        Assert-OzmapLimit -Limit ([int]$Query["limit"])
    }

    # Permitir rutas absolutas o relativas (ej. nextUrl de paginacion)
    if ($Path.StartsWith("http://") -or $Path.StartsWith("https://")) {
        $fullUrl = $Path
    } elseif ($Path.StartsWith("/api/v2/")) {
        $uriObj = [System.Uri]$script:OzmapConfig.BaseUrl
        $origin = "$($uriObj.Scheme)://$($uriObj.Authority)"
        $fullUrl = "$origin$Path"
    } else {
        $cleanPath = "/" + $Path.TrimStart("/")
        $qs = New-OzmapQueryString -Params $Query
        $fullUrl = "$($script:OzmapConfig.BaseUrl)$cleanPath$qs"
    }

    # Cache TTL en memoria (1-10 min recomendado por OZmap)
    if (-not $NoCache -and $script:OzmapConfig.CacheTtlSeconds -gt 0 -and $script:OzmapCache.ContainsKey($fullUrl)) {
        $entry = $script:OzmapCache[$fullUrl]
        if (([datetime]::UtcNow - $entry.SavedAt).TotalSeconds -lt $script:OzmapConfig.CacheTtlSeconds) {
            return $entry.Data
        }
        $script:OzmapCache.Remove($fullUrl)
    }

    $attempt = 0
    $retriedAuth = $false

    while ($true) {
        $attempt++
        $token = Get-OzmapToken
        $headers = @{
            "Accept"        = "application/json"
            "Authorization" = $token
        }

        Wait-OzmapThrottle

        try {
            $response = Invoke-RestMethod -Method Get -Uri $fullUrl -Headers $headers -TimeoutSec 60

            if (-not $NoCache -and $script:OzmapConfig.CacheTtlSeconds -gt 0) {
                $script:OzmapCache[$fullUrl] = @{
                    SavedAt = [datetime]::UtcNow
                    Data    = $response
                }
            }

            return $response
        }
        catch {
            $statusCode = $null
            $errorBody = ""
            if ($_.Exception.Response) {
                try {
                    $statusCode = [int]$_.Exception.Response.StatusCode
                    $stream = $_.Exception.Response.GetResponseStream()
                    if ($stream) {
                        $reader = New-Object System.IO.StreamReader($stream)
                        $errorBody = $reader.ReadToEnd()
                        $reader.Close()
                    }
                } catch {}
            }

            # 401: renovar token una vez
            if ($statusCode -eq 401 -and -not $retriedAuth) {
                $retriedAuth = $true
                Get-OzmapToken -ForceRefresh | Out-Null
                continue
            }

            # 422: error de validacion (por ejemplo limit > 1000) -> no reintentar
            if ($statusCode -eq 422) {
                throw "HTTP 422 Unprocessable Entity en $fullUrl. Detalle: $errorBody"
            }

            # 429: Too Many Requests -> exponential backoff
            if ($statusCode -eq 429 -and $attempt -le $MaxRetries) {
                $backoffSec = [math]::Pow(2, $attempt) + (Get-Random -Minimum 0 -Maximum 2)
                Write-Warning "HTTP 429 (Rate Limit) en $fullUrl. Esperando $backoffSec s antes de reintentar ($attempt/$MaxRetries)..."
                Start-Sleep -Seconds $backoffSec
                continue
            }

            # 5xx transitorio -> exponential backoff
            if ($statusCode -ge 500 -and $statusCode -lt 600 -and $attempt -le $MaxRetries) {
                $backoffSec = [math]::Pow(2, $attempt)
                Write-Warning "HTTP $statusCode en $fullUrl. Esperando $backoffSec s antes de reintentar ($attempt/$MaxRetries)..."
                Start-Sleep -Seconds $backoffSec
                continue
            }

            throw "Error HTTP $statusCode en $fullUrl : $($_.Exception.Message) $errorBody"
        }
    }
}

function Get-OzmapAllPages {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [int]$Limit = 100,
        [string]$Select = "",
        [string]$FilterJson = "",
        [string]$SortJson = "",
        [int]$MaxPages = 50
    )

    Assert-OzmapLimit -Limit $Limit

    $query = @{ limit = $Limit }
    if ($Select)     { $query["select"] = $Select }
    if ($FilterJson) { $query["filter"] = $FilterJson }
    if ($SortJson)   { $query["sort"] = $SortJson }

    $items = New-Object System.Collections.ArrayList
    $pageCount = 0
    $nextPath = $Path
    $currentQuery = $query

    while ($pageCount -lt $MaxPages) {
        $pageCount++
        $resp = Invoke-OzmapGet -Path $nextPath -Query $currentQuery

        # Modelo 1: cursor-based ({ data, pageInfo: { hasNextPage, nextUrl } })
        if ($null -ne $resp.PSObject.Properties["data"] -and $null -ne $resp.PSObject.Properties["pageInfo"]) {
            foreach ($row in $resp.data) { [void]$items.Add($row) }
            if ($resp.pageInfo.hasNextPage -and $resp.pageInfo.nextUrl) {
                $nextPath = $resp.pageInfo.nextUrl
                $currentQuery = @{}
                continue
            }
            break
        }

        # Modelo 2: clasico ({ total, count, rows, start, limit })
        if ($null -ne $resp.PSObject.Properties["rows"]) {
            foreach ($row in $resp.rows) { [void]$items.Add($row) }
            $total = [int]$resp.total
            if ($items.Count -ge $total -or $resp.rows.Count -eq 0 -or $resp.rows.Count -lt $Limit) {
                break
            }
            # Siguiente pagina
            $nextQuery = @{}
            foreach ($k in $query.Keys) { $nextQuery[$k] = $query[$k] }
            $nextQuery["page"] = $pageCount + 1
            $nextPath = $Path
            $currentQuery = $nextQuery
            continue
        }

        # Si devuelve array directo
        if ($resp -is [System.Array]) {
            foreach ($row in $resp) { [void]$items.Add($row) }
        }
        break
    }

    return $items
}
