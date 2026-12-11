# codebase-memory-mcp (github.com/DeusData/codebase-memory-mcp): its static
# binary in ~/.local/bin (upstream's install.sh with --skip-config, once; then
# `codebase-memory-mcp update`), wired into each installed agent by
# `codebase-memory-mcp install --clients=<agent>`: the MCP server (pi gets an
# extension instead), a skill, subagents, the AGENTS.md pointer and its hooks.
# Claude's hooks and permission are already in the deployed
# ~/.claude/settings.json, which puppet puts back after the first install.
# Indexing a project stays manual ("Index this project", or
# `codebase-memory-mcp config set auto_index true`).
#
# Replaces CodeGraph: `codegraph uninstall` drops its agent configs and its
# bundle while it is still around. Project .codegraph/ indexes are left alone.
class kpi::llm::codebase_memory {
  $home = $kpi::llm::home_dir

  Exec {
    provider    => shell,
    cwd         => $home,
    user        => $kpi::llm::user,
    environment => $kpi::llm::env,
    path        => $kpi::llm::path,
  }

  exec { 'codegraph uninstall':
    command => 'codegraph uninstall --yes',
    onlyif  => 'command -v codegraph',
    require => File[$home],
  }

  exec { 'codebase-memory-mcp install.sh':
    command => 'curl -fsSL https://raw.githubusercontent.com/DeusData/codebase-memory-mcp/main/install.sh | bash -s -- --skip-config',
    creates => "${home}/.local/bin/codebase-memory-mcp",
    timeout => 900,
    require => File[$home],
  }

  $targets = {
    'claude' => {
      'onlyif' => kpi::llm::has_agent('claude'),
      'unless' => "jq -e '.mcpServers[\"codebase-memory-mcp\"]' ${home}/.claude.json",
    },
    'codex'  => {
      'onlyif' => kpi::llm::has_agent('codex'),
      'unless' => "grep -qs '^\\[mcp_servers\\.codebase-memory-mcp\\]' ${home}/.codex/config.toml",
    },
    'cursor' => {
      'onlyif' => kpi::llm::has_agent('cursor-agent'),
      'unless' => "jq -e '.mcpServers[\"codebase-memory-mcp\"]' ${home}/.cursor/mcp.json",
    },
    'pi'     => {
      'onlyif' => kpi::llm::has_agent('pi'),
      'unless' => "test -f ${home}/.pi/agent/extensions/cbmem.ts",
    },
  }

  $targets.each |String $target, Hash $step| {
    exec { "codebase-memory-mcp install --clients=${target}":
      command => "codebase-memory-mcp install -y --clients=${target}",
      onlyif  => $step['onlyif'],
      unless  => $step['unless'],
      require => [Exec['codebase-memory-mcp install.sh'], Exec['codegraph uninstall']],
    }
  }
}
