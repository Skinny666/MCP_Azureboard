# AzureBoard

Toolkit para automacao de Azure DevOps com tres interfaces complementares:

- modulo PowerShell reutilizavel em `src/`
- CLI operacional em `cli/soluzi.ps1`
- servidor MCP local em `scripts/azureboard_mcp_server.py`

## Visao Geral

- `src/` concentra a integracao com a API do Azure DevOps
- `cli/` expoe comandos de negocio para uso humano e shell automation
- `reports/` mantem relatorios desacoplados
- `scripts/` hospeda a interface MCP
- `config/` reune o bootstrap de ambiente local

## Estrutura

```text
AzureBoard/
|-- cli/
|-- config/
|-- docs/
|-- reports/
|-- scripts/
|-- src/
|   `-- AzureBoard/
```

## Setup

1. Copie `config/local.example.ps1` para `config/local.ps1`.
2. Preencha `ADO_ORG`, `ADO_PROJECT` e `ADO_PAT`.
3. Teste a conexao:

```powershell
.\cli\soluzi.ps1 config test
```

## CLI

Comandos principais:

- `config test`
- `workitem get <id>`
- `card create <titulo> [-effort <n>] [-dev <alias|email>] [-sprint <n|nome>] [-state <estado>]`
- `card move <id> <estado> [-dev <alias|email>]`
- `card comment <id> <texto> [-dev <alias|email>]`
- `report sprint-current`
- `report sprint-current -json`

Os comandos estruturados retornam JSON com exit code consistente.

## MCP

O servidor MCP local expoe tools equivalentes para agentes:

- `config_test`
- `workitem_get`
- `card_create`
- `card_move`
- `card_comment`
- `report_current_sprint`

Veja `docs/mcp.md` para configuracao.

O exemplo de registro do servidor esta em `.mcp.json.example`.
