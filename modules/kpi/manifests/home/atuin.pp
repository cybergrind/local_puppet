# Atuin for the coding agents: its MCP server (`atuin mcp`, read-only history
# search) registered with claude, codex, pi and the cursor agent, plus the
# hooks that record the shell commands codex and pi run (claude's and the
# cursor agent's are in the deployed ~/.claude/settings.json and
# ~/.cursor/hooks.json).
#
# Under sbox every agent launched from one directory gets the same
# ATUIN_HOME, so these all share that directory's history, never ~/.atuin.
# Each step runs only once its agent is installed and is skipped when it is
# already in place; the agent CLIs edit their own config files.
class kpi::home::atuin {
  $home = $kpi::home::home_dir
  # SKIP_SANDBOX: the agents in ~/.local/bin may be sbox wrappers.
  $env = ["HOME=${home}", 'SKIP_SANDBOX=1']
  $path = ["${home}/.local/bin", '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin', '/bin']

  $steps = {
    'atuin mcp install claude-code' => {
      'onlyif' => 'command -v claude',
      'unless' => "jq -e '.mcpServers.atuin' ${home}/.claude.json",
    },
    'atuin mcp install codex' => {
      'onlyif' => 'command -v codex',
      'unless' => "grep -qs '^\\[mcp_servers\\.atuin\\]' ${home}/.codex/config.toml",
    },
    'atuin hook install codex' => {
      'onlyif' => 'command -v codex',
      'unless' => "grep -qs 'atuin hook codex' ${home}/.codex/hooks.json",
    },
    'atuin mcp install pi' => {
      'onlyif' => 'command -v pi',
      'unless' => "jq -e '.mcpServers.atuin' ${home}/.pi/agent/mcp.json",
    },
    'atuin hook install pi' => {
      'onlyif' => 'command -v pi',
      'unless' => "test -f ${home}/.pi/agent/extensions/atuin.ts",
    },
    # atuin knows no cursor harness: add the server to its mcp.json directly.
    'cursor mcp.json: atuin' => {
      'command' => @(CMD/L),
        f="$HOME/.cursor/mcp.json"; t=$(mktemp "$f.XXXXXX") && \
        jq --arg a "$(command -v atuin)" '.mcpServers.atuin = {command: $a, args: ["mcp"]}' "$f" >"$t" && \
        mv "$t" "$f"
        | CMD
      'onlyif'  => "test -f ${home}/.cursor/mcp.json",
      'unless'  => "jq -e '.mcpServers.atuin' ${home}/.cursor/mcp.json",
    },
  }

  $steps.each |String $title, Hash $step| {
    exec { $title:
      command     => $step['command'].lest || { $title },
      onlyif      => $step['onlyif'],
      unless      => $step['unless'],
      provider    => shell,
      cwd         => $home,
      user        => $kpi::home::user,
      environment => $env,
      path        => $path,
      require     => [Kpi::Install['atuin'], File[$home]],
    }
  }
}
