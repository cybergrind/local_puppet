# Steam games get at most kpi::home::game_vram_mb of VRAM, the rest of their
# (pageable) allocations goes to system RAM, so the desktop always keeps some.
# kpi-game-vram (files/kpi-game-vram.py) runs as a user service and moves each
# game into its cgroup, which has dmem.max set. On the 620 drivers this needs
# the patched nvidia-open-dkms (pkgbuilds/nvidia-open-dkms/README.md).
class kpi::linux::game_vram {
  $user = $kpi::linux::user
  $home = $kpi::linux::home_dir
  $limit = $kpi::home::game_vram_mb
  $script = '/usr/local/bin/kpi-game-vram'
  $unit = "${home}/.config/systemd/user/kpi-game-vram.service"

  # systemd doesn't know the dmem (device memory) cgroup controller and never
  # enables it, not even in the root (containerd does there, but only once it
  # has started, after the first login). The service needs it down to
  # user@<uid>.service and enables it in app.slice itself. Accounting only, no
  # limit; '-': a failure here never fails the login.
  file { '/etc/systemd/system/user@.service.d':
    ensure => directory,
  }
  -> file { '/etc/systemd/system/user@.service.d/50-dmem.conf':
    content => @(UNIT),
      [Service]
      ExecStartPost=-+/bin/sh -c 'cd /sys/fs/cgroup && for d in . user.slice user.slice/user-%i.slice \
          user.slice/user-%i.slice/user@%i.service; do \
          grep -qw dmem $$d/cgroup.subtree_control || echo +dmem > $$d/cgroup.subtree_control; done'
      | UNIT
  }
  ~> exec { 'game_vram daemon-reload':
    command     => '/bin/systemctl daemon-reload',
    refreshonly => true,
  }

  file { $script:
    source => 'puppet:///modules/kpi/kpi-game-vram.py',
    mode   => '0755',
  }

  file { $unit:
    content => @("UNIT"),
      [Unit]
      Description=Keep Steam games inside ${limit} MiB of VRAM (kpi::linux::game_vram)

      [Service]
      ExecStart=${script} ${limit}
      # the service's cgroup, with dmem.max set, holds the mover and the games;
      # stopping or restarting the mover must not kill them
      KillMode=process
      Restart=on-failure
      RestartSec=5

      [Install]
      WantedBy=default.target
      | UNIT
    owner   => $user,
    require => File[$home],
  }

  # a new limit or a new script takes effect now
  exec { "${user} restart kpi-game-vram":
    command     => '/bin/systemctl --user daemon-reload && /bin/systemctl --user try-restart kpi-game-vram.service',
    refreshonly => true,
    user        => $user,
    environment => ["XDG_RUNTIME_DIR=/run/user/${kpi::home::uid}"],
    provider    => shell,
    subscribe   => [File[$unit], File[$script]],
  }

  kpi::linux::user_service { 'kpi-game-vram.service':
    user    => $user,
    require => [File[$unit], File[$script]],
  }
}
