# Checklist de integracao com o Cursor atual (testbed portable Windows)

Documento derivado dos caminhos realmente roteados em
`server/src/local_app/proxy.rs` e das rotas registradas em
`server/src/api/cursor/handlers.rs` / `server/src/control/mod.rs`.

Alvo desta checklist: **Windows x64 portatil**, binario
`dist-portable/windows-x64/cursor-byok-desktop.exe`, com dados em
`%USERPROFILE%\.cursor-byok-v3` (subdirs `plugins`, `rules`, `semble-host`; SQLite
`cursor-byok.db`) e logs em `%USERPROFILE%\.cursor-byok-v3\logs`.

---

## Regra de ouro: o testbed e SOMENTE LEITURA

O testbed **nunca**:

- instala CA no repositorio de certificados do Windows (`certutil -addstore`, `certmgr`, etc.);
- escreve, cria backup ou reformata `%APPDATA%\Cursor\User\settings.json` (nem qualquer arquivo
  sob `%APPDATA%\Cursor`);
- ativa takeover (`PUT /__byok-api__/api/harness/cursor/enabled` esta **fora de escopo**);
- chama `POST /__byok-api__/api/harness/cursor/ca/initialize`;
- faz `git commit`, `git push`, `git checkout` destrutivo ou build durante a execucao.

Leituras permitidas: `GET` nos endpoints `/__byok-api__/...`, leitura de logs em
`%USERPROFILE%\.cursor-byok-v3\logs`, leitura (nunca escrita) de
`%APPDATA%\Cursor\User\settings.json` e observacao de UI via Computer Use.

Se qualquer verificacao exigir escrita, ela sai desta checklist e vira pedido explicito ao
mantenedor.

---

## Como a checklist e executada

```powershell
# 1. sobe o app portatil e publica o snapshot
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\testbed\run-testbed.ps1

# 2. valida leitura obrigatoria + varredura de log (ultima linha e a porta)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\testbed\verify-integration.ps1 -Port <porta>

# 3. preenche scripts\testbed\report.md com achados e evidencias
```

Base URL das verificacoes HTTP: `http://127.0.0.1:<porta>`. A porta vem de
`%TEMP%\cursor-byok-testbed\snapshot.json` (`port`) e e persistida em
`server/src/store/settings.rs` (`PortSettings.service_port`, chave `network_ports` na tabela
`service_settings`).

---

## Areas de verificacao

