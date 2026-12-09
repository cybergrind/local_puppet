# System-level Arch config: X input, pam_cap, gamescope, udev, systemd timeouts and reboot watchdog,
# lock before sleep, logind, NVIDIA app profile. Per-user bits (capability.conf) are in kpi::linux.
class kpi::system {
  include kpi::os

  if $kpi::os::is_arch {
    file { '/etc/X11/xorg.conf.d/50-synaptics.conf':
      source  => 'puppet:///modules/kpi/50-synaptics.conf',
      require => [Kpi::Install['xf86-input-synaptics']],
    }

    # pam_cap hands out /etc/security/capability.conf (kpi::linux) at login
    file { '/etc/pam.d/system-login':
      source => 'puppet:///modules/kpi/system-login',
    }

    exec { 'gamescope-cap-sys-nice':
      command => '/usr/bin/setcap cap_sys_nice=eip /usr/bin/gamescope',
      unless  => '/usr/bin/getcap /usr/bin/gamescope | /usr/bin/grep -q cap_sys_nice',
      require => [Kpi::Install['gamescope']],
    }

    # NVIDIA's GL driver keeps freed buffers in a per-process pool, so niri and
    # the glimpse shell hold onto VRAM that games need. The driver ships this
    # profile for Hyprland, KWin, mutter, Xwayland but not niri (niri wiki,
    # "High VRAM usage fix"); procname is an exact match. Applies on restart.
    $nvidia_no_reuse = ['niri', 'glimpse-agents', 'glimpse-lock', 'glimpse-notifications',
      'glimpse-panel', 'glimpse-wallpaper']
    $nvidia_profiles = {
      'rules'    => [{
          'pattern' => {
            'op'  => 'or',
            'sub' => $nvidia_no_reuse.map |$p| { { 'feature' => 'procname', 'matches' => $p } },
          },
          'profile' => 'No VidMem Reuse (kpi)',
      }],
      'profiles' => [{
          'name'     => 'No VidMem Reuse (kpi)',
          'settings' => [{ 'key' => 'GLVidHeapReuseRatio', 'value' => 0 }],
      }],
    }

    file { ['/etc/nvidia', '/etc/nvidia/nvidia-application-profiles-rc.d']:
      ensure => directory,
    }
    -> file { '/etc/nvidia/nvidia-application-profiles-rc.d/50-kpi-no-vidmem-reuse.json':
      content => "${stdlib::to_json_pretty($nvidia_profiles)}\n",
    }

    # Disable PS4/PS5 controller touchpad from acting as a mouse
    file { '/etc/udev/rules.d/99-ds4-touchpad.rules':
      source => 'puppet:///modules/kpi/99-ds4-touchpad.rules',
    }

    $shutdown_timeout = "[Manager]\nDefaultTimeoutStopSec=1min\n"

    file { '/etc/systemd/system.conf.d':
      ensure => directory,
    }
    -> file { '/etc/systemd/system.conf.d/50-shutdown-timeout.conf':
      content => $shutdown_timeout,
    }

    # A reboot must finish within 60s whatever hangs. reboot.target gives the
    # orderly stop 40s, then reboots via reboot(2) without unmounting
    # (reboot-immediate). The hardware watchdog covers the rest: PID 1 pings it
    # every 10s while running (catches PID 1 stuck in sync() or worse) and
    # systemd-shutdown arms it for 20s (catches hangs in unmounts, drivers,
    # the kernel's own shutdown). A hung poweroff becomes a reboot too.
    file { '/etc/systemd/system.conf.d/50-watchdog.conf':
      content => "[Manager]\nRuntimeWatchdogSec=20s\nRebootWatchdogSec=20s\n",
      require => File['/etc/systemd/system.conf.d'],
    }
    ~> exec { 'systemd-daemon-reexec':
      command     => '/bin/systemctl daemon-reexec',
      refreshonly => true,
    }

    file { '/etc/systemd/system/reboot.target.d':
      ensure => directory,
    }
    -> file { '/etc/systemd/system/reboot.target.d/50-hard-timeout.conf':
      content => "[Unit]\nJobTimeoutSec=40s\nJobTimeoutAction=reboot-immediate\n",
      notify  => Exec['systemd-daemon-reexec'],
    }

    file { '/etc/systemd/user.conf.d':
      ensure => directory,
    }
    -> file { '/etc/systemd/user.conf.d/50-shutdown-timeout.conf':
      content => $shutdown_timeout,
    }

    file { '/etc/systemd/system/lock-before-sleep.service':
      source => 'puppet:///modules/kpi/lock-before-sleep.service',
    }
    ~> exec { 'enable lock-before-sleep':
      command => '/bin/systemctl enable lock-before-sleep.service',
      unless  => '/bin/systemctl is-enabled lock-before-sleep.service',
    }

    # Ignore the power button so the cat can't power the machine off.
    # Powering on is firmware-level and unaffected by this.
    file { '/etc/systemd/logind.conf.d':
      ensure => directory,
    }
    -> file { '/etc/systemd/logind.conf.d/50-power-button.conf':
      content => "[Login]\nHandlePowerKey=ignore\nHandlePowerKeyLongPress=ignore\n",
    }
    ~> exec { 'restart-logind':
      command     => '/bin/systemctl restart systemd-logind',
      refreshonly => true,
    }
  }
}
