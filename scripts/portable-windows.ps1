<#
.SYNOPSIS
    Produz o executavel portatil Windows x64 do Cursor BYOK.

.DESCRIPTION
    Executa o gate do frontend (i18n scan + typecheck + build de producao), compila o
    binario Tauri em modo release SEM bundle e publica o artefato em:

        dist-portable/windows-x64/cursor-byok-desktop.exe
        dist-portable/windows-x64/README-portable.txt
        dist-portable/windows-x64/portable-manifest.json

    Nunca gera instalador (MSI/NSIS/MSIX/DMG/AppImage): o build usa `cargo build --release`
    direto, sem o pipeline de bundle do Tauri. O script e idempotente: reexecutar sobrescreve
    o diretorio de saida com o build atual.

.PARAMETER SkipNpmInstall
    Nao roda `npm ci`. Use somente quando node_modules ja estiver sincronizado com o lockfile.

.PARAMETER SkipFrontendCheck
    Nao roda `npm run i18n:scan` nem `npm run check`. Use somente se o `dist/` atual ja tiver
    sido validado nesta sessao (o binario embute o dist existente no momento da compilacao).

.EXAMPLE
    pwsh -File scripts/portable-windows.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts/portable-windows.ps1 -SkipNpmInstall
#>
[CmdletBinding()]
param(
    [switch]$SkipNpmInstall,
    [switch]$SkipFrontendCheck
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$ForkRoot = Split-Path -Parent $PSScriptRoot
$DesktopDir = Join-Path $ForkRoot 'apps/desktop'
$DesktopPackageJson = Join-Path $DesktopDir 'package.json'
$DesktopDist = Join-Path $DesktopDir 'dist'
$CrateManifest = Join-Path $ForkRoot 'Cargo.toml'
$OutputDir = Join-Path $ForkRoot 'dist-portable/windows-x64'
$ExeName = 'cursor-byok-desktop.exe'
$ReadmeName = 'README-portable.txt'
$ManifestName = 'portable-manifest.json'

function Write-Step {
    param([string]$Message)
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Info {
    param([string]$Message)
    Write-Host "    $Message"
}

function Fail {
    param([string]$Message, [string[]]$Hint)
    Write-Host ""
    Write-Host "ERRO: $Message" -ForegroundColor Red
    foreach ($line in $Hint) { Write-Host "  - $line" -ForegroundColor Yellow }
    exit 1
}

function Test-Tool {
    param(
        [string]$Name,
        [string]$Probe,
        [string]$InstallHint
    )
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if (-not $command) {
        Fail "Ferramenta obrigatoria nao encontrada: $Name" @($InstallHint, "Verifique o PATH desta sessao do PowerShell.")
    }
    $output = & $Name $Probe 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "Ferramenta presente mas nao funcional: $Name $Probe" @(($output | Out-String).Trim(), $InstallHint)
    }
    Write-Info ("{0,-6} {1}" -f $Name, (($output | Select-Object -First 1) -join ''))
    return (($output | Select-Object -First 1) -join '')
}

function Invoke-Checked {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$WorkDir,
        [string]$Label
    )
    Write-Info "$Label"
    Push-Location $WorkDir
    try {
        & $FilePath @Arguments
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    if ($code -ne 0) {
        Fail "$Label falhou (exit code $code)." @("Comando: $FilePath $($Arguments -join ' ')", "Diretorio: $WorkDir")
    }
}

Write-Host "Cursor BYOK - artefato portatil Windows x64" -ForegroundColor White
Write-Host "Fork: $ForkRoot"

# ---------------------------------------------------------------- 1. ferramentas
Write-Step 'Validando ferramentas'
if (-not (Test-Path $DesktopPackageJson)) {
    Fail "package.json do desktop nao encontrado: $DesktopPackageJson" @('Rode o script a partir de um checkout valido do fork.')
}
if (-not (Test-Path $CrateManifest)) {
    Fail "Cargo.toml do workspace nao encontrado: $CrateManifest" @('Rode o script a partir de um checkout valido do fork.')
}

$nodeVersion = Test-Tool -Name 'node' -Probe '--version' -InstallHint 'Instale Node.js 20+ (https://nodejs.org).'
$npmVersion = Test-Tool -Name 'npm' -Probe '--version' -InstallHint 'O npm acompanha o Node.js; reabra o terminal apos instalar.'
$cargoVersion = Test-Tool -Name 'cargo' -Probe '--version' -InstallHint 'Instale o Rust via rustup (toolchain MSVC x86_64-pc-windows-msvc).'
$rustcVersion = Test-Tool -Name 'rustc' -Probe '--version' -InstallHint 'Instale o Rust via rustup (toolchain MSVC x86_64-pc-windows-msvc).'
$gitVersion = Test-Tool -Name 'git' -Probe '--version' -InstallHint 'Instale o Git for Windows.'

if ($env:OS -ne 'Windows_NT') {
    Fail 'Este script produz somente o artefato portatil Windows x64.' @("Sistema detectado: $($env:OS)")
}

$webviewKeys = @(
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
    'HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
    'HKCU:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
)
$webview = $webviewKeys | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $webview) {
    Write-Host "    AVISO: WebView2 Runtime nao detectado no registro; o .exe pode nao abrir nesta maquina." -ForegroundColor Yellow
} else {
    Write-Info 'WebView2  presente'
}

