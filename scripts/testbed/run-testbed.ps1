<#
.SYNOPSIS
    Sobe uma instancia do binario portatil do cursor-byok para o testbed e publica um snapshot.

.DESCRIPTION
    Harness autonomo da Fase 1 do testbed portable Windows.

    O script:
      1. mata instancia residual de cursor-byok-desktop (single-instance do Tauri impediria a nova);
      2. limpa %TEMP%\cursor-byok-testbed;
      3. copia o executavel portatil para um diretorio temporario;
      4. inicia o app com stdout e stderr redirecionados para arquivo;
      5. descobre a porta de servico:
         a) leitura do SQLite (%USERPROFILE%\.cursor-byok-v3\cursor-byok.db,
            tabela service_settings, chave network_ports, campo service_port) quando sqlite3 existe;
         b) netstat -ano filtrando o PID do processo;
         c) tentativa fixa nas portas 3000 e 1420;
         d) varredura das portas loopback do PID;
         toda porta candidata so e aceita se /__byok-api__/healthz responder 204;
      6. grava %TEMP%\cursor-byok-testbed\snapshot.json com pid, port, log_path,
         exe_sha256 (lido do portable-manifest.json), started_at e metadados de apoio;
      7. imprime a porta (ultima linha da saida contem apenas o numero).

    SOMENTE LEITURA no que diz respeito ao Cursor: este script nao instala CA, nao escreve
    %APPDATA%\Cursor\User\settings.json e nao ativa takeover. A unica escrita fora de %TEMP%
    e a que o proprio app faz no diretorio de dados dele.

.PARAMETER ExePath
    Caminho do executavel portatil. Padrao: dist-portable\windows-x64\cursor-byok-desktop.exe
    na raiz do checkout cursor-byok.

.PARAMETER TimeoutSeconds
    Tempo maximo, em segundos, esperando a porta de servico aparecer. Padrao: 60.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\testbed\run-testbed.ps1

.EXAMPLE
    $port = & scripts\testbed\run-testbed.ps1 -TimeoutSeconds 90 | Select-Object -Last 1
#>

[CmdletBinding()]
param(
    [string]$ExePath = '',
    [int]$TimeoutSeconds = 60
)

$ErrorActionPreference = 'Stop'

$script:TestbedDirName = 'cursor-byok-testbed'
$script:DataDirName = '.cursor-byok-v3'
$script:DatabaseName = 'cursor-byok.db'

function Get-RepoRoot {
    # scripts/testbed -> scripts -> cursor-byok
    return (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
}

function Get-FileSha256 {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    } catch {
        return $null
    }
}

function Get-ManifestValue {
    param($Manifest, [string[]]$Names)
    if ($null -eq $Manifest) { return $null }
    foreach ($name in $Names) {
        foreach ($property in $Manifest.PSObject.Properties) {
            if ($property.Name.ToLowerInvariant() -eq $name.ToLowerInvariant()) {
                if ($null -ne $property.Value) { return [string]$property.Value }
            }
        }
    }
    return $null
}

function Write-JsonFile {
    param([string]$Path, $Object)
    $json = $Object | ConvertTo-Json -Depth 6
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $json, $encoding)
}

function Test-HealthzPort {
    param([int]$Port, [int]$TimeoutMilliseconds = 1200)
    if ($Port -le 0) { return $false }
    $url = 'http://127.0.0.1:' + $Port + '/__byok-api__/healthz'
    try {
        $request = [System.Net.WebRequest]::Create($url)
        $request.Method = 'GET'
        $request.Timeout = $TimeoutMilliseconds
        $request.Proxy = $null
        $response = $request.GetResponse()
        $code = [int]$response.StatusCode
        $response.Close()
        return ($code -eq 204)
    } catch {
        return $false
    }
}

