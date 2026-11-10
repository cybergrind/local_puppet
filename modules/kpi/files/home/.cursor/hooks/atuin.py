#!/usr/bin/env python3
"""Cursor agent hook: record the agent's shell commands in atuin, author `cursor`.

atuin has no Cursor harness (`atuin hook <agent>` doesn't parse Cursor's
camelCase events or its `Shell` tool), so this does what those hooks do with
`atuin history start` / `atuin history end`, keyed by `tool_use_id`.
Registered in ~/.cursor/hooks.json for preToolUse, postToolUse and
postToolUseFailure on `Shell`. preToolUse is a permission hook: anything but
valid JSON on stdout blocks the command, so `allow` is printed first, whatever
happens after. Under sbox, ATUIN_HOME is the launch directory's shared history.
"""

import contextlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


AUTHOR = 'cursor'
TIMEOUT = 10


def exit_code(event: dict) -> int:
    if event.get('hook_event_name') == 'postToolUseFailure':
        return 124 if event.get('failure_type') == 'timeout' else 130 if event.get('is_interrupt') else 1
    try:
        output = json.loads(event.get('tool_output') or '{}')
    except ValueError:
        return 0
    code = output.get('exitCode') if isinstance(output, dict) else None
    return code if isinstance(code, int) else 0


def record(event: dict) -> None:
    atuin = shutil.which('atuin')
    tool_use_id = re.sub(r'[^A-Za-z0-9_.-]', '_', str(event.get('tool_use_id') or ''))
    if not atuin or not tool_use_id or event.get('tool_name') != 'Shell':
        return
    id_file = Path(tempfile.gettempdir()) / f'atuin-cursor-hook-{tool_use_id}'
    tool_input = event.get('tool_input')
    if not isinstance(tool_input, dict):
        tool_input = {}
    cwd = next((d for d in (tool_input.get('working_directory'), event.get('cwd')) if d and os.path.isdir(d)), None)

    if event.get('hook_event_name') == 'preToolUse':
        command = tool_input.get('command')
        if not isinstance(command, str) or not command.strip() or tool_input.get('is_background'):
            return
        args = [atuin, 'history', 'start', '--author', AUTHOR, '--author-kind', 'agent', '--', command]
        result = subprocess.run(args, cwd=cwd, capture_output=True, text=True, timeout=TIMEOUT)
        if result.returncode == 0 and result.stdout.strip():
            id_file.write_text(result.stdout.strip())
    elif event.get('hook_event_name') in ('postToolUse', 'postToolUseFailure'):
        try:
            history_id = id_file.read_text().strip()
        except OSError:
            return
        id_file.unlink(missing_ok=True)
        args = [atuin, 'history', 'end', history_id, '--exit', str(exit_code(event))]
        subprocess.run(args, cwd=cwd, capture_output=True, timeout=TIMEOUT)


def main() -> None:
    try:
        event = json.load(sys.stdin)
    except ValueError:
        event = {}
    if not isinstance(event, dict):
        event = {}
    if event.get('hook_event_name') == 'preToolUse':
        print(json.dumps({'permission': 'allow'}), flush=True)
    # History is best effort: never fail the agent's command over it.
    with contextlib.suppress(OSError, subprocess.SubprocessError):
        record(event)


if __name__ == '__main__':
    main()
