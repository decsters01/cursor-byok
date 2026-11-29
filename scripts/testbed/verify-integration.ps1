<#
.SYNOPSIS
    Verifica, somente leitura, a integracao do testbed portable do cursor-byok.

.DESCRIPTION
    Fase 1 / item 2 do testbed portable Windows.

    Executa apenas requisicoes GET e leitura de log. Itens obrigatorios:
      - GET /__byok-api__/healthz                       -> 204 sem corpo
      - GET /__byok-api__/api/models                    -> 200 com JSON valido (array)
      - GET /__byok-api__/api/overview                  -> 200 com JSON valido (objeto)
      - GET /__byok-api__/api/harness/cursor/status     -> 200 com JSON valido contendo
                                                           ca (string) e settings_applied (bool)

    Itens informativos (nao derrubam o exit code):
      - GET /__byok-api__/api/settings/ports            -> 200 com JSON valido
      - GET /__byok-api__/api/plugins                   -> 200 com JSON valido
      - varredura do log por panicked, ERROR, failed to, could not route, fallback

    Achados da varredura de log sao AVISOS: aparecem no resumo, mas nao alteram o exit code.
    Exit code 1 quando qualquer item obrigatorio falha; 0 caso contrario.

    O script nunca escreve configuracao do Cursor, nunca instala CA e nunca ativa takeover.

.PARAMETER Port
    Porta de servico descoberta por run-testbed.ps1 (obrigatoria).

.PARAMETER LogPath
    Caminho do log a varrer. Padrao: log_path do snapshot.json em %TEMP%\cursor-byok-testbed.

.PARAMETER TimeoutSeconds
    Prazo total, em segundos, para as requisicoes GET. Padrao: 10.

.PARAMETER SnapshotPath
    Caminho do snapshot. Padrao: %TEMP%\cursor-byok-testbed\snapshot.json.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\testbed\verify-integration.ps1 -Port 3000
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [int]$Port,

    [string]$LogPath = '',
    [int]$TimeoutSeconds = 10,
    [string]$SnapshotPath = ''
)

$ErrorActionPreference = 'Stop'

$script:HealthPath = '/__byok-api__/healthz'
$script:ModelsPath = '/__byok-api__/api/models'
$script:OverviewPath = '/__byok-api__/api/overview'
$script:HarnessPath = '/__byok-api__/api/harness/cursor/status'
$script:PortsPath = '/__byok-api__/api/settings/ports'
$script:PluginsPath = '/__byok-api__/api/plugins'

$script:Results = New-Object System.Collections.ArrayList

function Add-Result {
    param(
        [string]$Area,
        [string]$Name,
        [string]$Status,
        [string]$Detail
    )
    $null = $script:Results.Add([pscustomobject]@{
        Area   = $Area
        Name   = $Name
        Status = $Status
        Detail = $Detail
    })
}

function Invoke-LocalGet {
    # Retorna objeto com StatusCode, Body (string) e Error. Nunca lanca excecao.
    param([string]$Path, [int]$TimeoutSeconds = 10)

    $url = 'http://127.0.0.1:' + $Port + $Path
    $result = [pscustomobject]@{
        Url        = $url
        StatusCode = 0
        Body       = ''
        Error      = $null
    }
    try {
        $request = [System.Net.WebRequest]::Create($url)
        $request.Method = 'GET'
        $request.Timeout = [Math]::Max(1000, $TimeoutSeconds * 1000)
        $request.ReadWriteTimeout = [Math]::Max(1000, $TimeoutSeconds * 1000)
        $request.Proxy = $null
        $request.Accept = 'application/json'

        $response = $request.GetResponse()
        try {
            $result.StatusCode = [int]$response.StatusCode
            $stream = $response.GetResponseStream()
            if ($null -ne $stream) {
                $reader = New-Object System.IO.StreamReader($stream)
                try {
                    $result.Body = $reader.ReadToEnd()
                } finally {
                    $reader.Dispose()
                    $stream.Dispose()
                }
            }
        } finally {
            $response.Close()
        }
    } catch [System.Net.WebException] {
        $webResponse = $_.Exception.Response
        if ($null -ne $webResponse) {
            try {
                $result.StatusCode = [int]$webResponse.StatusCode
                $stream = $webResponse.GetResponseStream()
                if ($null -ne $stream) {
                    $reader = New-Object System.IO.StreamReader($stream)
                    try { $result.Body = $reader.ReadToEnd() } finally { $reader.Dispose(); $stream.Dispose() }
                }
            } catch {
                $result.Error = $_.Exception.Message
            } finally {
                $webResponse.Close()
            }
            if ($null -eq $result.Error) {
                $result.Error = 'HTTP ' + $result.StatusCode
            }
        } else {
            $result.Error = $_.Exception.Message
        }
    } catch {
        $result.Error = $_.Exception.Message
    }
    return $result
}

