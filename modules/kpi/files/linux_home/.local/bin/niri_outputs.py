#!/usr/bin/env python3
"""Configure niri outputs and workspaces in ~/.config/niri/config.kdl based
on which external monitor(s) are currently connected, then move any
already-created named workspaces to their target monitor.

Three profiles:
- HDMI only:     workspaces 1-9 on HDMI, workspace 10 on the laptop panel.
                 Pause -> HDMI, Shift+Pause -> panel.
- DP only:       workspaces 1-9 on DP, workspace 10 on the panel.
                 Pause -> DP, Shift+Pause -> panel.
- Both externals: HDMI placed left of DP, workspaces 1-9 on DP,
                  workspace 10 on HDMI. The panel stays on but gets no
                  pinned workspaces. Pause -> DP, Shift+Pause -> HDMI.

HDMI, DP and the panel are the connected HDMI-A-*, DP-* and eDP-* outputs:
the kernel numbers connectors in driver probe order, so the same port is
DP-5 with the iGPU's driver loaded and DP-2 without it.
Alt+Pause and Alt+Shift+Pause do the same as without Alt.

The script rewrites four marker-delimited regions in config.kdl:
`niri_outputs.py: OUTPUTS / WORKSPACES / SCREENSHOTS / RENDER START/END`.

Niri only honours `open-on-output` when a workspace is first created, so
after a config reload existing workspaces stay put unless we move them
explicitly.

The RENDER region pins niri's renderer to the GPU that owns the connected
external monitors on hybrid-GPU hosts (works around niri issue #3079
where cross-GPU dmabuf scanout drops explicit sync). On single-GPU hosts
the region stays empty.  `render-drm-device` is read once at niri startup
— rewrites are not picked up by `niri msg action reload-config`.

Puppet owns config.kdl, so `./run` reverts the dynamic rewrite — re-run
this script after each puppet apply.
"""

import functools
import json
import re
import subprocess
import sys
from collections.abc import Callable
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal, TypedDict, overload


CONFIG_PATH = Path.home() / '.config' / 'niri' / 'config.kdl'
# Used when no output of that kind is connected
HDMI = 'HDMI-A-1'
DP = 'DP-1'
LAPTOP = 'eDP-1'
WORKSPACE_COUNT = 10

# The DP monitor is a 4K LG panel, but its EDID also exposes a native 2560x1440 mode.
# Driving it at 1440p @ scale 1.0 (instead of the preferred 4K @ auto scale
# 1.5) sends a real 1440p signal that the monitor's internal scaler stretches
# to the full panel. Games then see a true 2560x1440 display and allocate VRAM
# for that, rather than detecting a 4K output behind fractional scaling.
DP_MODE = '2560x1440'
DP_SCALE = '1.0'

OUTPUTS_REGION_RE = re.compile(
    r'(// niri_outputs\.py: OUTPUTS START\n).*?(^// niri_outputs\.py: OUTPUTS END)',
    re.DOTALL | re.MULTILINE,
)
WORKSPACES_REGION_RE = re.compile(
    r'(// niri_outputs\.py: WORKSPACES START\n).*?(^// niri_outputs\.py: WORKSPACES END)',
    re.DOTALL | re.MULTILINE,
)
SCREENSHOTS_REGION_RE = re.compile(
    r'(// niri_outputs\.py: SCREENSHOTS START\n).*?(^// niri_outputs\.py: SCREENSHOTS END)',
    re.DOTALL | re.MULTILINE,
)
RENDER_REGION_RE = re.compile(
    r'(// niri_outputs\.py: RENDER START\n).*?(^// niri_outputs\.py: RENDER END)',
    re.DOTALL | re.MULTILINE,
)
WORKSPACE_RULE_RE = re.compile(r'workspace\s+"([^"]+)"\s*\{\s*open-on-output\s+"([^"]+)"')
DRM_BY_PATH = Path('/dev/dri/by-path')
DRM_SYSFS = Path('/sys/class/drm')


@dataclass(frozen=True)
class Profile:
    name: str
    output_blocks: list[str]
    workspaces: list[tuple[str, str]]  # [(workspace name, output)]
    screenshot_primary: str  # Pause
    screenshot_secondary: str  # Shift+Pause


class Workspace(TypedDict):
    idx: int
    name: str | None
    output: str
    is_focused: bool


class OutputInfo(TypedDict, total=False):
    logical: dict[str, Any] | None


class OutputSelectionError(Exception):
    pass


# ---------- business logic (read top-to-bottom) ----------------------------


def notify_on_error(title: str) -> Callable:
    def decorator(func: Callable[..., int]) -> Callable[..., int]:
        @functools.wraps(func)
        def wrapper(*args, **kwargs) -> int:
            try:
                return func(*args, **kwargs)
            except (subprocess.CalledProcessError, FileNotFoundError, OutputSelectionError) as exc:
                notify(title, str(exc))
                return 1

        return wrapper

    return decorator


