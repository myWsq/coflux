# Device-managed agent integration

Coflux supplies agent integration with the native `coflux` CLI on macOS and Linux.
The desktop installer updates `$COFLUX_HOME/bin/coflux` atomically even when the
local daemon remains running. `cofluxd update` downloads and verifies the native CLI
alongside supervisor and worker before replacing the installed files. Old releases
without a CLI artifact remain installable; they do not provide this integration.
Worker-only hot upgrades do not replace the CLI or its integration.

## Launch and update

Supported automatic shell entry points are zsh, bash and fish. `claude`, `codex` and
`agy` resolve the installed native CLI on every invocation. User functions take
precedence. A self-referencing zsh/bash alias such as `alias codex='codex --yolo'`
keeps its arguments and still reaches the integration; an alias pointing elsewhere
bypasses it. fish follows the same rule even though its alias is a function: a
self-referencing alias, whether saved as a function file or defined in
`config.fish`, keeps its arguments and reaches the integration, while any other
function of that name takes precedence. Custom shells and dedicated launchers can
use:

```sh
coflux agent run claude -- --resume
coflux agent run codex -- resume
coflux agent run agy
coflux agent status
```

The first rollout requires a shell with the new wrapper. Shells already running the
pre-integration wrapper cannot acquire a new function automatically; open a new
terminal or use the explicit launch command. Once the wrapper is installed, an
already-open shell selects subsequent CLI updates on its next agent invocation.
An active agent is never restarted to update integration.

Each launch hashes the full native executable (which embeds the shared skills),
validates or creates an immutable directory under `agent-integrations/<sha256>`, and
pins both hooks and business CLI calls to that directory. Generated manifests,
hooks, executable bytes and the skills are checked before reuse. A damaged bundle
produces an unavailable message and the agent starts normally. The launcher never
modifies a bundle already referenced by another process.

Bundles are deliberately retained, including after exit, so suspended agents and
restored sessions cannot lose files. They can be removed during an explicit device
uninstall, after its agents have stopped. No automatic age-based deletion is used.
Run-status files are local acknowledgement snapshots under `agent-runs`; `status`
reports runs for the current terminal session and marks absent processes exited.
PID liveness is diagnostic, not proof that a reused PID is the original agent.

## Adapters and readiness

Claude uses a session plugin directory with discoverable skills (`coflux` and
`coflux-secret`). Codex uses session configuration hooks and absolute pointers to
the immutable skills. Both
execute the native CLI directly; no Node or Python interpreter is required on the
device. Python is used only by developer acceptance probes.

The verified native versions are Claude Code 2.1.269 and Codex CLI 0.154.0. Older
versions without these hook/command-line contracts are not supported. New host
versions should run the native acceptance probe before changing this adapter.
Compatibility with a retained local runtime is checked by the existing local
workspace API: successful responses must contain a nonempty workspace identity.
A missing, unreachable or incompatible API never yields a ready acknowledgement or
fabricated coordinates. This integration adds no new server wire-protocol contract.

Codex displays its native review UI when the hook definition needs approval.
Coflux never writes trust hashes or substitutes the user's configuration directory.
The initial message reports an unconfirmed integration and points to `/hooks`.
`coflux agent status` distinguishes unconfirmed, ready, unavailable, ended and
exited snapshots, independently of the agent's activity state. An acknowledgement
means a hook ran and successfully queried the local workspace API. Missing hooks
alone do not establish whether review is pending. If approval happens later,
UserPromptSubmit retries context acquisition and updates readiness.

SessionStart refreshes coordinates, including resume and compact sources. Codex
defers its compact-source SessionStart until immediately before the next model
request, including continuations within a turn. Ordinary
prompts avoid repeating unchanged context. Claude EnterWorktree/ExitWorktree follows
workspace ownership, WorktreeRemove forgets the deleted worktree, and the managed
worktree removal guidance remains enforced. These calls use the same local APIs as
the account CLI's existing integration.

### agy (Antigravity CLI)

agy cannot load hooks for a single session: hooks come only from installed plugins.
`coflux agent run agy` therefore keeps a small stub plugin at
`~/.gemini/config/plugins/coflux/`, which agy discovers and enables without an
install step. The stub holds `plugin.json` (`{"name":"coflux"}`), `hooks.json` and
`.coflux-managed`, an ownership marker agy does not read. It contains nothing
version-dependent: its single hook command runs
`$COFLUX_AGENT_BUNDLE/coflux agent hook agy` when that variable names a bundle and
otherwise prints `{}`, so an agy started outside Coflux sees no effect. A missing
stub directory is written next to its final name and renamed into place; a marked
directory has each differing file replaced atomically. A directory at that path
without the marker, or a symlink, is treated as the user's: the launcher writes
nothing, reports the integration as unavailable and starts agy without it. agy
receives no extra command-line arguments.