function Test-JsonBody {
    # Devolve objeto com IsJson (bool) e Value. Nao da para testar por $null:
    # em PowerShell 5.1 o JSON "[]" e convertido para nada.
    param([string]$Body, [System.Collections.ArrayList]$Notes)
    $outcome = [pscustomobject]@{ IsJson = $false; Value = $null }
    if ([string]::IsNullOrWhiteSpace($Body)) {
        $null = $Notes.Add('corpo vazio')
        return $outcome
    }
    try {
        $outcome.Value = $Body | ConvertFrom-Json
        $outcome.IsJson = $true
    } catch {
        $null = $Notes.Add('JSON invalido: ' + $_.Exception.Message)
    }
    return $outcome
}

function Get-JsonRootShape {
    param([string]$Body)
    if ([string]::IsNullOrWhiteSpace($Body)) { return '' }
    $trimmed = $Body.Trim()
    if ($trimmed.Length -eq 0) { return '' }
    $first = $trimmed.Substring(0, 1)
    if ($first -eq '[') { return 'array' }
    if ($first -eq '{') { return 'object' }
    return 'scalar'
}

function Get-PropertyOrDefault {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Resolve-LogPath {
    param([string]$ExplicitPath, [string]$SnapshotFile)
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath) -and (Test-Path -LiteralPath $ExplicitPath)) {
        return $ExplicitPath
    }
    if (Test-Path -LiteralPath $SnapshotFile) {
        try {
            $snapshot = Get-Content -LiteralPath $SnapshotFile -Raw -ErrorAction Stop | ConvertFrom-Json
            $candidate = Get-PropertyOrDefault -Object $snapshot -Name 'log_path'
            if (-not [string]::IsNullOrWhiteSpace([string]$candidate) -and (Test-Path -LiteralPath ([string]$candidate))) {
                return [string]$candidate
            }
            $appLog = Get-PropertyOrDefault -Object $snapshot -Name 'app_log_path'
            if (-not [string]::IsNullOrWhiteSpace([string]$appLog) -and (Test-Path -LiteralPath ([string]$appLog))) {
                return [string]$appLog
            }
        } catch {
            return ''
        }
    }
    return ''
}

# ---------------------------------------------------------------- checagens

# 1. healthz: 204 e corpo vazio.
$health = Invoke-LocalGet -Path $script:HealthPath -TimeoutSeconds $TimeoutSeconds
if ($health.StatusCode -eq 204) {
    $bodyLength = 0
    if (-not [string]::IsNullOrEmpty($health.Body)) { $bodyLength = $health.Body.Length }
    Add-Result -Area 'Servico' -Name 'healthz 204' -Status 'PASS' -Detail ($health.Url + ' corpo_bytes=' + $bodyLength)
} else {
    $detail = $health.Url
    if ($health.StatusCode -gt 0) { $detail = $detail + ' status=' + $health.StatusCode }
    if (-not [string]::IsNullOrWhiteSpace($health.Error)) { $detail = $detail + ' erro=' + $health.Error }
    Add-Result -Area 'Servico' -Name 'healthz 204' -Status 'FAIL' -Detail $detail
}