@notify_on_error('niri outputs')
def main() -> int:
    outputs = niri_query('outputs')
    connected = {name for name, info in outputs.items() if info.get('logical')}
    profile = pick_profile(Connectors.find(connected), connected, outputs)
    render_device = detect_render_device(connected)

    with focus_preserved():
        change_summary = rewrite_config(profile, render_device)
        moves_done = align_workspaces_to_config(available=connected)

    notify('niri config', f'{profile.name}: {change_summary}, moved {moves_done} workspace(s)')
    return 0


@dataclass(frozen=True)
class Connectors:
    hdmi: str
    dp: str
    laptop: str

    @staticmethod
    def find(connected: set[str]) -> Connectors:
        """The first connected output of each kind; see the module docstring."""

        def first(prefix: str, default: str) -> str:
            return min((name for name in connected if name.startswith(prefix)), default=default)

        return Connectors(first('HDMI-A-', HDMI), first('DP-', DP), first('eDP-', LAPTOP))


def dp_output_block(dp: str, position: str = '') -> str:
    """DP output block forcing the native 1440p mode at scale 1.0 (see
    DP_MODE). `position` is an optional extra statement, e.g. 'position x=N y=0;'."""
    inner = f'mode "{DP_MODE}"; scale {DP_SCALE};'
    if position:
        inner = f'{inner} {position}'
    return f'output "{dp}" {{ {inner} }}'


def pick_profile(names: Connectors, connected: set[str], outputs: dict[str, OutputInfo]) -> Profile:
    hdmi, dp, laptop = names.hdmi, names.dp, names.laptop
    has_hdmi = hdmi in connected
    has_dp = dp in connected
    if has_hdmi and has_dp:
        hdmi_width = logical_width(outputs[hdmi])
        return Profile(
            name=f'{hdmi} + {dp}',
            output_blocks=[
                f'output "{hdmi}" {{ position x=0 y=0; }}',
                dp_output_block(dp, f'position x={hdmi_width} y=0;'),
            ],
            workspaces=[*[(str(i), dp) for i in range(1, WORKSPACE_COUNT)], (str(WORKSPACE_COUNT), hdmi)],
            screenshot_primary=dp,
            screenshot_secondary=hdmi,
        )
    if has_hdmi:
        return Profile(
            name=f'{hdmi} only',
            output_blocks=[],
            workspaces=default_workspaces(hdmi, laptop),
            screenshot_primary=hdmi,
            screenshot_secondary=laptop,
        )
    if has_dp:
        return Profile(
            name=f'{dp} only',
            output_blocks=[dp_output_block(dp)],
            workspaces=default_workspaces(dp, laptop),
            screenshot_primary=dp,
            screenshot_secondary=laptop,
        )
    raise OutputSelectionError(f'need {hdmi} or {dp} connected')


def default_workspaces(external: str, laptop: str) -> list[tuple[str, str]]:
    pairs = [(str(i), external) for i in range(1, WORKSPACE_COUNT)]
    pairs.append((str(WORKSPACE_COUNT), laptop))
    return pairs


def rewrite_config(profile: Profile, render_device: str | None) -> str:
    text = CONFIG_PATH.read_text()
    new_text = replace_region(text, OUTPUTS_REGION_RE, render_outputs(profile.output_blocks), 'OUTPUTS')
    new_text = replace_region(new_text, WORKSPACES_REGION_RE, render_workspaces(profile.workspaces), 'WORKSPACES')
    new_text = replace_region(
        new_text,
        SCREENSHOTS_REGION_RE,
        render_screenshots(profile.screenshot_primary, profile.screenshot_secondary),
        'SCREENSHOTS',
    )
    new_text = replace_region(new_text, RENDER_REGION_RE, render_render(render_device), 'RENDER')
    if new_text == text:
        return 'unchanged'
    CONFIG_PATH.write_text(new_text)
    return 'rewritten'


def render_outputs(blocks: list[str]) -> str:
    return ''.join(f'{line}\n' for line in blocks)


def render_workspaces(pairs: list[tuple[str, str]]) -> str:
    return ''.join(f'workspace "{name}" {{ open-on-output "{output}"; }}\n' for name, output in pairs)


def render_screenshots(primary: str, secondary: str) -> str:
    # GSK_RENDERER=gl: GTK's Vulkan renderer segfaults in the NVIDIA driver when the editor opens.
    # Every binding also gets an Alt+ twin, so the shot works with Alt held down.
    shot = 'spawn-sh "GSK_RENDERER=gl glimpse-shot --screen {} --tool crop";'
    keys = [('Pause', primary), ('Shift+Pause', secondary)]
    return ''.join(
        f'    {mod + key:<{len("Alt+Shift+Pause")}} {{ {shot.format(screen)} }}\n'
        for key, screen in keys
        for mod in ('', 'Alt+')
    )


def render_render(device: str | None) -> str:
    if device is None:
        return ''
    return f'debug {{ render-drm-device "{device}"; }}\n'


def replace_region(text: str, region_re: re.Pattern[str], body: str, label: str) -> str:
    match = region_re.search(text)
    if not match:
        raise OutputSelectionError(f'{label} markers not found in {CONFIG_PATH}')
    return f'{text[: match.start()]}{match.group(1)}{body}{match.group(2)}{text[match.end() :]}'


