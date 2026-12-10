# The coding agents and their tooling, declared from kpi::home on Linux/macOS:
# codebase-memory-mcp, pi with the pi-cybergrind package, skillctl and sbox
# (firejail wrappers around the agent CLIs) from various-ideas, and atuin in
# every agent.
# The agents themselves (claude, codex, cursor agent) update themselves and are
# not installed here.
#   src_dir  where the checkouts go, relative to home. Never managed itself:
#            `git clone` follows a symlinked ~/devel, creates a missing one,
#            and fails on a dangling one (an unmounted disk) rather than
#            replacing it.
#   sbox     wrap the agent CLIs in sbox (`sbox install`); needs firejail
class kpi::llm (
  String[1] $user,
  String[1] $home_dir,
  String[1] $src_dir = 'devel/github',
  Boolean $sbox = $kpi::os::is_arch,
) {
  # Every exec in the parts runs as the user with these. SKIP_SANDBOX: the
  # agents in ~/.local/bin may be sbox wrappers.
  $env = ["HOME=${home_dir}", 'SKIP_SANDBOX=1']
  $path = ["${home_dir}/.local/bin", '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin', '/bin']

  contain kpi::llm::codebase_memory
  contain kpi::llm::pi
  contain kpi::llm::various_ideas
  contain kpi::llm::atuin

  # sbox install wraps the pi launcher; atuin and codebase-memory-mcp register
  # with pi.
  Class['kpi::llm::pi'] -> Class['kpi::llm::various_ideas']
  Class['kpi::llm::pi'] -> Class['kpi::llm::atuin']
  Class['kpi::llm::pi'] -> Class['kpi::llm::codebase_memory']
}
