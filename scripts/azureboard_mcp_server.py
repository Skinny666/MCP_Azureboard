#!/usr/bin/env python3

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any


PROTOCOL_FALLBACK = "2024-11-05"
SERVER_NAME = "azureboard-mcp"
SERVER_VERSION = "0.1.0"
REPO_ROOT = Path(__file__).resolve().parents[1]
CLI_PATH = REPO_ROOT / "cli" / "soluzi.ps1"


def write_message(payload: dict[str, Any]) -> None:
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    sys.stdout.buffer.write(f"Content-Length: {len(body)}\r\n\r\n".encode("ascii"))
    sys.stdout.buffer.write(body)
    sys.stdout.buffer.flush()


def read_message() -> dict[str, Any] | None:
    headers: dict[str, str] = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            return None
        if line in (b"\r\n", b"\n"):
            break
        name, value = line.decode("ascii").split(":", 1)
        headers[name.strip().lower()] = value.strip()

    length = int(headers.get("content-length", "0"))
    if length <= 0:
        return None
    body = sys.stdin.buffer.read(length)
    if not body:
        return None
    return json.loads(body.decode("utf-8"))


def jsonrpc_result(message_id: Any, result: dict[str, Any]) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": message_id, "result": result}


def jsonrpc_error(message_id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": message_id, "error": {"code": code, "message": message}}


def text_result(data: dict[str, Any], is_error: bool = False) -> dict[str, Any]:
    result: dict[str, Any] = {
        "content": [{"type": "text", "text": json.dumps(data, ensure_ascii=False, indent=2)}],
        "structuredContent": data,
    }
    if is_error:
        result["isError"] = True
    return result


def find_powershell() -> str:
    override = os.environ.get("AZUREBOARD_POWERSHELL")
    if override:
        return override

    for candidate in ("pwsh.exe", "pwsh", "powershell.exe", "powershell"):
        resolved = shutil.which(candidate)
        if resolved:
            return resolved

    raise RuntimeError(
        "PowerShell not found. Set AZUREBOARD_POWERSHELL to powershell.exe or pwsh."
    )


POWERSHELL_EXE = find_powershell()


def normalize_cli_payload(payload: Any, stderr: str = "") -> tuple[dict[str, Any], bool]:
    if not isinstance(payload, dict):
        data = {"raw": payload}
        if stderr:
            data["stderr"] = stderr
        return data, False

    if "ok" in payload:
        if payload.get("ok"):
            data = payload.get("data", {})
            if stderr:
                if isinstance(data, dict):
                    data = dict(data)
                    data["stderr"] = stderr
                else:
                    data = {"data": data, "stderr": stderr}
            return data, False

        error_payload: dict[str, Any] = {
            "error": payload.get("error", "Unknown CLI error"),
            "code": payload.get("code", "ERROR"),
        }
        if "data" in payload:
            error_payload["data"] = payload["data"]
        if stderr:
            error_payload["stderr"] = stderr
        return error_payload, True

    if stderr and isinstance(payload, dict):
        payload = dict(payload)
        payload["stderr"] = stderr
    return payload, False


def run_cli_json(arguments: list[str]) -> tuple[dict[str, Any], bool]:
    command = [
        POWERSHELL_EXE,
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        str(CLI_PATH),
        *arguments,
    ]

    process = subprocess.run(
        command,
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        encoding="utf-8",
    )

    stdout = process.stdout.strip()
    stderr = process.stderr.strip()

    if not stdout:
        payload = {
            "error": "CLI returned no stdout.",
            "code": "EMPTY_STDOUT",
            "stderr": stderr,
            "exitCode": process.returncode,
            "command": arguments,
        }
        return payload, True

    try:
        parsed = json.loads(stdout)
    except json.JSONDecodeError:
        payload = {
            "error": "CLI did not return valid JSON.",
            "code": "INVALID_JSON",
            "stdout": stdout,
            "stderr": stderr,
            "exitCode": process.returncode,
            "command": arguments,
        }
        return payload, True

    normalized, is_error = normalize_cli_payload(parsed, stderr=stderr)
    if process.returncode != 0:
        is_error = True
        if "exitCode" not in normalized:
            normalized["exitCode"] = process.returncode
    return normalized, is_error


def require_string(arguments: dict[str, Any], key: str) -> str:
    value = arguments.get(key)
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{key} is required")
    return value.strip()


def require_int(arguments: dict[str, Any], key: str) -> int:
    value = arguments.get(key)
    if not isinstance(value, int):
        raise ValueError(f"{key} must be an integer")
    return value


def tool_config_test(arguments: dict[str, Any]) -> tuple[dict[str, Any], bool]:
    return run_cli_json(["config", "test"])


def tool_workitem_get(arguments: dict[str, Any]) -> tuple[dict[str, Any], bool]:
    work_item_id = require_int(arguments, "id")
    return run_cli_json(["workitem", "get", str(work_item_id)])


def tool_card_create(arguments: dict[str, Any]) -> tuple[dict[str, Any], bool]:
    title = require_string(arguments, "title")
    command = ["card", "create", title]

    effort = arguments.get("effort")
    if effort is not None:
        if not isinstance(effort, (int, float)):
            raise ValueError("effort must be a number")
        command.extend(["-effort", str(effort)])

    dev = arguments.get("dev")
    if dev is not None:
        if not isinstance(dev, str) or not dev.strip():
            raise ValueError("dev must be a non-empty string")
        command.extend(["-dev", dev.strip()])

    sprint = arguments.get("sprint")
    if sprint is not None:
        if isinstance(sprint, (int, float)):
            sprint_value = str(int(sprint))
        elif isinstance(sprint, str) and sprint.strip():
            sprint_value = sprint.strip()
        else:
            raise ValueError("sprint must be a number or string")
        command.extend(["-sprint", sprint_value])

    state = arguments.get("state")
    if state is not None:
        if not isinstance(state, str) or not state.strip():
            raise ValueError("state must be a non-empty string")
        command.extend(["-state", state.strip()])

    return run_cli_json(command)


def tool_card_move(arguments: dict[str, Any]) -> tuple[dict[str, Any], bool]:
    work_item_id = require_int(arguments, "id")
    state = require_string(arguments, "state")
    command = ["card", "move", str(work_item_id), state]

    dev = arguments.get("dev")
    if dev is not None:
        if not isinstance(dev, str) or not dev.strip():
            raise ValueError("dev must be a non-empty string")
        command.extend(["-dev", dev.strip()])

    return run_cli_json(command)


def tool_card_comment(arguments: dict[str, Any]) -> tuple[dict[str, Any], bool]:
    work_item_id = require_int(arguments, "id")
    text = require_string(arguments, "text")
    command = ["card", "comment", str(work_item_id), text]

    dev = arguments.get("dev")
    if dev is not None:
        if not isinstance(dev, str) or not dev.strip():
            raise ValueError("dev must be a non-empty string")
        command.extend(["-dev", dev.strip()])

    return run_cli_json(command)


def tool_report_current_sprint(arguments: dict[str, Any]) -> tuple[dict[str, Any], bool]:
    return run_cli_json(["report", "sprint-current", "-json"])


TOOLS: list[dict[str, Any]] = [
    {
        "name": "config_test",
        "description": "Validate Azure DevOps configuration and perform a live API connectivity test.",
        "inputSchema": {
            "type": "object",
            "properties": {},
            "additionalProperties": False,
        },
    },
    {
        "name": "workitem_get",
        "description": "Fetch a work item summary by numeric ID.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {
                    "type": "integer",
                    "description": "Numeric Azure DevOps work item ID.",
                }
            },
            "required": ["id"],
            "additionalProperties": False,
        },
    },
    {
        "name": "card_create",
        "description": "Create an Azure DevOps Issue card with optional effort, assignee, sprint, and initial state.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": {"type": "string", "description": "Card title."},
                "effort": {"type": "number", "description": "Estimated effort in hours."},
                "dev": {
                    "type": "string",
                    "description": "Developer alias, exact display name, or email.",
                },
                "sprint": {
                    "anyOf": [{"type": "integer"}, {"type": "string"}],
                    "description": "Sprint number or exact sprint name.",
                },
                "state": {"type": "string", "description": "Initial workflow state."},
            },
            "required": ["title"],
            "additionalProperties": False,
        },
    },
    {
        "name": "card_move",
        "description": "Move a work item to another workflow state using bypassRules automatically.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {"type": "integer", "description": "Numeric Azure DevOps work item ID."},
                "state": {"type": "string", "description": "Target workflow state."},
                "dev": {
                    "type": "string",
                    "description": "Optional developer alias, exact display name, or email.",
                },
            },
            "required": ["id", "state"],
            "additionalProperties": False,
        },
    },
    {
        "name": "card_comment",
        "description": "Add a comment to a work item, optionally signing it with a resolved developer name.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {"type": "integer", "description": "Numeric Azure DevOps work item ID."},
                "text": {"type": "string", "description": "Comment text to add."},
                "dev": {
                    "type": "string",
                    "description": "Optional developer alias, exact display name, or email.",
                },
            },
            "required": ["id", "text"],
            "additionalProperties": False,
        },
    },
    {
        "name": "report_current_sprint",
        "description": "Return a structured JSON report for the currently active sprint.",
        "inputSchema": {
            "type": "object",
            "properties": {},
            "additionalProperties": False,
        },
    },
]