| Area | Verificacao observavel (somente leitura) | Resultado esperado | Evidencia a coletar |
|------|------------------------------------------|--------------------|---------------------|
| **Servico** | `GET http://127.0.0.1:<porta>/__byok-api__/healthz` | `204` sem corpo (handler `health`, `handlers.rs:47,172-174`). Porta estavel entre duas chamadas. | Codigo HTTP + ausencia de corpo; valor de `port` no `snapshot.json`; log `cursor server listening` com o mesmo `address`. |
| **Servico (single-instance)** | Com o app ja rodando, executar de novo o mesmo `.exe` (mesma copia) e observar processos | Uma unica instancia viva (plugin `tauri_plugin_single_instance`, `apps/desktop/src-tauri/src/desktop.rs:212-217`); o segundo processo nao abre uma segunda porta de servico e `GET /api/settings/ports` continua retornando o mesmo `service_port`. | `Get-Process cursor-byok-desktop` mostrando 1 PID; `GET /__byok-api__/api/settings/ports` antes/depois com `service_port` igual. |
| **Catalogo** | `GET /__byok-api__/api/models` (rota `models::list`, `control/mod.rs:131`; implementacao `control/models.rs:36`) | `200` com JSON array. Cada item traz `model_hash`, `display_name`, `enabled`, `group_name`. Itens com `enabled=false` **nao** aparecem no catalogo enviado ao Cursor (`published_models`, `cursor/services/model_catalog.rs:390-392`, consumido por `AvailableModels` em `handlers.rs:74-76`). | JSON do `/api/models` (hash + `enabled`); log `appending BYOK models to Cursor AvailableModels` com `model_count` (`model_catalog.rs:287-291`); screenshot do seletor de modelos no Cursor. |
| **Config de servidor** | `GET /__byok-api__/api/settings/ports` e `GET /__byok-api__/api/settings/observability` | `200` JSON valido. `service_port` igual a porta descoberta; `settings/ports` e `PUT`-only para escrita (`control/mod.rs:207-210`). `GetServerConfig` responde localmente com `config_version=cursor_byok_local_agent_v1` e `http2_config=1` (`cursor/services/server_config.rs:13-37`), e `AvailableDocs` responde corpo proto vazio local (`compatibility::available_docs`, `handlers.rs:50-53`, `compatibility.rs:18-22`). | JSON de `/api/settings/ports`; no log do app, ausencia de requisicao de `GetServerConfig` para upstream; resposta `200` e `content-type` de `/aiserver.v1.ServerConfigService/GetServerConfig` (opcional, via proxy) registrada no relatorio. |
| **Conta** | `GET /__byok-api__/api/overview` para contexto de uso e, no Cursor, observar os endpoints de conta roteados localmente: `GetEmail`, `GetMe`, `GetTeams`, `GetUserProfile` (`handlers.rs:110-125`, servico `cursor/services/account.rs:13-15` com `LOCAL_EMAIL=cursor@ai.com`) | Sem erro de rede no log; respostas locais `200` com `content-type: application/proto`. Nenhum `failed to` de rede nos nomes desses RPCs. | Trecho do log sem erro para `GetEmail`/`GetMe`/`GetTeams`; screenshot do painel de conta do Cursor (somente leitura). |
| **Rules** | `KnowledgeBaseList` e `FetchRelevantKnowledgeForConversation` servidos por cache local (`handlers.rs:139-154`; roteamento local em `local_app/proxy.rs:239-243`; servico `cursor/services/knowledge/mod.rs:209,363`; cache em `%USERPROFILE%\.cursor-byok-v3\rules`) | `200` proto com `success=true`; em falha de upstream o log mostra `rules upstream unavailable for list; serving local cache` (fallback esperado, nao erro). | Lista de arquivos em `%USERPROFILE%\.cursor-byok-v3\rules` (mtime antes/depois); trecho de log com `serving local cache` ou ausencia dele; screenshot de Rules no Cursor. |
| **Run SSE** | `POST /agent.v1.AgentService/RunSSE` aceita subagente sem `message_id` e devolve `EndStream` (`handlers.rs:48`, `run_sse.rs:20-65`; flag `END_STREAM_FLAG=0x02` em `cursor/protocol/connect.rs:8`; header `connect-protocol-version: 1` em `run_sse.rs:38-40`). Evidencia de #484 | `200` com `content-type: text/event-stream`; primeiro frame do pai ainda aberto; subagente recebe `EndStream` (frame com flag `0x02`) sem derrubar o stream do pai. | Trecho do log do run; frame `EndStream` capturado (hex/flags) no relatorio; screenshot da conversa com subagente concluido. |
| **Compactacao** | Apos uma conversa longa, ler o log por `automatic compaction`, `context overflow` e `fallback` (`run/engine.rs:187-194,216-241,404-455,898-948`; limite e validacao em `run/compaction.rs:64,173-195`) | Log com compactacao disparada quando o historico passa do budget e **sem** `context overflow after compaction` nem `provider refused: context`. `automatic compaction timed out; using fallback` e aceitavel apenas se o provider de resumo estiver lento/indisponivel; nesse caso registre como achado medio. Evidencia de #378 | Linhas de log `Run claimed conversation ownership`, `automatic compaction ...` e ausencia de `context overflow`; contagem de tokens em `/__byok-api__/api/overview`. |
| **Model enabled** | `GET /__byok-api__/api/models` (campo `enabled`) cruzado com o catalogo que o Cursor recebe; switch por grupo no desktop usa `PUT /__byok-api__/api/models/enabled` (`control/mod.rs:140-143`, `control/models.rs:56-64`), **somente observacao**: o testbed nao altera | Apos o mantenedor alternar o grupo manualmente, o `enabled` do JSON muda e o modelo some/aparece do seletor do Cursor, coerente com `published_models` (`model_catalog.rs:390-392`) e com a migracao `server/migrations/0013_add_model_enabled.sql`. Evidencia de #437 | Dois JSONs de `/api/models` (antes/depois) com `enabled`; `model_count` do log `appending BYOK models ...`; screenshot do seletor do Cursor antes/depois. |
| **Takeover** | `GET /__byok-api__/api/harness/cursor/status` (`control/mod.rs:243-246`, `control/harness.rs:11-13`) e leitura de `settings_applied`/`ca` (`local_app/mod.rs:54-66,110-147`). O caminho de escrita que NAO pode ser exercitado e `local_app/settings.rs:9-15` (chaves `http.proxy`, `http.proxySupport`, `cursor.general.disableHttp2`, `http.experimental.systemCertificatesV2`), com destino `%APPDATA%\Cursor\User\settings.json` (`local_app/settings.rs:17-34`) | `settings_applied: false` e `ca` diferente de `ready` durante toda a execucao de leitura. `integration` deve ficar `disabled`; `degraded` indica proxy rodando sem settings correspondentes. **Nunca** chamar `PUT .../harness/cursor/enabled` nem `POST .../ca/initialize`. | JSON do status completo; `LastWriteTime` de `%APPDATA%\Cursor\User\settings.json` antes/depois provando que nao mudou; screenshot do dashboard mostrando o estado local. |