# 2. /api/models: 200 + JSON valido.
$modelsResponse = Invoke-LocalGet -Path $script:ModelsPath -TimeoutSeconds $TimeoutSeconds
$modelNotes = New-Object System.Collections.ArrayList
$modelsParsed = $null
if ($modelsResponse.StatusCode -eq 200) {
    $modelsParsed = Test-JsonBody -Body $modelsResponse.Body -Notes $modelNotes
}
if ($modelsResponse.StatusCode -eq 200 -and $null -ne $modelsParsed -and $modelsParsed.IsJson) {
    $modelsJson = $modelsParsed.Value
    $shape = Get-JsonRootShape -Body $modelsResponse.Body
    $modelCount = @($modelsJson).Count
    if ($shape -eq 'array') {
        Add-Result -Area 'Catalogo' -Name 'GET /api/models' -Status 'PASS' -Detail ('200 JSON valido (array), modelos=' + $modelCount)
    } else {
        Add-Result -Area 'Catalogo' -Name 'GET /api/models' -Status 'FAIL' -Detail ('200 mas raiz do JSON e ' + $shape + ', esperado array')
    }
} else {
    $detail = 'status=' + $modelsResponse.StatusCode
    if (-not [string]::IsNullOrWhiteSpace($modelsResponse.Error)) { $detail = $detail + ' erro=' + $modelsResponse.Error }
    if ($modelNotes.Count -gt 0) { $detail = $detail + ' ' + ($modelNotes -join '; ') }
    Add-Result -Area 'Catalogo' -Name 'GET /api/models' -Status 'FAIL' -Detail $detail
}

# 3. /api/overview: 200 + JSON valido.
$overviewResponse = Invoke-LocalGet -Path $script:OverviewPath -TimeoutSeconds $TimeoutSeconds
$overviewNotes = New-Object System.Collections.ArrayList
$overviewParsed = $null
if ($overviewResponse.StatusCode -eq 200) {
    $overviewParsed = Test-JsonBody -Body $overviewResponse.Body -Notes $overviewNotes
}
if ($overviewResponse.StatusCode -eq 200 -and $null -ne $overviewParsed -and $overviewParsed.IsJson) {
    $overviewJson = $overviewParsed.Value
    $shape = Get-JsonRootShape -Body $overviewResponse.Body
    if ($shape -ne 'object') {
        Add-Result -Area 'Observabilidade' -Name 'GET /api/overview' -Status 'FAIL' -Detail ('200 mas raiz do JSON e ' + $shape + ', esperado objeto')
    } else {
        $hasMetrics = $null -ne (Get-PropertyOrDefault -Object $overviewJson -Name 'metrics')
        $detail = '200 JSON valido (objeto)'
        if (-not $hasMetrics) { $detail = $detail + ' (sem campo metrics)' }
        Add-Result -Area 'Observabilidade' -Name 'GET /api/overview' -Status 'PASS' -Detail $detail
    }
} else {
    $detail = 'status=' + $overviewResponse.StatusCode
    if (-not [string]::IsNullOrWhiteSpace($overviewResponse.Error)) { $detail = $detail + ' erro=' + $overviewResponse.Error }
    if ($overviewNotes.Count -gt 0) { $detail = $detail + ' ' + ($overviewNotes -join '; ') }
    Add-Result -Area 'Observabilidade' -Name 'GET /api/overview' -Status 'FAIL' -Detail $detail
}

