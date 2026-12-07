# apm-overlay

> Stackable, reversible overlays of [apm](https://github.com/microsoft/apm) packages — globally or per project.

> [!IMPORTANT]
> This is a personal, community-run open-source project published by Igor
> Menkov. It is not a Microsoft product and is not affiliated with, endorsed
> by, or supported by Microsoft. References to Microsoft- or GitHub-owned
> open-source projects identify public upstream dependencies only.

`apm-overlay` lets you keep a small, hand-curated **baseline** of apm packages
in your project (or user scope) and temporarily layer task-specific
**overlays** on top — then cleanly undo them when the task is done.

It is a thin sidecar around stock `apm install` / `apm uninstall`. It does not
fork or shadow apm; it shells out to it. An "overlay" is just a regular apm
project directory whose `dependencies` list is what gets layered.

## Why

The native apm workflow has one `apm.yml` per scope. Adding a task-specific
package mutates that manifest and your lockfile, and remembering exactly what
to remove afterwards is a chore. `apm-overlay`:

- Treats a set of packages as a **named, reusable unit** (the overlay).
- Records which packages each overlay actually added (state file).
- Removes **only those packages** on uninstall — never the baseline, never
  packages another active overlay still claims.
- Supports both **global** (`~/.apm/`) and **project** scopes with identical
  ergonomics.

## Documents

| Doc | Read when |
|---|---|
| [README.md](./README.md) (this file) | First touch, install, 30-second tour |
| [architecture.md](./docs/architecture.md) | You want to know how/why it works, or you're considering a contribution / merge into apm |
| [usage.md](./docs/usage.md) | Day-to-day reference — every command, common recipes, troubleshooting |
| [CONTRIBUTING.md](./CONTRIBUTING.md) | You want to report an issue or open a pull request |
| [SECURITY.md](./SECURITY.md) | You need to report a vulnerability privately |

## Install

Prereqs: `apm` >= 0.16, Python 3.9+ with `venv`/`pip`, and Git.

### Windows (PowerShell 5.1 or 7)

Install [Python](https://www.python.org/downloads/windows/) and
[Git for Windows](https://git-scm.com/downloads/win), then install APM using
its [official Windows installer](https://github.com/microsoft/apm):

```powershell
irm https://aka.ms/apm-windows | iex
# Alternatively: winget install --id Microsoft.APM --exact
```

Bootstrap `apm-overlay` (review downloaded scripts before running):

```powershell
$installer = Invoke-RestMethod https://raw.githubusercontent.com/imenkov/apm-overlay/main/install.ps1
& ([scriptblock]::Create($installer))
# Pin a branch or tag:
& ([scriptblock]::Create($installer)) -Version main
```

Or install from a clone:

```powershell
git clone https://github.com/imenkov/apm-overlay.git
Set-Location apm-overlay
.\tools\local-install.ps1
apm-overlay --version
apm-overlay list
```

The Windows installer creates `<repo>\.venv` and an ASCII `apm-overlay.cmd`
launcher. Bootstrap defaults are `$env:LOCALAPPDATA\Programs\apm-overlay\repo`
for the checkout and `$env:LOCALAPPDATA\Programs\apm-overlay\bin` for the
launcher. The launcher refers to paths under `%LOCALAPPDATA%` through that
variable, expanded at runtime, so non-ASCII user profile names work; a repository
outside `%LOCALAPPDATA%` must have an ASCII-only path.
The bootstrap runs the checked-out installer in memory too, so execution
policies that block script files do not interrupt it.
It updates the current process and **persistent user** PATH and overlay
configuration, without requiring administrator rights. Restart other open
terminals to pick up those changes. The launcher also works in Command Prompt.
APM, Python and Git are prerequisites, not installed by these scripts.

```powershell
.\tools\local-install.ps1 -NoPersist           # current process only
.\tools\local-install.ps1 -DryRun              # no files or environment changes
.\tools\local-install.ps1 -Python 'C:\Python312\python.exe' -BinDir "$HOME\bin"
.\tools\local-install.ps1 -OverlaysDirs "$HOME\team-overlays;$HOME\personal-overlays"
.\tools\local-install.ps1 -OverlaysDir "$HOME\single-library"
Get-Help .\tools\local-install.ps1 -Full
```

`-NoPersist` does not remove configuration saved by a previous install.
When changing library configuration, the installer clears the unselected
singular/plural variable in each configured environment scope. Existing plural
configuration takes precedence unless `-OverlaysDir` is explicitly selected.
Without either setting, the installed repository's `overlays` directory is used.

Bootstrap accepts `-InstallHome`, `-Repository` (`owner/repo`), `-Version`,
and the same `-BinDir`, `-Python`, library, `-NoPersist` and `-DryRun` options.
It also honors `APM_OVERLAY_HOME`, `APM_OVERLAY_REPO`, `APM_OVERLAY_VERSION`,
`APM_OVERLAY_BIN_DIR`, `APM_OVERLAYS_DIRS` and `APM_OVERLAYS_DIR`.
Repeat installs update the requested branch to its fetched tip; a dirty
checkout or mismatched origin is rejected rather than overwritten.

### macOS/Linux quick install (apm-style)

```bash
curl -sSL https://raw.githubusercontent.com/imenkov/apm-overlay/main/install.sh | sh
```

Pin a branch or tag:

```bash
curl -sSL https://raw.githubusercontent.com/imenkov/apm-overlay/main/install.sh | sh -s -- @main
# or
VERSION=v0.1.0 curl -sSL https://raw.githubusercontent.com/imenkov/apm-overlay/main/install.sh | sh
```

The installer creates a dedicated virtual environment and launcher, so
macOS/Homebrew Python does not fail with `externally-managed-environment`.

### macOS/Linux local install (from cloned repo)

```bash
cd "$HOME/src/imenkov/apm-overlay"
./tools/local-install.sh
```

Optional flags:

```bash
./tools/local-install.sh --help
./tools/local-install.sh --shell-rc ~/.zshrc --bin-dir ~/.local/bin
```

Bootstrap environment overrides:

```bash
APM_OVERLAY_HOME="$HOME/.local/share/apm-overlay" \
APM_OVERLAY_BIN_DIR="$HOME/.local/bin" \
APM_OVERLAYS_DIRS="$HOME/team-overlays:$HOME/personal-overlays" \
curl -sSL https://raw.githubusercontent.com/imenkov/apm-overlay/main/install.sh | sh
```

`APM_OVERLAYS_DIRS` is an `os.pathsep`-separated library list (`:` on
macOS/Linux, `;` on Windows). The legacy singular `APM_OVERLAYS_DIR` and the
installer's `--overlays-dir` option remain supported.

Re-source your shell, then verify:

```bash
apm-overlay --version
apm-overlay list
```

## 30-second tour

```bash
# What's available?
apm-overlay list
apm-overlay show automation

# Apply an overlay globally (or omit -g for the current project)
apm-overlay install automation -g --target copilot
apm-overlay status -g

# Undo — only removes what THIS overlay added
apm-overlay uninstall automation -g
```

Every command supports `--dry-run` for previewing and `-v` to print the exact
`apm` invocation under the hood.

## Authoring an overlay

An overlay is a regular apm project. Scaffold one with apm itself:

```bash
OVERLAY_LIBRARY="${APM_OVERLAYS_DIR:-$HOME/.apm/overlays}"
cd "$OVERLAY_LIBRARY"
apm plugin init my-overlay -y --target copilot
$EDITOR my-overlay/apm.yml          # add packages under dependencies.apm
```

Only `description` and `dependencies` are read by `apm-overlay`; the rest is
standard apm metadata and is preserved (so the overlay can also be tested with
plain `apm install`).

See [usage.md](./docs/usage.md) for the full reference and
[architecture.md](./docs/architecture.md) for design details.

## Community and license

This project is licensed under the [MIT License](./LICENSE).

Contributions are welcome. Please read [CONTRIBUTING.md](./CONTRIBUTING.md),
follow the [Code of Conduct](./CODE_OF_CONDUCT.md), and report security issues
privately using the guidance in [SECURITY.md](./SECURITY.md).
