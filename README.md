# cursor-byok

A local implementation of Cursor's backend.

[![Release](https://img.shields.io/github/v/release/decsters01/cursor-byok?style=flat-square)](https://github.com/decsters01/cursor-byok/releases)
[![License](https://img.shields.io/github/license/decsters01/cursor-byok?style=flat-square)](./LICENSE)
[![Platforms](https://img.shields.io/badge/platform-macOS%20%7C%20Windows%20%7C%20Linux-lightgrey?style=flat-square)](https://github.com/decsters01/cursor-byok/releases)

[Download](https://github.com/decsters01/cursor-byok/releases) · [Report an Issue](https://github.com/decsters01/cursor-byok/issues)

![Connect cursor-byok to a wide range of model APIs](./images/en-brand-1.png)

![cursor-byok dashboard](./images/en-home-1.png)

## About

cursor-byok is an open-source local model gateway for Cursor. It runs a service on your machine that connects Cursor to the model APIs you configure, routes model requests through your own providers, and preserves Cursor Agent capabilities such as tool calling, Skills, and MCP.

You can connect OpenAI- and Anthropic-compatible services, customize endpoints, model IDs, API keys, and request parameters, and use model channels beyond the options built into the platform.

> [!IMPORTANT]
> cursor-byok is free and open source, but the model APIs you connect may charge for usage. This is an independent project and is not affiliated with or endorsed by Cursor or its developers.

This repository is a fork of [cursor-byok](https://github.com/leookun/cursor-byok) by leookun, maintained by [decsters01](https://github.com/decsters01).

## Features

- **Bring your own model channels:** Configure your own API endpoint, credentials, and model IDs.
- **Multiple API protocols:** Use OpenAI- and Anthropic-compatible APIs or a custom endpoint.
- **Model management:** Add, duplicate, edit, reorder, and batch-test multiple model configurations.
- **Connection benchmarks:** Measure time to first token, generation speed, and inspect raw provider responses.
- **Agent workflows:** Keep tool calling, Skills, MCP, and multi-turn conversations available.
- **Session metrics:** Track token usage, cache hit rate, conversation turns, and estimated value.
- **Cross-platform:** Run on macOS, Windows, and Linux.

## Quick Start

1. Download the latest build for your platform from [GitHub Releases](https://github.com/decsters01/cursor-byok/releases), or build from source (see [Development](#development)).
2. Launch cursor-byok, open **Model Settings**, and enter the endpoint, API key, and model ID.
3. Test the model configuration. Once it passes, return to the dashboard and start the service.
4. After upgrading Cursor or configuring a model for the first time, quit Cursor completely and restart it.
5. Start a new conversation and select the configured model.

## Remote SSH

Use **Cursor 3.21.16 or newer**. Keep cursor-byok running on your local machine, with local CA (certificate authority), proxy integration, and model configuration completed.

1. Connect to your SSH host in Cursor.
2. In Cursor Settings, select **Remote [SSH: host]** and open that host's remote settings JSON. Set this once per SSH host, not only in local User or workspace settings. Merge this property without replacing your other settings:

   ```json
   {
     "cursorAgentHost.remoteInferenceRoute": "always"
   }
   ```

3. Save, then run **Developer: Reload Window** from the command palette.
4. Start a **new chat**, select a configured BYOK model explicitly (not **Auto**), and send a request. An existing chat does not validate the new route.

```text
SSH workspace / remote Agent
    → Cursor's native inference route → local Cursor client
    → local cursor-byok → configured model provider
Tool execution remains in the SSH workspace.
```

This route requires **no SSH tunnel and no local CA installation on the remote host**. Keep the local service bound to loopback; do not expose it publicly or copy CA private keys to the remote host.

The application's **Local: on/off** labels describe local proxy configuration only. Neither those labels nor a successful local model test verifies Remote SSH. Agent streaming, remote file and terminal tools, search, WebFetch, MCP, Skills, Tab, and commit generation must be checked separately; this setup guide is not a claim that every feature has passed end-to-end SSH testing. See the [Remote SSH verification checklist](./docs/remote-ssh.md).

### Troubleshooting Remote SSH

- **A remote process cannot connect to `127.0.0.1` or `localhost`:** those addresses refer to the remote machine when used there, not your local desktop. Check the effective **Remote [SSH: host]** setting, reload the window, and test a new chat before changing ports or networking.
- **Certificate errors:** diagnose these separately from loopback connection failures. Record the failing process, destination, and certificate error. Check the trust configuration on the machine making that connection. A certificate error alone does not prove that a tunnel or remote installation of the local CA is needed. Keep TLS verification enabled and never share CA private keys or credentials.

## Model Management

Model configurations support both OpenAI and Anthropic API protocols. Each model channel can independently define its context window, maximum output tokens, reasoning effort, custom headers, and additional request parameters.

![cursor-byok model settings](./images/en-model-1.png)

## How It Works

```text
Cursor client
    │
    │ Agent requests and tool results
    ▼
cursor-byok local service
    │
    │ OpenAI- / Anthropic-compatible requests
    ▼
Your model API
```

cursor-byok handles protocol adaptation, model request forwarding, tool-call coordination, and conversation state on your machine. API keys and application settings are stored locally; requests are still sent to the model provider you configure.

## Why This Project

Many Agent products bundle their tool capabilities with a fixed set of models, subscriptions, and billing options, leaving users limited to the channels offered by the platform.

cursor-byok is built to return model choice to the user. Developers can make full use of the APIs and credits they already have, choose the models and providers that fit their needs, and self-host related services when required.

## Development

Prerequisites: Rust (with Cargo), Node.js, and npm.

| Command | What it does |
| --- | --- |
| `make dev-desktop` | Run the Tauri desktop app in development |
| `make dev-web` | Run the web frontend only |
| `make dev-server` | Run the local server |
| `make build-desktop` | Build the desktop installer |
| `make build-server` | Build the server binary |
| `make build-web` | Build the frontend |
| `make check` | Format, lint, and test everything |
| `make build-docker` | Build the Docker image |

Project layout:

```text
apps/desktop   Tauri desktop app (React frontend + Rust shell)
server         Local gateway server
crates         Shared Rust crates
protocols      Protocol definitions
docs           Documentation
scripts        Helper scripts
```

## License

This project is open source under the [MIT License](./LICENSE). Original work © 2026 leookun.
