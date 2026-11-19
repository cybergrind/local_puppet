# CodeGraph (github.com/colbymchenry/codegraph): its self-contained bundle in
# ~/.codegraph with ~/.local/bin/codegraph (upstream's install.sh, once; then
# `codegraph upgrade`), and its MCP server wired into each installed agent by
# `codegraph install`, which also adds its section to the agent's
# CLAUDE.md / AGENTS.md. Claude's permission and prompt hook for it are already
# in the deployed ~/.claude/settings.json. Indexing a project stays manual
# (`codegraph init`).
class kpi::llm::codegraph {
  $home = $kpi::llm::home_dir

  exec { 'codegraph install.sh':
    command     => 'curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh | sh',
    creates     => "${home}/.codegraph/current",
    provider    => shell,
    cwd         => $home,
    user        => $kpi::llm::user,
    environment => $kpi::llm::env,
    path        => $kpi::llm::path,
    timeout     => 900,
    require     => File[$home],
  }

  $targets = {
    'claude' => {
      'onlyif' => 'command -v claude',
      'unless' => "jq -e '.mcpServers.codegraph' ${home}/.claude.json",
    },
    'codex'  => {
      'onlyif' => 'command -v codex',
      'unless' => "grep -qs '^\\[mcp_servers\\.codegraph\\]' ${home}/.codex/config.toml",
    },
    'cursor' => {
      'onlyif' => 'command -v cursor-agent',
      'unless' => "jq -e '.mcpServers.codegraph' ${home}/.cursor/mcp.json",
    },
    # the pi target is newer than some installed bundles
    'pi'     => {
      'onlyif' => 'command -v pi && codegraph install --print-config pi',
      'unless' => "jq -e '.mcpServers.codegraph' ${home}/.pi/agent/mcp.json",
    },
  }

  $targets.each |String $target, Hash $step| {
    exec { "codegraph install --target=${target}":
      command     => "codegraph install --target=${target} --yes",
      onlyif      => $step['onlyif'],
      unless      => $step['unless'],
      provider    => shell,
      cwd         => $home,
      user        => $kpi::llm::user,
      environment => $kpi::llm::env,
      path        => $kpi::llm::path,
      require     => Exec['codegraph install.sh'],
    }
  }
}
