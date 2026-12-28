# Device-managed agent integration

Coflux supplies agent integration with the native `coflux` CLI on macOS and Linux.
The desktop installer updates `$COFLUX_HOME/bin/coflux` atomically even when the
local daemon remains running. `cofluxd update` downloads and verifies the native CLI
alongside launcher and runtime before replacing the installed files. Old releases
without a CLI artifact remain installable; they do not provide this integration.
Runtime-only hot upgrades do not replace the CLI or its integration.

## Launch and update

Supported automatic shell entry points are zsh, bash and fish. `claude`, `codex`,
`agy` and `fx` resolve the installed native CLI on every invocation. User functions take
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
coflux agent run fx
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
`coflux-secret`). Codex uses session configuration hooks; an interactive session gets
the immutable skills registered through a private app-server, and any other (one started
with a profile, `codex exec`) finds their absolute paths in the session block. Both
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
therefore speaks only when the run-status file names agy as the run's agent and the
hook descends from the agy process this run's launcher became (the `pid` in that
file). Any other caller, such as an agy started inside a managed Claude or Codex, or
an unreadable status file or process ancestry, gets `{}` and leaves the run untouched.
Skills are reached through the absolute paths in the block, as for Codex profiles. No
agent session id is relayed to Coflux for agy. The verified version is agy 1.6.0.

agy reports itself over OSC 7501 as `antigravity` (observed on agy 1.6.1); the
runtime reads that name as `agy`, the name process detection and every client use.

### fx