# 4. status do harness: ca e settings_applied.
$harnessResponse = Invoke-LocalGet -Path $script:HarnessPath -TimeoutSeconds $TimeoutSeconds
$harnessNotes = New-Object System.Collections.ArrayList
$harnessParsed = $null
if ($harnessResponse.StatusCode -eq 200) {
    $harnessParsed = Test-JsonBody -Body $harnessResponse.Body -Notes $harnessNotes
}
if ($harnessResponse.StatusCode -eq 200 -and $null -ne $harnessParsed -and $harnessParsed.IsJson) {
    $harnessJson = $harnessParsed.Value
    $caValue = Get-PropertyOrDefault -Object $harnessJson -Name 'ca'
    $settingsApplied = Get-PropertyOrDefault -Object $harnessJson -Name 'settings_applied'
    $integrationValue = Get-PropertyOrDefault -Object $harnessJson -Name 'integration'

    $caValid = ($caValue -is [string]) -and (-not [string]::IsNullOrWhiteSpace($caValue))
    $settingsValid = ($settingsApplied -is [bool])

    if ($caValid -and $settingsValid) {
        $detail = 'ca=' + $caValue + ' settings_applied=' + $settingsApplied
        if ($null -ne $integrationValue) { $detail = $detail + ' integration=' + $integrationValue }
        Add-Result -Area 'Harness' -Name 'GET /api/harness/cursor/status' -Status 'PASS' -Detail $detail
    } else {
        $detail = 'campos ausentes ou invalidos'
        if (-not $caValid) { $detail = $detail + ' ca=' + [string]$caValue }
        if (-not $settingsValid) { $detail = $detail + ' settings_applied=' + [string]$settingsApplied }
        Add-Result -Area 'Harness' -Name 'GET /api/harness/cursor/status' -Status 'FAIL' -Detail $detail
    }

    if ($null -ne $settingsApplied -and $settingsApplied -eq $true) {
        Add-Result -Area 'Takeover' -Name 'settings_applied=false' -Status 'WARN' -Detail 'takeover aparece aplicado; confirme antes de qualquer run real'
    } else {
        Add-Result -Area 'Takeover' -Name 'settings_applied=false' -Status 'PASS' -Detail 'Cursor nao foi alterado por este testbed'
    }
} else {
    $detail = 'status=' + $harnessResponse.StatusCode
    if (-not [string]::IsNullOrWhiteSpace($harnessResponse.Error)) { $detail = $detail + ' erro=' + $harnessResponse.Error }
    if ($harnessNotes.Count -gt 0) { $detail = $detail + ' ' + ($harnessNotes -join '; ') }
    Add-Result -Area 'Harness' -Name 'GET /api/harness/cursor/status' -Status 'FAIL' -Detail $detail
}

# 5. informativos: portas e plugins (nao bloqueiam).
$portsResponse = Invoke-LocalGet -Path $script:PortsPath -TimeoutSeconds $TimeoutSeconds
$portsNotes = New-Object System.Collections.ArrayList
$portsParsed = $null
if ($portsResponse.StatusCode -eq 200) {
    $portsParsed = Test-JsonBody -Body $portsResponse.Body -Notes $portsNotes
}
if ($null -ne $portsParsed -and $portsParsed.IsJson) {
    $portsJson = $portsParsed.Value
    Add-Result -Area 'Config de servidor' -Name 'GET /api/settings/ports' -Status 'PASS' -Detail ('service_port=' + [string](Get-PropertyOrDefault -Object $portsJson -Name 'service_port') + ' proxy_port=' + [string](Get-PropertyOrDefault -Object $portsJson -Name 'proxy_port'))
} else {
    Add-Result -Area 'Config de servidor' -Name 'GET /api/settings/ports' -Status 'WARN' -Detail ('status=' + $portsResponse.StatusCode)
}

$pluginsResponse = Invoke-LocalGet -Path $script:PluginsPath -TimeoutSeconds $TimeoutSeconds
$pluginsNotes = New-Object System.Collections.ArrayList
$pluginsParsed = $null
if ($pluginsResponse.StatusCode -eq 200) {
    $pluginsParsed = Test-JsonBody -Body $pluginsResponse.Body -Notes $pluginsNotes
}
if ($null -ne $pluginsParsed -and $pluginsParsed.IsJson) {
    Add-Result -Area 'Plugins' -Name 'GET /api/plugins' -Status 'PASS' -Detail ('200 JSON valido, plugins=' + @($pluginsParsed.Value).Count)
} else {
    Add-Result -Area 'Plugins' -Name 'GET /api/plugins' -Status 'WARN' -Detail ('status=' + $pluginsResponse.StatusCode)
}