function Get-ServicePortFromSqlite {
    # Leitura pura: SELECT em service_settings. Nenhum INSERT/UPDATE.
    param([string]$DatabasePath)
    $sqlite = Get-Command sqlite3 -ErrorAction SilentlyContinue
    if ($null -eq $sqlite) { return $null }
    if (-not (Test-Path -LiteralPath $DatabasePath)) { return $null }
    $query = "SELECT value_json FROM service_settings WHERE setting_key = 'network_ports';"
    $raw = $null
    try {
        $raw = & $sqlite.Source $DatabasePath $query 2>$null
    } catch {
        return $null
    }
    if ($null -eq $raw) { return $null }
    $rawText = ([string]::Join('', ($raw | ForEach-Object { [string]$_ }))).Trim()
    if ([string]::IsNullOrWhiteSpace($rawText)) { return $null }
    try {
        $parsed = $rawText | ConvertFrom-Json
    } catch {
        return $null
    }
    $port = Get-PortProperty -Object $parsed -Name 'service_port'
    if ($null -eq $port) { return $null }
    return $port
}

function Get-PortProperty {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    $port = 0
    if (-not [int]::TryParse([string]$property.Value, [ref]$port)) { return $null }
    if ($port -le 0 -or $port -gt 65535) { return $null }
    return $port
}

function Get-NetstatConnections {
    $connections = New-Object System.Collections.ArrayList
    $lines = & netstat -ano -p tcp 2>$null
    foreach ($line in $lines) {
        if ($line -match '^\s*TCP\s+(?<local>\S+)\s+(?<remote>\S+)\s+(?<state>\S+)\s+(?<pid>\d+)\s*$') {
            $null = $connections.Add([pscustomobject]@{
                LocalAddress  = $matches['local']
                RemoteAddress = $matches['remote']
                State         = $matches['state']
                ProcessId     = [int]$matches['pid']
            })
        }
    }
    return $connections
}

function ConvertTo-LocalEndpoint {
    param([string]$LocalAddress)
    if ([string]::IsNullOrWhiteSpace($LocalAddress)) { return $null }
    $index = $LocalAddress.LastIndexOf(':')
    if ($index -lt 0) { return $null }
    $hostName = $LocalAddress.Substring(0, $index)
    $portText = $LocalAddress.Substring($index + 1)
    $port = 0
    if (-not [int]::TryParse($portText, [ref]$port)) { return $null }
    if ($port -le 0 -or $port -gt 65535) { return $null }
    return [pscustomobject]@{ HostName = $hostName; Port = $port }
}

function Test-LoopbackHost {
    param([string]$HostName)
    if ([string]::IsNullOrWhiteSpace($HostName)) { return $false }
    $normalized = $HostName.Trim().ToLowerInvariant()
    if ($normalized -eq '127.0.0.1') { return $true }
    if ($normalized -eq 'localhost') { return $true }
    if ($normalized -eq '[::1]') { return $true }
    if ($normalized -eq '0.0.0.0') { return $true }
    if ($normalized -eq '[::]') { return $true }
    return $false
}

function Get-ProcessPorts {
    param($Connections, [int]$ProcessId, [switch]$ListeningOnly)
    $ports = New-Object System.Collections.ArrayList
    foreach ($connection in $Connections) {
        if ($connection.ProcessId -ne $ProcessId) { continue }
        if ($ListeningOnly -and $connection.State -ne 'LISTENING') { continue }
        $endpoint = ConvertTo-LocalEndpoint -LocalAddress $connection.LocalAddress
        if ($null -eq $endpoint) { continue }
        if (-not (Test-LoopbackHost -HostName $endpoint.HostName)) { continue }
        if (-not ($ports -contains $endpoint.Port)) { $null = $ports.Add($endpoint.Port) }
    }
    return $ports
}

function Get-NewestAppLogPath {
    param([string]$DataDir, [datetime]$NotBefore)
    $logDir = Join-Path $DataDir 'logs'
    if (-not (Test-Path -LiteralPath $logDir)) { return $null }
    $candidates = @(Get-ChildItem -LiteralPath $logDir -File -Filter 'cursor-byok*' -ErrorAction SilentlyContinue |
        Sort-Object -Property LastWriteTime -Descending)
    if ($candidates.Count -eq 0) { return $null }
    foreach ($candidate in $candidates) {
        if ($candidate.LastWriteTime -ge $NotBefore.AddSeconds(-2)) { return $candidate.FullName }
    }
    return $candidates[0].FullName
}

