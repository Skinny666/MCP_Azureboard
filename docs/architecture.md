# Architecture

## Layers

- `src/AzureBoard`: reusable PowerShell module for Azure DevOps API access
- `cli/soluzi.ps1`: operational command interface with structured JSON output
- `reports/`: human-oriented reporting entrypoints
- `scripts/azureboard_mcp_server.py`: stdio MCP wrapper for agent and tool consumption
- `config/`: local bootstrap and credentials outside version control

## Key Decisions

- The CLI is the single orchestration entrypoint for operational workflows.
- The MCP server wraps the CLI instead of duplicating Azure DevOps business logic.

## Next Steps

- Split the PowerShell module into domain-focused files
- Add automated tests for CLI argument parsing and MCP tool wrappers
- Add board and sprint mutation commands if the workflow expands