# 6. varredura do log:
$resolvedSnapshot = $SnapshotPath
if ([string]::IsNullOrWhiteSpace($resolvedSnapshot)) {
    $resolvedSnapshot = Join-Path $env:TEMP 'cursor-byok-testbed\snapshot.json'
}
$resolvedLog = Resolve-LogPath -ExplicitPath $LogPath -SnapshotFile $resolvedSnapshot

$patterns = @(
    # Case-sensitive de proposito: o nivel de log e ERROR em maiusculas, e
    # Select-String e case-insensitive por padrao (o que casaria "argument error").
    [pscustomobject]@{ Name = 'panicked'; Regex = 'panicked' },
    [pscustomobject]@{ Name = 'ERROR'; Regex = '\bERROR\b' },
    [pscustomobject]@{ Name = 'failed to'; Regex = 'failed to' },
    [pscustomobject]@{ Name = 'could not route'; Regex = 'could not route' },
    [pscustomobject]@{ Name = 'fallback'; Regex = 'fallback' }
)

if ([string]::IsNullOrWhiteSpace($resolvedLog)) {
    Add-Result -Area 'Log' -Name 'varredura de log' -Status 'WARN' -Detail 'nenhum log encontrado (snapshot sem log_path e -LogPath ausente)'
} else {
    Add-Result -Area 'Log' -Name 'log localizado' -Status 'PASS' -Detail $resolvedLog
    $lines = @()
    try {
        $lines = @(Get-Content -LiteralPath $resolvedLog -ErrorAction Stop)
    } catch {
        $lines = @()
        Add-Result -Area 'Log' -Name 'leitura do log' -Status 'WARN' -Detail $_.Exception.Message
    }
    foreach ($pattern in $patterns) {
        $hits = @($lines | Select-String -Pattern $pattern.Regex -AllMatches -CaseSensitive -ErrorAction SilentlyContinue)
        if ($hits.Count -eq 0) {
            Add-Result -Area 'Log' -Name ('varredura: ' + $pattern.Name) -Status 'PASS' -Detail 'nenhuma ocorrencia'
        } else {
            $first = $hits[0]
            $snippet = ([string]$first.Line).Trim()
            if ($snippet.Length -gt 160) { $snippet = $snippet.Substring(0, 160) + '...' }
            Add-Result -Area 'Log' -Name ('varredura: ' + $pattern.Name) -Status 'WARN' -Detail ('ocorrencias=' + $hits.Count + ' linha=' + $first.LineNumber + ' | ' + $snippet)
        }
    }
}

# ---------------------------------------------------------------- resumo

$mandatoryAreas = @('Servico', 'Catalogo', 'Observabilidade', 'Harness')
$mandatoryFailure = $false

Write-Host ''
Write-Host '===== resumo do testbed ====='
foreach ($result in $script:Results) {
    $line = '{0,-6} [{1}] {2} - {3}' -f $result.Status, $result.Area, $result.Name, $result.Detail
    Write-Host $line
    if ($result.Status -eq 'FAIL' -and ($mandatoryAreas -contains $result.Area)) {
        $mandatoryFailure = $true
    }
}

$passCount = @($script:Results | Where-Object { $_.Status -eq 'PASS' }).Count
$failCount = @($script:Results | Where-Object { $_.Status -eq 'FAIL' }).Count
$warnCount = @($script:Results | Where-Object { $_.Status -eq 'WARN' }).Count
Write-Host ''
Write-Host ('TOTAL pass={0} fail={1} warn={2}' -f $passCount, $failCount, $warnCount)

if ($mandatoryFailure) {
    Write-Host 'RESULTADO: FAIL (item de leitura obrigatoria falhou)'
    exit 1
}

Write-Host 'RESULTADO: PASS (avisos de log nao bloqueiam)'
exit 0
