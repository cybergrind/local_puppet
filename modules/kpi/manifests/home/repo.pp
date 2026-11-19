# A checkout of github.com/<repo> at ~/<dir> (the title), cloned once and then
# left to the user (no pulls).
#   ssh  clone over ssh (private repos), with the user's ~/.ssh keys; guard it
#        with the <user>_id_rsa fact
define kpi::home::repo (
  Pattern[/\A[\w.-]+\/[\w.-]+\z/] $repo,
  String[1] $dir = $title,
  String[1] $user = $kpi::home::user,
  Boolean $ssh = false,
) {
  $repo_dir = "${kpi::home::home_dir}/${dir}"
  $url = $ssh ? {
    true    => "git@github.com:${repo}.git",
    default => "https://github.com/${repo}.git",
  }

  exec { "git clone ${repo}":
    command     => "git clone ${url} ${repo_dir}",
    provider    => shell,
    cwd         => $kpi::home::home_dir,
    user        => $user,
    environment => [
      "HOME=${kpi::home::home_dir}",
      'GIT_SSH_COMMAND=ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new',
    ],
    creates     => "${repo_dir}/.git/config",
    timeout     => 1800,
    require     => [File[$kpi::home::home_dir], Kpi::Install['git']],
  }
}
