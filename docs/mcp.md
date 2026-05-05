# MCP Server

## Overview

AzureBoard now includes a local stdio MCP server that exposes the main Azure DevOps actions as structured tools.

Server script:

- `scripts/azureboard_mcp_server.py`

## Exposed Tools

- `config_test`
- `workitem_get`
- `card_create`
- `card_move`
- `card_comment`
- `report_current_sprint`

All tool results are returned as structured JSON. Tool errors are surfaced with `isError: true` at the MCP layer.

## Local Setup

1. Create `config/local.ps1` from `config/local.example.ps1`.
2. Fill in `ADO_ORG`, `ADO_PROJECT`, and `ADO_PAT`.
3. Copy `.mcp.json.example` to `.mcp.json` in the workspace root, or register the server manually in your MCP client.

Example local config:

```json
{
  "mcpServers": {
    "azureboard": {
      "command": "python",
      "args": ["scripts/azureboard_mcp_server.py"],
      "env": {
        "PYTHONUTF8": "1"
      }
    }
  }
}
```

## Notes

- The server reuses `cli/soluzi.ps1` as the execution backend.
- The MCP layer only exposes commands with stable structured output.
- If `python` or `powershell` is not available in `PATH`, configure them explicitly in your client environment.
- You can override the PowerShell executable with `AZUREBOARD_POWERSHELL`.