The hook answers two events. `SessionStart` locates the workspace from the payload's
`cwd` and injects the full block, or the unavailable block. `PreInvocation` runs
before every model call of a turn; only the turn's first call (`invocationNum` 0,
or absent, since agy omits zero-valued fields) is considered, and it injects the
block again only when the run is not yet ready or the workspace changed, as
UserPromptSubmit does for the other hosts. Every later call answers `{}` before
reading any file or calling the local API. Because agy runs hooks in the plugin
directory rather than the session's, every local API request the hook makes
declares the payload's `cwd` as its own; a payload without one gets `{}` (or the
unavailable block on `SessionStart`). agy parses hook output strictly, so the
hook always prints exactly one JSON object: `{}`, or the block as
`{"injectSteps":[{"systemMessage":{"systemMessage":"…"}}]}`.

Because the stub is global, every agy on the device runs the hook, including one
started in the same terminal that inherited this run's variables. The hook
therefore speaks only when it descends from the agy process this run's launcher
became (the `pid` in the run-status file); any other caller, or an unreadable
status file or process ancestry, gets `{}` and leaves the run untouched. Skills are
reached through the absolute paths in the block, as for Codex profiles. No agent
session id is relayed to Coflux for agy. The verified version is agy 1.6.0.

agy reports itself over OSC 7501 as `antigravity` (observed on agy 1.6.1); the
runtime reads that name as `agy`, the name process detection and every client use.

## Explicit workspace entry

`coflux workspace enter <path>` is the host-independent terminal migration command.
Create worktrees with `coflux workspace new`, or select an existing path, then enter
it explicitly. Entry reuses `workspace.locate`; same-repository validation,
registration, server-confirmed ownership and PTY preservation remain unchanged.
The lower-level `workspace locate` command remains available to Claude's native
EnterWorktree/ExitWorktree hooks without recording a Codex selection.

In a managed Codex invocation, entry saves the confirmed absolute workspace path
under `$COFLUX_HOME/agent-workspaces/`, keyed by native conversation ID, device and
project. Run acknowledgements bind CLI commands to the conversation announced by
the native hook. New conversations do not inherit selections, while compaction and
resume restore them even under a new launcher run or Coflux terminal. PostToolUse
and UserPromptSubmit verify the selected workspace and inject changed context;
they never migrate ownership based on command text or a transient tool workdir.
SessionStart revalidates and reattaches the selected path instead of reverting to
the host's original cwd. A missing path or failed validation produces unavailable
context and cannot silently fall back to that original directory.

Entry returns `hostCwdChanged: false`: no child process can change the host's cwd.
The shared skill requires explicit workdir/cwd for subsequent commands, absolute
paths for file tools, and reading the target AGENTS.md before edits. Sandbox
permissions remain controlled by the host. This is an explicit directory contract
with the agent, not transparent rewriting of every host tool. `resumeSupported`
is true only when the managed Codex conversation selection was saved. Outside that
integration, entry still migrates the terminal but does not promise restoration.
The npm entry point delegates this command to the native CLI so selection state
has one implementation.

## Optional and bypassed use

External terminals continue to use optional marketplace installation. Managed
integration does not edit global agent settings, with one exception: for agy it
maintains the stub plugin directory `~/.gemini/config/plugins/coflux/` and writes
nothing else under `~/.gemini`. Old Codex plugin management is outside this
mechanism and remains user-owned.

```sh
COFLUX_AGENT_INTEGRATION=off claude
COFLUX_AGENT_INTEGRATION=off codex
COFLUX_AGENT_INTEGRATION=off agy
```

User-supplied native launch arguments are preserved. An explicit native executable
path or `command claude` / `command codex` / `command agy` bypasses shell functions
as usual.

## Validation

```sh
node --test tests/src/agent-integration.test.mjs tests/src/cli-release-trust.test.mjs tests/src/release-sign.test.mjs
python3 tests/acceptance/agent-launch.py
python3 tests/acceptance/agent-hosts.py
python3 tests/acceptance/codex-workspace.py
```

The launcher probe checks an update within one live shell, immutable old files,
argument forwarding and unavailable-bundle fallback. The native-host probe uses
temporary homes and a loopback fake provider: no real credentials, model requests
or global configuration changes. It verifies actual model-input context, native
Codex review, unrelated user-hook coexistence and native session resume with changed
workspace coordinates. Both native compaction flows refresh context, and a changed
Codex delivery requires a new native review. The black-box CLI test separately
exercises delayed acknowledgement recovery and worktree cleanup.
The workspace probe uses a local Responses fixture to make real Codex execute the
entry command, checks the following model request for the selected-directory
context, and resumes the native conversation in another synthetic terminal.
