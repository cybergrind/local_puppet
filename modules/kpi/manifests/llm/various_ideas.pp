# The various-ideas checkout (private, cloned over ssh, so only once the
# <user>_id_rsa fact sees a key) and the agent tools in it, linked into
# ~/.local/bin: skillctl (pinned agent skills from git) and sbox (firejail
# sandbox for the agent CLIs). `sbox install` puts its wrappers in place of
# claude, codex, pi, agent and cursor-agent, keeping the originals in
# ~/.local/share/sbox/real; it runs again whenever one is missing (an agent's
# installer relinked its launcher, say).
class kpi::llm::various_ideas {
  $user = $kpi::llm::user
  $dir = "${kpi::llm::src_dir}/various-ideas"

  if str2bool($facts["${user}_id_rsa"]) {
    kpi::home::repo { $dir:
      repo => 'cybergrind/various-ideas',
      ssh  => true,
    }

    kpi::home::link { '.local/bin/skillctl':
      target  => "${dir}/skillctl/skillctl",
      require => Kpi::Home::Repo[$dir],
    }

    if $kpi::llm::sbox {
      kpi::home::link { '.local/bin/sbox':
        target  => "${dir}/sbox/sbox",
        require => Kpi::Home::Repo[$dir],
      }

      exec { 'sbox install':
        command     => 'sbox install',
        unless      => @(SH/L),
          s=$(readlink -f "$HOME/.local/bin/sbox"); \
          for n in $(cat "$HOME/.local/share/sbox/agents" 2>/dev/null || echo claude codex pi agent cursor-agent); do \
            [ "$(readlink -f "$HOME/.local/bin/$n")" = "$s" ] || exit 1; \
          done
          | SH
        provider    => shell,
        cwd         => $kpi::llm::home_dir,
        user        => $user,
        environment => $kpi::llm::env,
        path        => $kpi::llm::path,
        require     => [Kpi::Home::Link['.local/bin/sbox'], Kpi::Install['firejail']],
      }
    }
  }
}