TOOL_HANDLERS = {
    "config_test": tool_config_test,
    "workitem_get": tool_workitem_get,
    "card_create": tool_card_create,
    "card_move": tool_card_move,
    "card_comment": tool_card_comment,
    "report_current_sprint": tool_report_current_sprint,
}


def handle_request(message: dict[str, Any]) -> dict[str, Any] | None:
    method = message.get("method")
    message_id = message.get("id")
    params = message.get("params", {})

    if method == "initialize":
        protocol_version = params.get("protocolVersion") or PROTOCOL_FALLBACK
        return jsonrpc_result(
            message_id,
            {
                "protocolVersion": protocol_version,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
            },
        )

    if method == "notifications/initialized":
        return None

    if method == "ping":
        return jsonrpc_result(message_id, {})

    if method == "tools/list":
        return jsonrpc_result(message_id, {"tools": TOOLS})

    if method == "prompts/list":
        return jsonrpc_result(message_id, {"prompts": []})

    if method == "resources/list":
        return jsonrpc_result(message_id, {"resources": []})

    if method == "tools/call":
        tool_name = params.get("name")
        arguments = params.get("arguments", {})
        handler = TOOL_HANDLERS.get(tool_name)
        if handler is None:
            return jsonrpc_result(
                message_id,
                text_result({"error": f"unknown tool: {tool_name}", "code": "UNKNOWN_TOOL"}, is_error=True),
            )

        try:
            payload, is_error = handler(arguments)
            return jsonrpc_result(message_id, text_result(payload, is_error=is_error))
        except Exception as exc:
            return jsonrpc_result(
                message_id,
                text_result(
                    {"error": str(exc), "tool": tool_name, "code": "TOOL_EXECUTION_ERROR"},
                    is_error=True,
                ),
            )

    return jsonrpc_error(message_id, -32601, f"Method not found: {method}")


def main() -> int:
    while True:
        message = read_message()
        if message is None:
            return 0
        response = handle_request(message)
        if response is not None:
            write_message(response)


if __name__ == "__main__":
    raise SystemExit(main())