def align_workspaces_to_config(*, available: set[str]) -> int:
    plan = parse_workspace_plan(CONFIG_PATH.read_text(), available)
    return sum(1 for entry in plan if place_workspace(*entry))


# ---------- helpers --------------------------------------------------------


def detect_render_device(connected: set[str]) -> str | None:
    """Pick a stable by-path render node when the host has multiple GPUs and
    all connected externals share one of them; otherwise return None and let
    niri choose. Workaround for niri issue #3079: when niri renders on a
    different GPU than the one driving a scanout connector, the cross-GPU
    dmabuf hand-off can drop explicit sync and produce visible glitches.
    Pinning the renderer to the externals' GPU avoids that hand-off."""
    if not DRM_BY_PATH.exists():
        return None
    render_links = sorted(DRM_BY_PATH.glob('pci-*-render'))
    if len(render_links) < 2:
        return None  # single GPU — niri's default is already correct
    card_to_render: dict[int, Path] = {}
    for render_link in render_links:
        card_link = render_link.with_name(render_link.name.replace('-render', '-card'))
        if not card_link.exists():
            continue
        target = card_link.resolve().name  # e.g. 'card0'
        if target.startswith('card') and target[4:].isdigit():
            card_to_render[int(target[4:])] = render_link
    external_cards: set[int] = set()
    for output in connected:
        if output.startswith('eDP'):
            continue  # laptop panel — not the source of the cross-GPU bug
        for card_idx in card_to_render:
            status = DRM_SYSFS / f'card{card_idx}-{output}' / 'status'
            if status.exists() and status.read_text().strip() == 'connected':
                external_cards.add(card_idx)
                break
    if len(external_cards) != 1:
        return None
    return str(card_to_render[external_cards.pop()])


def logical_width(info: OutputInfo) -> int:
    """Logical (scaled) width niri reports for a connected output. Niri
    auto-rearranges all outputs when any explicit position overlaps another,
    so neighbour positions must use the actual logical width — not a
    hard-coded one. See `niri msg outputs` for the source of truth."""
    logical = info.get('logical')
    if not logical or 'width' not in logical:
        raise OutputSelectionError('output has no logical geometry — is it connected?')
    return int(logical['width'])


def parse_workspace_plan(config_text: str, available_outputs: set[str]) -> list[tuple[str, str, int]]:
    """Return [(name, output, target_idx)] in config order, where target_idx
    is the workspace's 1-based position among config-defined workspaces on
    its output. Skips rules whose output is not currently connected."""
    names_per_output: dict[str, list[str]] = {}
    for name, output in WORKSPACE_RULE_RE.findall(config_text):
        if output in available_outputs:
            names_per_output.setdefault(output, []).append(name)
    return [
        (name, output, position)
        for output, names in names_per_output.items()
        for position, name in enumerate(names, start=1)
    ]


def place_workspace(name: str, target_output: str, target_idx: int) -> bool:
    """Place workspace `name` at (target_output, target_idx). Returns True
    if a move was actually performed."""
    workspace = find_workspace_by_name(name)
    if workspace is None:
        return False
    if workspace['output'] == target_output and workspace['idx'] == target_idx:
        return False
    if not focus_output(workspace['output']):
        return False
    # Numeric workspace names collide with indices in `--reference`, so
    # focus the workspace via its current idx on the focused monitor.
    niri_action('focus-workspace', str(workspace['idx']))
    if workspace['output'] != target_output:
        niri_action('move-workspace-to-monitor', target_output)
    niri_action('move-workspace-to-index', str(target_idx))
    return True


def find_workspace_by_name(name: str) -> Workspace | None:
    return next(
        (w for w in niri_query('workspaces') if w.get('name') == name),
        None,
    )


@contextmanager
def focus_preserved():
    initial = focused_output()
    try:
        yield
    finally:
        if initial:
            focus_output(initial)


def focused_output() -> str | None:
    return next(
        (workspace['output'] for workspace in niri_query('workspaces') if workspace['is_focused']),
        None,
    )


def focus_output(target_output: str, max_hops: int = 4) -> bool:
    for _ in range(max_hops):
        if focused_output() == target_output:
            return True
        niri_action('focus-monitor-next')
    return focused_output() == target_output


# ---------- niri IPC thin wrappers -----------------------------------------


@overload
def niri_query(resource: Literal['outputs']) -> dict[str, OutputInfo]: ...
@overload
def niri_query(resource: Literal['workspaces']) -> list[Workspace]: ...
def niri_query(resource: str) -> Any:
    result = subprocess.run(
        ['niri', 'msg', '--json', resource],
        capture_output=True,
        text=True,
        check=True,
    )
    return json.loads(result.stdout)


def niri_action(*command: str) -> None:
    subprocess.run(['niri', 'msg', 'action', *command], check=False)


def notify(title: str, body: str = '') -> None:
    subprocess.run(['notify-send', '-t', '5000', title, body])


if __name__ == '__main__':
    sys.exit(main())