function Get-InstalledCursorVersion {
    # Leitura apenas: package.json da instalacao do Cursor, quando existir.
    $roots = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\cursor\resources\app\package.json'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Cursor\resources\app\package.json'),
        (Join-Path $env:PROGRAMFILES 'Cursor\resources\app\package.json')
    )
    foreach ($root in $roots) {
        if (Test-Path -LiteralPath $root) {
            try {
                $package = Get-Content -LiteralPath $root -Raw -ErrorAction Stop | ConvertFrom-Json
                if ($null -ne $package.version) { return [string]$package.version }
            } catch {
                continue
            }
        }
    }
    return $null
}

function Stop-ResidualInstances {
    param([int]$WaitSeconds = 10)
    $residual = @(Get-Process -Name 'cursor-byok-desktop' -ErrorAction SilentlyContinue)
    if ($residual.Count -eq 0) {
        Write-Host '[testbed] nenhuma instancia residual de cursor-byok-desktop'
        return
    }
    foreach ($process in $residual) {
        Write-Host ('[testbed] encerrando instancia residual pid={0}' -f $process.Id)
        try {
            Stop-Process -Id $process.Id -Force -ErrorAction Stop
        } catch {
            Write-Warning ('falha ao encerrar pid={0}: {1}' -f $process.Id, $_.Exception.Message)
        }
    }
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        $left = @(Get-Process -Name 'cursor-byok-desktop' -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) { return }
        Start-Sleep -Milliseconds 250
    }
    throw 'instancia residual de cursor-byok-desktop continua ativa; encerre manualmente'
}

function Remove-TestbedDirectory {
    param([string]$Path)
    $tempRoot = [System.IO.Path]::GetFullPath($env:TEMP).TrimEnd('\')
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    if (-not $full.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw ('recusando limpar diretorio fora de %TEMP%: ' + $full)
    }
    if (Test-Path -LiteralPath $full) {
        Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop
    }
}

# ---------------------------------------------------------------- fluxo principal

$repoRoot = Get-RepoRoot
if ([string]::IsNullOrWhiteSpace($ExePath)) {
    $ExePath = Join-Path $repoRoot 'dist-portable\windows-x64\cursor-byok-desktop.exe'
}
$ExePath = [System.IO.Path]::GetFullPath($ExePath)
if (-not (Test-Path -LiteralPath $ExePath)) {
    Write-Host ('[testbed] ERRO: executavel portatil nao encontrado: ' + $ExePath)
    exit 1
}

$exeDirectory = Split-Path -Parent $ExePath
$manifestPath = Join-Path $exeDirectory 'portable-manifest.json'
$manifest = $null
if (Test-Path -LiteralPath $manifestPath) {
    try {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json
    } catch {
        Write-Warning ('portable-manifest.json ilegivel: ' + $_.Exception.Message)
    }
} else {
    Write-Warning ('portable-manifest.json ausente em ' + $exeDirectory)
}

$manifestSha = Get-ManifestValue -Manifest $manifest -Names @('sha256', 'sha256_hash', 'exe_sha256', 'hash')
$manifestVersion = Get-ManifestValue -Manifest $manifest -Names @('version', 'app_version')
$manifestCommit = Get-ManifestValue -Manifest $manifest -Names @('commit', 'build_commit', 'git_commit')
$manifestBuiltAt = Get-ManifestValue -Manifest $manifest -Names @('built_at', 'build_time')
$actualSha = Get-FileSha256 -Path $ExePath
if ([string]::IsNullOrWhiteSpace($manifestSha)) {
    Write-Warning 'manifesto sem sha256; usando hash calculado do proprio executavel'
    $manifestSha = $actualSha
} elseif ($null -ne $actualSha -and $manifestSha.ToLowerInvariant() -ne $actualSha) {
    Write-Warning ('sha256 do executavel difere do manifesto (manifesto={0} arquivo={1})' -f $manifestSha, $actualSha)
}

$testbedDir = Join-Path $env:TEMP $script:TestbedDirName
$binDir = Join-Path $testbedDir 'bin'
$logDir = Join-Path $testbedDir 'logs'
$stdoutPath = Join-Path $logDir 'stdout.log'
$stderrPath = Join-Path $logDir 'stderr.log'
$snapshotPath = Join-Path $testbedDir 'snapshot.json'
$dataDir = Join-Path $env:USERPROFILE $script:DataDirName
$databasePath = Join-Path $dataDir $script:DatabaseName

Stop-ResidualInstances
Remove-TestbedDirectory -Path $testbedDir
$null = New-Item -ItemType Directory -Path $binDir -Force
$null = New-Item -ItemType Directory -Path $logDir -Force

$portableCopy = Join-Path $binDir 'cursor-byok-desktop.exe'
Copy-Item -LiteralPath $ExePath -Destination $portableCopy -Force
if (Test-Path -LiteralPath $manifestPath) {
    Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $binDir 'portable-manifest.json') -Force
}
Write-Host ('[testbed] copia portatil: ' + $portableCopy)
Write-Host ('[testbed] diretorio de dados do app: ' + $dataDir)