# ---------------------------------------------------------------- 2. frontend
Write-Step 'Preparando dependencias do frontend'
if (-not $SkipNpmInstall) {
    if (Test-Path (Join-Path $DesktopDir 'node_modules')) {
        Write-Info 'node_modules ja existe; mantendo (rode npm ci manualmente para ressincronizar).'
    } else {
        Invoke-Checked -FilePath 'npm' -Arguments @('ci') -WorkDir $DesktopDir -Label 'npm ci'
    }
}

if (-not $SkipFrontendCheck) {
    Write-Step 'Validando i18n e typecheck'
    Invoke-Checked -FilePath 'npm' -Arguments @('run', 'i18n:scan') -WorkDir $DesktopDir -Label 'npm run i18n:scan'
    Invoke-Checked -FilePath 'npm' -Arguments @('run', 'check') -WorkDir $DesktopDir -Label 'npm run check'
}

if (-not (Test-Path (Join-Path $DesktopDist 'index.html'))) {
    Fail "Build de producao do frontend ausente: $DesktopDist" @('Rode sem -SkipFrontendCheck para gerar o dist/ que sera embutido no binario.')
}
Write-Info "dist/ pronto: $DesktopDist"

# ---------------------------------------------------------------- 3. binario
Write-Step 'Compilando binario Tauri release (sem bundle)'
$buildArgs = @('build', '--release', '-p', 'cursor-byok-desktop', '--manifest-path', $CrateManifest)
if ((Get-Content (Join-Path $ForkRoot 'apps/desktop/src-tauri/Cargo.toml') -Raw) -match '(?m)^\[features\]') {
    $buildArgs += '--no-default-features'
}
Invoke-Checked -FilePath 'cargo' -Arguments $buildArgs -WorkDir $ForkRoot -Label ('cargo ' + ($buildArgs -join ' '))

$targetDir = Join-Path $ForkRoot 'target'
if ($env:CARGO_TARGET_DIR) {
    $targetDir = $env:CARGO_TARGET_DIR
    if (-not [System.IO.Path]::IsPathRooted($targetDir)) {
        $targetDir = Join-Path $ForkRoot $targetDir
    }
}
$builtExe = Join-Path (Join-Path $targetDir 'release') $ExeName
if (-not (Test-Path $builtExe)) {
    Fail "Binario release nao encontrado: $builtExe" @('O build terminou sem erro, mas o executavel esperado nao existe.', 'Confira o nome do binario em apps/desktop/src-tauri/Cargo.toml.')
}
$exeBytes = (Get-Item $builtExe).Length
if ($exeBytes -lt 1MB) {
    Fail "Executavel suspeito de truncamento: $exeBytes bytes" @($builtExe)
}

# ---------------------------------------------------------------- 4. publicacao
Write-Step "Publicando em $OutputDir"
if (Test-Path $OutputDir) {
    Remove-Item $OutputDir -Recurse -Force
}
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

$publishedExe = Join-Path $OutputDir $ExeName
Copy-Item $builtExe $publishedExe -Force

$version = (Get-Content $DesktopPackageJson -Raw | ConvertFrom-Json).version
$hash = (Get-FileHash $publishedExe -Algorithm SHA256).Hash.ToLowerInvariant()
$sizeBytes = (Get-Item $publishedExe).Length
$builtAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

$commit = 'unknown'
Push-Location $ForkRoot
try {
    $commit = (& git rev-parse --short HEAD 2>$null | Select-Object -First 1)
    if (-not $commit) { $commit = 'unknown' }
} finally {
    Pop-Location
}

$readme = @'
Cursor BYOK - executavel portatil (Windows x64)
===============================================

O que e
-------
cursor-byok-desktop.exe e um executavel unico e autossuficiente: o frontend da interface ja
vai embutido no proprio binario e nao existe instalador, servico do Windows nem dependencia de
Node.js em runtime. Basta copiar o .exe para qualquer pasta e executar. O unico componente
externo necessario e o Microsoft Edge WebView2 Runtime, que ja vem com o Windows 10/11 atualizado.

Como iniciar
------------
1. Copie cursor-byok-desktop.exe para uma pasta de sua preferencia (por exemplo,
   %USERPROFILE%\cursor-byok).