fx (Vercel's terminal coding agent) loads hooks only from its profile's `hooks.json`
and from the repository, never for a single session. The profile is `$FX_HOME` when
that is set and non-empty, else `~/.fx`. `coflux agent run fx` therefore keeps four
entries in `<profile>/hooks.json`, each in the list of its event:

| event | matcher | hook id | timeout |
| --- | --- | --- | --- |
| `SessionStart` | | `coflux-session-start` | 8 s |
| `UserPromptSubmit` | | `coflux-prompt` | 8 s |
| `PreToolUse` | `shell` | `coflux-worktree-guard` | 8 s |
| `SessionEnd` | | `coflux-session-end` | 3 s |

All four run the same command, which executes `$COFLUX_AGENT_BUNDLE/coflux agent hook
fx` when that variable names a bundle and otherwise does nothing, so an fx started
outside Coflux sees no effect. fx receives no extra command-line arguments.

The entries are frozen. fx approves the file as a whole, by a hash over all its hooks:
any change to an entry stops every fx hook the user has, including their own, until
they run `/trust` again. The entries therefore hold nothing version-dependent, and
updates of Coflux never touch them. The launch that adds them says on stderr which
file it changed and that `/trust` must be run once in fx. Coflux never writes fx's
trust record or its settings.

The file belongs to the user. An edit adds the missing entries and replaces, where it
stands, an entry that carries one of the four ids with other content; every other byte
of the file, its key order and its mode are kept, and the replacement is atomic. A
missing file is created with mode 0600. Nothing is written when:

- The profile directory does not exist. Another common program named `fx`, a JSON
  viewer, has no profile, so this is not the agent: it starts with no message, no run
  record and no `COFLUX_AGENT_RUN` or `COFLUX_AGENT_BUNDLE`.
- fx's hooks are off: `<profile>/settings.json` does not set `experimental.hooks` to
  `true`. The integration is reported as unavailable, with the command that turns them
  on (`fx config set experimental.hooks true`).
- All four entries are already there. This is every launch after the first one, and it
  also holds for a `hooks.json` that is a symlink to a file holding them.
- The file is anything else: a symlink, not a regular file, not valid JSON, or JSON of
  another shape. That includes one of the four ids used twice, under another event, or
  in one group with other hooks, where an edit could delete or double a hook. The
  integration is reported as unavailable, naming the file.

When the integration is unavailable, fx starts without it.

The hook answers `SessionStart` and `UserPromptSubmit` as Codex's does, with the same
block, and records the session's end. It relays the conversation id to Coflux on all
three events. Because the entries are global, every fx on the device runs them,
including one that inherited this run's variables. The hook speaks only when the
run-status file names fx as the run's agent and the hook's direct parent is the fx
process this run's launcher became (the `pid` in that file). A direct parent, not an
ancestor as for agy: an `fx ask` started by the managed fx's own shell descends from it
too. An fx inside a managed Claude or Codex, a nested fx, a subagent (its events carry
`agent_id`) and an unreadable status file or parent process get no output and leave the
run untouched.

`PreToolUse` runs before every shell call, so it does one thing only: the guard that
denies `git worktree remove` or `git worktree move` on a Coflux workspace, with the
decision Claude's `Bash` calls get. It reads the call's own `cwd` when there is one,
and applies to every fx that reaches the bundle, nested ones and subagents included.

An fx terminal is recognised only by fx's own OSC 7501 reports (`app=fx`). Process
detection does not know the name, because it would report the JSON viewer as an agent.

fx conversation ids can start with `_`. The centre accepts only ids that start with a
letter or a digit, so clients have no conversation id for such a terminal, and what
depends on it (the reading view, dictation context) is not available there. The hook
and the saved workspace selection are local and work with any id.

The verified version is fx 0.0.21 (`91451fe`).

## Explicit workspace entry

`coflux workspace enter <path>` is the host-independent terminal migration command.
Create worktrees with `coflux workspace new`, or select an existing path, then enter
it explicitly. Entry reuses `workspace.locate`; same-repository validation,
registration, server-confirmed ownership and PTY preservation remain unchanged.
The lower-level `workspace locate` command remains available to Claude's native
EnterWorktree/ExitWorktree hooks without recording a selection.

In a managed Codex or fx invocation, entry saves the confirmed absolute workspace path
under `$COFLUX_HOME/agent-workspaces/`, keyed by host, native conversation ID, device
and project. Run acknowledgements bind CLI commands to the conversation announced by
the native hook; until that hook has run, entry fails and names the approval it waits
for (`/hooks` in Codex, `/trust` in fx). New conversations do not inherit selections,
while every SessionStart of the same conversation (resume, and compaction in Codex)
restores them even under a new launcher run or Coflux terminal. UserPromptSubmit
verifies the selected workspace and injects changed context;
it never migrates ownership based on command text or a transient tool workdir.
SessionStart revalidates and reattaches the selected path instead of reverting to
the host's original cwd. A missing path or failed validation produces unavailable
context and cannot silently fall back to that original directory.

Entry returns `hostCwdChanged: false`: no child process can change the host's cwd.
The shared skill requires explicit workdir/cwd for subsequent commands, absolute
paths for file tools, and reading the target AGENTS.md before edits. Sandbox
permissions remain controlled by the host. This is an explicit directory contract
with the agent, not transparent rewriting of every host tool. `resumeSupported`
is true only when the managed Codex or fx conversation selection was saved. Outside that
integration, entry still migrates the terminal but does not promise restoration.
The npm entry point delegates this command to the native CLI so selection state
has one implementation.

## Optional and bypassed use

Terminals outside Coflux get no integration: no plugin is published for them. In a
Coflux terminal without an executable `$COFLUX_HOME/bin/coflux`, the shell wrapper
starts `claude` with the plugin directory shipped in Coflux.app
(`COFLUX_CLAUDE_PLUGIN_DIR`, set only when the desktop app started the daemon), and
every other agent without integration. Managed
integration does not edit global agent settings, with two exceptions. For agy it
maintains the stub plugin directory `~/.gemini/config/plugins/coflux/` and writes
nothing else under `~/.gemini`. For fx it keeps its four entries in
`<profile>/hooks.json` and writes nothing else in the profile. Old Codex plugin
management is outside this mechanism and remains user-owned.

```sh
COFLUX_AGENT_INTEGRATION=off claude
COFLUX_AGENT_INTEGRATION=off codex
COFLUX_AGENT_INTEGRATION=off agy
COFLUX_AGENT_INTEGRATION=off fx
```

User-supplied native launch arguments are preserved. An explicit native executable
path or `command claude` / `command codex` / `command agy` / `command fx` bypasses
shell functions as usual.

## Validation

```sh
node --test tests/src/cli-release-trust.test.mjs tests/src/release-sign.test.mjs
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
Codex delivery requires a new native review.
The workspace probe uses a local Responses fixture to make real Codex execute the
entry command, checks the following model request for the selected-directory
context, and resumes the native conversation in another synthetic terminal.