---

## Referencia rapida das rotas confirmadas no codigo

| Rota | Metodo | Origem |
|------|--------|--------|
| `/__byok-api__/healthz` | GET | `server/src/api/cursor/handlers.rs:47` (handler `health`, `172-174`) |
| `/__byok-api__/api/models` | GET/POST | `server/src/control/mod.rs:130-133` |
| `/__byok-api__/api/models/enabled` | PUT | `server/src/control/mod.rs:140-143` |
| `/__byok-api__/api/overview` | GET | `server/src/control/mod.rs:144` |
| `/__byok-api__/api/settings/ports` | GET/PUT | `server/src/control/mod.rs:207-210` |
| `/__byok-api__/api/settings/observability` | GET/PUT | `server/src/control/mod.rs:203-206` |
| `/__byok-api__/api/harness/cursor/status` | GET | `server/src/control/mod.rs:243-246` |
| `/__byok-api__/api/harness/cursor/ca/initialize` | POST (proibido no testbed) | `server/src/control/mod.rs:247-250` |
| `/__byok-api__/api/harness/cursor/enabled` | PUT (proibido no testbed) | `server/src/control/mod.rs:251-254` |
| `/__byok-api__/api/plugins` | GET | `server/src/control/mod.rs:155` |
| `/agent.v1.AgentService/RunSSE` | POST | `server/src/api/cursor/handlers.rs:48` |
| `/aiserver.v1.AiService/AvailableModels` | POST | `server/src/api/cursor/handlers.rs:74-76` |
| `/aiserver.v1.ServerConfigService/GetServerConfig` | POST | `server/src/api/cursor/handlers.rs:70-73` |
| `/aiserver.v1.AiService/AvailableDocs` | POST | `server/src/api/cursor/handlers.rs:50-53` |
| `/aiserver.v1.AuthService/GetEmail` | POST | `server/src/api/cursor/handlers.rs:110-113` |
| `/aiserver.v1.DashboardService/GetMe` | POST | `server/src/api/cursor/handlers.rs:118` |
| `/aiserver.v1.AiService/KnowledgeBaseList` | POST | `server/src/api/cursor/handlers.rs:139-142` |
| `/aiserver.v1.AiService/FetchRelevantKnowledgeForConversation` | POST | `server/src/api/cursor/handlers.rs:151-154` |

Rotas roteadas localmente pelo proxy MITM (quando o takeover estiver ativo, fora do testbed):
`server/src/local_app/proxy.rs:214-250` (`is_local_path`) e `252-254` (`should_route_locally`).

---

## Versao do Cursor

| Item | Valor |
|------|-------|
| Cursor instalado nesta maquina | `3.32.14` |
| Minimo documentado para Remote SSH | `3.21.16` (`README.md:57`, `docs/remote-ssh.md:3`) |
| Divergencia | Registrar como achado de primeira classe se qualquer RPC acima responder formato inesperado. |

---

## Criterios de parada da checklist

- Cursor atual nao aponta para o proxy local: registrar "takeover nao ativo" e parar; nao ativar.
- `settings_applied` muda para `true` sem acao humana: **abortar** a execucao e abrir achado critico.
- Qualquer item obrigatorio de `verify-integration.ps1` falhar: registrar e nao seguir para as
  areas dependentes.