2. De um duplo clique no .exe. O icone aparece na bandeja do sistema (perto do relogio) e a
   janela principal abre. Se a janela for fechada, o aplicativo continua rodando na bandeja.
3. Clique no icone da bandeja para reabrir a janela.

Aceita os mesmos argumentos do build instalado, incluindo --autostart, que inicia o aplicativo
direto na bandeja sem mostrar a janela.

Como sair
---------
Fechar a janela nao encerra o processo. Para sair de verdade, clique com o botao direito no icone
da bandeja e escolha "退出" (Sair). Isso encerra o servidor local junto com a interface.

Onde ficam os dados
-------------------
Todos os dados ficam em:

    %USERPROFILE%\.cursor-byok-v3

Nesse diretorio estao o banco SQLite (cursor-byok.db), as configuracoes de modelos e provedores,
os plugins e o cache. O executavel portatil nao usa outro diretorio de dados e nao grava nada na
pasta de instalacao, portanto pode ser movido ou apagado sem perder a configuracao.

Logs
----
Os logs ficam em:

    %USERPROFILE%\.cursor-byok-v3\logs

Os arquivos sao rotacionados automaticamente. Para diagnosticar um problema, anexe o log mais
recente ao relato.

Avisos
------
- Build nao assinado: o SmartScreen do Windows pode pedir confirmacao no primeiro uso. O hash
  SHA-256 do binario esta em portable-manifest.json, no mesmo diretorio.
- Nao existe atualizacao automatica neste artefato; para atualizar, substitua o .exe pela nova
  versao mantendo o diretorio de dados.
- Para remover por completo, apague o .exe e a pasta %USERPROFILE%\.cursor-byok-v3.

English summary
---------------
Single portable executable for Windows x64; the UI is embedded in the binary and no installer is
produced. Start it by running cursor-byok-desktop.exe (tray icon appears, closing the window keeps
it running). Quit from the tray menu ("退出" / Quit). Data lives in %USERPROFILE%\.cursor-byok-v3
and logs in %USERPROFILE%\.cursor-byok-v3\logs. The build is unsigned; see portable-manifest.json
for the SHA-256 hash.
'@
$readmePath = Join-Path $OutputDir $ReadmeName
Set-Content -Path $readmePath -Value ($readme -replace "`r`n", "`n") -Encoding UTF8 -NoNewline

$manifest = [ordered]@{
    version    = $version
    sha256     = $hash
    built_at   = $builtAt
    commit     = $commit
    executable = $ExeName
    size_bytes = $sizeBytes
}
$manifestPath = Join-Path $OutputDir $ManifestName
Set-Content -Path $manifestPath -Value ($manifest | ConvertTo-Json -Depth 3) -Encoding UTF8

# ---------------------------------------------------------------- 5. validacao
Write-Step 'Validando o artefato'
$signature = Get-AuthenticodeSignature -FilePath $publishedExe
if ($signature.Status -ne 'NotSigned') {
    Fail "Assinatura inesperada: $($signature.Status)" @('O artefato portatil deve ser nao assinado.', $publishedExe)
}
Write-Info 'Get-AuthenticodeSignature: NotSigned'

$installerMatches = @()
foreach ($pattern in @('*.msi', '*.msix', '*.msixbundle', '*.nsis', '*.dmg', '*.AppImage', '*.deb', '*.rpm', '*.app')) {
    $installerMatches += Get-ChildItem -Path (Join-Path $ForkRoot 'dist-portable') -Filter $pattern -Recurse -File -ErrorAction SilentlyContinue
}
$bundleDir = Join-Path $targetDir 'release/bundle'
if (Test-Path $bundleDir) { $installerMatches += Get-Item $bundleDir }
if ($installerMatches.Count -gt 0) {
    Fail 'Artefato de instalador detectado; o build portatil deve ser apenas o .exe.' @($installerMatches | ForEach-Object { $_.FullName })
}
Write-Info 'Nenhum instalador (.msi/.msix/.nsis/.dmg/.AppImage/.deb/.rpm) gerado'

Write-Host ""
Write-Host "Artefato portatil pronto" -ForegroundColor Green
Write-Info "Executavel : $publishedExe"
Write-Info ("Tamanho    : {0} bytes ({1:N1} MB)" -f $sizeBytes, ($sizeBytes / 1MB))
Write-Info "SHA-256    : $hash"
Write-Info "Versao     : $version"
Write-Info "Commit     : $commit"
Write-Info "Manifesto  : $manifestPath"
Write-Info "README     : $readmePath"
Write-Info "Node/npm   : $nodeVersion / $npmVersion"
Write-Info "Rust       : $cargoVersion / $rustcVersion"
Write-Info "Git        : $gitVersion"
