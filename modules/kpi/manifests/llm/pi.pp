# pi (npm @earendil-works/pi-coding-agent) with the pi-cybergrind package
# (github.com/cybergrind/pi-cybergrind): its checkout and node_modules,
# `pi install` of it, its keybindings.json linked into ~/.pi/agent, and the
# two settings it needs with pi 1.x (see its README).
#
# pi is installed into ~/.pi/cli, which sbox exposes, with a launcher script
# in ~/.local/bin (a script, not a symlink, so `sbox install` can move it
# aside). That only happens when there is no pi yet: a pi-mono checkout's
# launcher already displaced by sbox, or any pi on PATH, is left alone.
# Update with `npm update --prefix ~/.pi/cli`.
class kpi::llm::pi {
  $home = $kpi::llm::home_dir
  $user = $kpi::llm::user
  $checkout = "${kpi::llm::src_dir}/pi-cybergrind"
  $prefix = "${home}/.pi/cli"
  $settings = "${home}/.pi/agent/settings.json"

  $exec_defaults = {
    provider    => shell,
    cwd         => $home,
    user        => $user,
    environment => $kpi::llm::env,
    path        => $kpi::llm::path,
  }
  $has_pi = kpi::llm::has_agent('pi')

  file { ["${home}/.pi", "${home}/.pi/agent"]:
    ensure  => directory,
    owner   => $user,
    require => File[$home],
  }

  exec {
    default:
      * => $exec_defaults,
      ;
    'npm install pi-coding-agent':
      command => "npm install --prefix ${prefix} @earendil-works/pi-coding-agent",
      creates => "${prefix}/node_modules/.bin/pi",
      unless  => $has_pi,
      timeout => 900,
      require => [File["${home}/.pi"], Class['kpi::base_devel']],
      ;
    'pi launcher':
      command => @("CMD"/L),
        rm -f ${home}/.local/bin/pi && \
        printf '#!/bin/sh\nexec %s "$@"\n' ${prefix}/node_modules/.bin/pi >${home}/.local/bin/pi && \
        chmod 755 ${home}/.local/bin/pi
        | CMD
      onlyif  => "test -x ${prefix}/node_modules/.bin/pi",
      unless  => $has_pi,
      require => Exec['npm install pi-coding-agent'],
      ;
  }

  kpi::home::repo { $checkout: repo => 'cybergrind/pi-cybergrind' }

  kpi::home::link { '.pi/agent/keybindings.json':
    target  => "${checkout}/keybindings.json",
    require => [File["${home}/.pi/agent"], Kpi::Home::Repo[$checkout]],
  }

  exec {
    default:
      * => $exec_defaults,
      ;
    # npm rewrites node_modules/.package-lock.json on every install: once it is
    # newer than both manifests (a pull touches them), the install is current.
    'pi-cybergrind npm install':
      command => 'npm install',
      cwd     => "${home}/${checkout}",
      unless  => @(SH/L),
        test node_modules/.package-lock.json -nt package.json && \
        test node_modules/.package-lock.json -nt package-lock.json
        | SH
      timeout => 900,
      require => [Kpi::Home::Repo[$checkout], Class['kpi::base_devel']],
      ;
    'pi install pi-cybergrind':
      command => "pi install ${home}/${checkout}",
      unless  => "jq -e '.packages // [] | any(endswith(\"/pi-cybergrind\"))' ${settings}",
      require => [Exec['pi launcher', 'pi-cybergrind npm install'], File["${home}/.pi/agent"]],
      ;
    # tuiMode regular: tmux-scroll-compose needs tmux scrollback, which the
    # fullscreen TUI has none of. -builtin:mcp: its mcp.ts replaces pi's own.
    'pi settings for pi-cybergrind':
      command => @(CMD/L),
        f="$HOME/.pi/agent/settings.json"; [ -s "$f" ] || echo '{}' >"$f"; \
        t=$(mktemp "$f.XXXXXX") && \
        jq '.tuiMode = "regular" | .extensions = ((.extensions // []) | \
          if index("-builtin:mcp") then . else . + ["-builtin:mcp"] end)' "$f" >"$t" && \
        mv "$t" "$f"
        | CMD
      unless  => "jq -e '.tuiMode == \"regular\" and (.extensions // [] | index(\"-builtin:mcp\"))' ${settings}",
      require => Exec['pi install pi-cybergrind'],
      ;
  }
}