$startedAt = (Get-Date).ToUniversalTime()
$process = $null
try {
    # stdout/stderr nao podem apontar para o mesmo arquivo.
    $process = Start-Process -FilePath $portableCopy -WorkingDirectory $binDir `
        -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru
} catch {
    Write-Host ('[testbed] ERRO: falha ao iniciar o executavel portatil: ' + $_.Exception.Message)
    exit 1
}
Write-Host ('[testbed] iniciado pid=' + $process.Id)

$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
$port = 0
$discovery = $null
$lastSqliteAttempt = [datetime]::MinValue
$sqliteUnavailable = $false
$proxyPort = $null

while ((Get-Date) -lt $deadline) {
    if ($process.HasExited) { break }

    # (a) SQLite: so tenta a cada ~1.5s para nao gerar processo por iteracao.
    if (-not $sqliteUnavailable -and ((Get-Date) - $lastSqliteAttempt).TotalSeconds -ge 1.5) {
        $lastSqliteAttempt = Get-Date
        $sqlitePort = Get-ServicePortFromSqlite -DatabasePath $databasePath
        if ($null -ne $sqlitePort) {
            if (Test-HealthzPort -Port $sqlitePort) {
                $port = $sqlitePort
                $discovery = 'sqlite'
                break
            }
        } elseif ($null -eq (Get-Command sqlite3 -ErrorAction SilentlyContinue)) {
            $sqliteUnavailable = $true
        }
    }

    # (b) netstat -ano filtrando o PID, apenas LISTENING.
    $connections = Get-NetstatConnections
    $listening = Get-ProcessPorts -Connections $connections -ProcessId $process.Id -ListeningOnly
    foreach ($candidate in $listening) {
        if (Test-HealthzPort -Port $candidate) {
            $port = $candidate
            $discovery = 'netstat'
            break
        }
    }
    if ($port -gt 0) { break }

    # (c) portas fixas conhecidas do projeto (3000 = servidor, 1420 = Vite dev).
    foreach ($candidate in @(3000, 1420)) {
        if (Test-HealthzPort -Port $candidate) {
            $port = $candidate
            $discovery = 'fixed-port'
            break
        }
    }
    if ($port -gt 0) { break }

    # (d) varredura de todas as portas loopback do PID.
    $allPorts = Get-ProcessPorts -Connections $connections -ProcessId $process.Id
    foreach ($candidate in $allPorts) {
        if (Test-HealthzPort -Port $candidate) {
            $port = $candidate
            $discovery = 'pid-scan'
            break
        }
    }
    if ($port -gt 0) { break }

    Start-Sleep -Milliseconds 500
}

# Porta do proxy (MITM) fica na mesma linha do service_settings e serve de contexto, sem uso obrigatorio.
$sqlitePortSettings = $null
try {
    $sqliteCommand = Get-Command sqlite3 -ErrorAction SilentlyContinue
    if ($null -ne $sqliteCommand -and (Test-Path -LiteralPath $databasePath)) {
        $rawProxy = & $sqliteCommand.Source $databasePath "SELECT value_json FROM service_settings WHERE setting_key = 'network_ports';" 2>$null
        $rawProxyText = ([string]::Join('', ($rawProxy | ForEach-Object { [string]$_ }))).Trim()
        if (-not [string]::IsNullOrWhiteSpace($rawProxyText)) {
            $sqlitePortSettings = $rawProxyText | ConvertFrom-Json
        }
    }
} catch {
    $sqlitePortSettings = $null
}
if ($null -ne $sqlitePortSettings) {
    $proxyPort = Get-PortProperty -Object $sqlitePortSettings -Name 'proxy_port'
}

$appLogPath = Get-NewestAppLogPath -DataDir $dataDir -NotBefore $startedAt
$effectiveLogPath = $appLogPath
if ([string]::IsNullOrWhiteSpace($effectiveLogPath)) {
    $effectiveLogPath = $stdoutPath
}

$snapshot = [ordered]@{
    pid                    = $process.Id
    port                   = $(if ($port -gt 0) { $port } else { $null })
    log_path               = $effectiveLogPath
    exe_sha256             = $manifestSha
    started_at             = $startedAt.ToString('o')
    version                = $manifestVersion
    build_commit           = $manifestCommit
    built_at               = $manifestBuiltAt
    exe_path               = $ExePath
    portable_copy          = $portableCopy
    manifest_path          = $manifestPath
    manifest_sha256        = $manifestSha
    computed_exe_sha256    = $actualSha
    proxy_port             = $proxyPort
    discovery              = $discovery
    process_stdout_path    = $stdoutPath
    process_stderr_path    = $stderrPath
    app_log_path           = $appLogPath
    data_dir               = $dataDir
    database_path          = $databasePath
    cursor_version         = Get-InstalledCursorVersion
    timeout_seconds        = $TimeoutSeconds
    host                   = $env:COMPUTERNAME
    status                 = $null
}

if ($port -le 0) {
    $status = 'timeout'
    if ($process.HasExited) { $status = 'exited' }
    $snapshot['status'] = $status
    Write-JsonFile -Path $snapshotPath -Object $snapshot
    Write-Host ('[testbed] FALHA: porta de servico nao encontrada (status=' + $status + ')')
    foreach ($path in @($stdoutPath, $stderrPath, $appLogPath)) {
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        if (-not (Test-Path -LiteralPath $path)) { continue }
        Write-Host ('--- ultimas linhas de ' + $path)
        Get-Content -LiteralPath $path -Tail 40 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_ }
    }
    if (-not $process.HasExited) {
        # Evita deixar GUI orfa segurando o mutex de single-instance da proxima execucao.
        try {
            Stop-Process -Id $process.Id -Force -ErrorAction Stop
            Write-Host ('[testbed] processo pid={0} encerrado apos falha de descoberta' -f $process.Id)
        } catch {
            Write-Host ('[testbed] nao foi possivel encerrar pid={0}; encerre manualmente' -f $process.Id)
        }
    }
    exit 1
}

$snapshot['status'] = 'running'
Write-JsonFile -Path $snapshotPath -Object $snapshot

Write-Host ('[testbed] porta de servico descoberta por: ' + $discovery)
if ($null -ne $proxyPort) { Write-Host ('[testbed] porta do proxy local: ' + $proxyPort) }
Write-Host ('[testbed] log do app: ' + $effectiveLogPath)
Write-Host ('[testbed] snapshot: ' + $snapshotPath)
Write-Host ('PORT=' + $port)

# Ultima linha: apenas a porta, para uso direto em pipeline.
Write-Output $port
