#!/usr/bin/python3
"""Keep Steam games inside a VRAM limit, so the desktop always keeps some VRAM.

NVIDIA's driver charges every VRAM allocation to the caller's dmem cgroup.
With the cgroup at its dmem.max, it puts pageable allocations in system RAM
instead (the way Windows uses shared GPU memory); plain ones over the limit
fail. DXVK and vkd3d-proton allocate pageable memory
(VK_EXT_pageable_device_local_memory), so a game over the limit gets slower
instead of taking the VRAM the compositor needs.

Run as a user service (kpi::linux::game_vram), this sets dmem.max on the
service's own cgroup and moves every Steam game into it, next to itself (it
uses no VRAM): each process that Steam starts as `reaper SteamLaunch
AppId=...`, plus whatever was already started below it; later children
inherit the cgroup. VRAM a game allocated before the move stays charged where
it was, so the service has to be running before the game starts.

No sub-cgroups: systemd spawns a unit's processes in its cgroup, which the
kernel refuses once a controller (dmem, which systemd doesn't know) is enabled
for sub-cgroups, so the unit could never restart. KillMode=process keeps the
games running when the service stops. The Steam client stays outside: with a
game filling the limit, its own (plain) allocations there would fail.

Usage: kpi-game-vram LIMIT_MIB
"""

import os
import sys
import time
from pathlib import Path


CGROUP_ROOT = Path('/sys/fs/cgroup')
POLL_SECONDS = 0.5  # a Steam launch takes seconds to reach the GPU


def log(message: str) -> None:
    print(message, flush=True)


def own_cgroup() -> Path:
    for line in Path('/proc/self/cgroup').read_text().splitlines():
        if line.startswith('0::'):
            return CGROUP_ROOT / line[3:].lstrip('/')
    raise SystemExit('no cgroup v2 hierarchy')


def nvidia_region() -> str:
    for line in (CGROUP_ROOT / 'dmem.capacity').read_text().splitlines():
        if line.startswith('nvidia/'):
            return line.split()[0]
    raise SystemExit('the NVIDIA driver registered no dmem region (/sys/fs/cgroup/dmem.capacity)')


def enable_dmem(cgroup: Path) -> None:
    control = cgroup / 'cgroup.subtree_control'
    if 'dmem' not in control.read_text().split():
        try:
            control.write_text('+dmem')
        except OSError as e:
            raise SystemExit(f'cannot enable dmem in {cgroup} ({e}): is it delegated to the session?') from e


def wait_for_dmem(cgroup: Path, timeout: float = 30) -> None:
    """Wait until the parent offers dmem to cgroup: the login drop-in that
    enables it (kpi::linux::game_vram) runs while the user manager is already
    starting its units, this one included."""
    deadline = time.monotonic() + timeout
    while 'dmem' not in (cgroup / 'cgroup.controllers').read_text().split():
        if time.monotonic() > deadline:
            raise SystemExit(f'dmem is not enabled above {cgroup}: is the user@.service drop-in in place?')
        time.sleep(0.2)


def setup(limit_mib: int) -> Path:
    """Set dmem.max on this service's cgroup, which then holds the games."""
    games = own_cgroup()
    wait_for_dmem(games.parent)
    enable_dmem(games.parent)
    region = nvidia_region()
    (games / 'dmem.max').write_text(f'{region} {limit_mib * 1024 * 1024}')
    log(f'games cgroup {games}: {(games / "dmem.max").read_text().strip()}')
    return games


def steam_launch(argv: list[str]) -> str | None:
    """The AppId when argv runs Steam's `reaper SteamLaunch AppId=...`."""
    for i, arg in enumerate(argv[:-1]):
        if arg.endswith('/reaper') and argv[i + 1] == 'SteamLaunch':
            return next((a for a in argv[i + 2 :] if a.startswith('AppId=')), 'AppId=?')
    return None


class Process:
    __slots__ = ('game', 'launch', 'ppid')

    def __init__(self, ppid: int, launch: str | None) -> None:
        self.ppid = ppid
        self.launch = launch
        self.game: bool | None = None  # decided once, when first seen


def read_process(pid: int, uid: int) -> Process | None:
    """None for another user's process, or one that exited meanwhile."""
    try:
        if os.stat(f'/proc/{pid}').st_uid != uid:
            return None
        stat = Path(f'/proc/{pid}/stat').read_text()
        argv = Path(f'/proc/{pid}/cmdline').read_bytes().split(b'\0')
    except OSError:
        return None
    fields = stat[stat.rindex(')') + 2 :].split()  # the name may contain spaces and parentheses
    args = [a.decode(errors='replace') for a in argv if a]
    return Process(int(fields[1]), steam_launch(args))


def is_game(pid: int, known: dict[int, Process | None]) -> bool:
    """A Steam launch, or a process started below one. A process never moves
    below a launch later (reparenting only goes up), so this is decided once."""
    process = known.get(pid)
    if process is None:
        return False
    if process.game is None:
        process.game = process.launch is not None or is_game(process.ppid, known)
    return process.game


def watch(games: Path) -> None:
    """Each scan only looks at processes it hasn't seen before."""
    uid = os.getuid()
    known: dict[int, Process | None] = {}
    while True:
        pids = {int(name) for name in os.listdir('/proc') if name.isdigit()}
        for pid in known.keys() - pids:
            del known[pid]
        new = sorted(pids - known.keys())
        for pid in new:
            known[pid] = read_process(pid, uid)
        for pid in new:
            if not is_game(pid, known):
                continue
            try:
                (games / 'cgroup.procs').write_text(str(pid))  # a no-op for children born inside
            except OSError:
                continue  # exited meanwhile
            if (process := known[pid]) is not None and process.launch:
                log(f'moved Steam game {process.launch} (pid {pid}) into the limit')
        time.sleep(POLL_SECONDS)


def main() -> int:
    if len(sys.argv) != 2 or not sys.argv[1].isdigit():
        print('usage: kpi-game-vram LIMIT_MIB', file=sys.stderr)
        return 2
    watch(setup(int(sys.argv[1])))
    return 0


if __name__ == '__main__':
    sys.exit(main())
