# Relatorio de execucao do testbed portable (Windows)

Modelo de saida por execucao. Copie este arquivo para o diretorio de evidencia da execucao
(por exemplo `%TEMP%\cursor-byok-testbed\report-<AAAAMMDD-HHMM>.md` ou
`tasks/testbed-portable/<AAAAMMDD-HHMM>/report.md`) e preencha todos os campos.

> Escopo: o testbed e **SOMENTE LEITURA**. Nenhuma etapa deste relatorio pode instalar CA,
> escrever `%APPDATA%\Cursor\User\settings.json` ou ativar takeover sem confirmacao explicita
> do mantenedor. Qualquer evidencia que contradiga isso e um achado de severidade alta.

---

## 1. Identificacao da execucao

| Campo | Valor |
|-------|-------|
| Data/hora de inicio (UTC) | `<!-- started_at do snapshot.json -->` |
| Operador | |
| Host / maquina | |
| Commit do checkout `cursor-byok` | `git rev-parse HEAD` |
| Branch | |
| Estado do worktree | `limpo` / `sujo (descreva)` |
| Execucao guiada por | `run-testbed.ps1` + `verify-integration.ps1` |

## 2. Artefato portatil sob teste

| Campo | Valor |
|-------|-------|
| Caminho do `.exe` | `dist-portable/windows-x64/cursor-byok-desktop.exe` |
| Versao declarada no manifesto | |
| SHA-256 do manifesto | |
| SHA-256 calculado do `.exe` | |
| Conferem? | `sim` / `nao` |
| Assinatura Authenticode | `NotSigned` (esperado) |
| `portable-manifest.json` presente | `sim` / `nao` |

## 3. Ambiente do Cursor instalado

| Campo | Valor |
|-------|-------|
| Versao do Cursor instalado | `3.32.14` |
| Versao minima documentada | `3.21.16` (README.md, docs/remote-ssh.md) |
| Divergencia de protocolo observada | `nenhuma` / `descreva` |
| `%APPDATA%\Cursor\User\settings.json` lido? | `sim` (somente leitura) / `nao` |
| `http.proxy` atual aponta para cursor-byok? | `sim` / `nao` / `vazio` |

## 4. Snapshot do harness

Conteudo relevante de `%TEMP%\cursor-byok-testbed\snapshot.json`:

```json
{
  "pid": 0,
  "port": 0,
  "log_path": "",
  "exe_sha256": "",
  "started_at": "",
  "proxy_port": null,
  "discovery": "sqlite | netstat | fixed-port | pid-scan",
  "cursor_version": ""
}
```

| Campo | Valor observado |
|-------|-----------------|
| `pid` | |
| `port` (porta de servico) | |
| `discovery` (metodo que achou a porta) | |
| `proxy_port` | |
| `log_path` | |

## 5. Passos executados

Ordem real dos comandos, sem edicao. Marque cada passo com `ok`, `falhou` ou `nao executado`.

| # | Passo | Comando | Resultado |
|---|-------|---------|-----------|
| 1 | Encerrar instancia residual | `run-testbed.ps1` (etapa interna) | |
| 2 | Limpar `%TEMP%\cursor-byok-testbed` | `run-testbed.ps1` (etapa interna) | |
| 3 | Copiar portatil para temp | `run-testbed.ps1` (etapa interna) | |
| 4 | Iniciar app com log redirecionado | `run-testbed.ps1` | |
| 5 | Descobrir porta de servico | `run-testbed.ps1` | |
| 6 | Verificar `healthz` / `models` / `overview` / status do harness / log | `verify-integration.ps1 -Port <porta>` | |
| 7 | Smoke visual (Computer Use) | `dashboard`, `Model Settings`, `Plugins` | |
| 8 | Observacao do Cursor 3.32.14 (sem escrita) | abrir Cursor ja configurado | |

## 6. Resultado de `verify-integration.ps1`

Cole a saida integral do resumo:

```text
<!-- saida de verify-integration.ps1 -->
```

| Item | Esperado | Observado | Veredito |
|------|----------|-----------|----------|
| `GET /__byok-api__/healthz` | `204` sem corpo | | |
| `GET /__byok-api__/api/models` | `200` JSON valido (array) | | |
| `GET /__byok-api__/api/overview` | `200` JSON valido (`metrics`) | | |
| `GET /__byok-api__/api/harness/cursor/status` | `200` com `ca` e `settings_applied` | | |
| `GET /__byok-api__/api/settings/ports` | `200` JSON valido (informativo) | | |
| `GET /__byok-api__/api/plugins` | `200` JSON valido (informativo) | | |
| Varredura `panicked` | nenhuma ocorrencia | | |
| Varredura `ERROR` | nenhuma ocorrencia | | |
| Varredura `failed to` | nenhuma ocorrencia | | |
| Varredura `could not route` | nenhuma ocorrencia | | |
| Varredura `fallback` | nenhuma ocorrencia | | |

Exit code observado do script: `<!-- 0 ou 1 -->`

## 7. Achados

Uma linha por achado. Severidade: `critico`, `alto`, `medio`, `baixo`, `informativo`.
Regra do plano: critico/alto bloqueia a esteira; medio entra no relatorio e nao bloqueia.

| ID | Severidade | Area | Descricao | Evidencia | Status |
|----|-----------|------|-----------|-----------|--------|
| F-001 | | | | `log:linha`, `screenshot:N` | aberto |

Areas de referencia: `Servico`, `Catalogo`, `Config de servidor`, `Conta`, `Rules`,
`Run SSE`, `Compactacao`, `Model enabled`, `Takeover`.

### 7.1 Detalhe dos achados

#### F-001 - `<titulo>`

- Severidade: 
- Esperado: 
- Observado: 
- Reproducao: 
- Evidencia (trecho de log, ate 20 linhas):

```text
```

- Hipotese de causa: 
- Correcao proposta: 

## 8. Evidencias coletadas

| Tipo | Arquivo / local | Descricao |
|------|-----------------|-----------|
| Log do app | `%USERPROFILE%\.cursor-byok-v3\logs\cursor-byok.*.log` | |
| stdout do processo | `%TEMP%\cursor-byok-testbed\logs\stdout.log` | |
| stderr do processo | `%TEMP%\cursor-byok-testbed\logs\stderr.log` | |
| Snapshot | `%TEMP%\cursor-byok-testbed\snapshot.json` | |
| Screenshot dashboard | | |
| Screenshot Model Settings | | |
| Screenshot Plugins | | |

Antes de compartilhar: remova hostnames, caminhos de usuario, chaves de provider e conteudo
privado.

## 9. Garantias de nao interferencia

Marque apenas o que foi realmente verificado nesta execucao.

- [ ] Nenhuma CA foi instalada (`ca` do status permaneceu diferente de `ready` ou nao foi inicializada por este testbed)
- [ ] `%APPDATA%\Cursor\User\settings.json` nao foi escrito (mtime inalterado durante a execucao)
- [ ] Takeover nao foi ativado (`settings_applied` permaneceu `false`)
- [ ] Nenhum `git commit`, `git push` ou `git checkout` destrutivo foi executado
- [ ] Nenhum build foi disparado durante a execucao (outro agente tem exclusividade de build)

## 10. Conclusao

- Veredito da execucao: `PASS` / `FAIL` / `BLOQUEADO`
- Bloqueios para a proxima execucao: 
- Proximos passos: 
