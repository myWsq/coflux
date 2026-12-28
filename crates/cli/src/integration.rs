//! Per-invocation integration. The launcher may update; hooks and skill files may not.
use crate::handle;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs;
use std::io;
use std::os::unix::{fs::PermissionsExt, process::CommandExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

mod codex;
mod workspace;
mod worktree_guard;

pub use workspace::enter as enter_workspace;
pub(crate) use worktree_guard::deny_decision as worktree_guard_decision;

const SKILL: &str = include_str!("../../../packages/cli/skills/coflux/SKILL.md");
const SECRET_SKILL: &str = include_str!("../../../packages/cli/skills/coflux-secret/SKILL.md");
/// The reference files the `coflux` skill links as `references/<topic>.md`: agents read them on
/// demand, so every one must be installed beside `SKILL.md` or the links point at nothing.
/// Adding a reference file is adding one row here (a test pins the list to the links in SKILL.md).
const SKILL_REFERENCES: &[(&str, &str)] = &[
    (
        "skills/coflux/references/account-cli.md",
        include_str!("../../../packages/cli/skills/coflux/references/account-cli.md"),
    ),
    (
        "skills/coflux/references/annotations.md",
        include_str!("../../../packages/cli/skills/coflux/references/annotations.md"),
    ),
    (
        "skills/coflux/references/canvas.md",
        include_str!("../../../packages/cli/skills/coflux/references/canvas.md"),
    ),
    (
        "skills/coflux/references/executor.md",
        include_str!("../../../packages/cli/skills/coflux/references/executor.md"),
    ),
    (
        "skills/coflux/references/handles.md",
        include_str!("../../../packages/cli/skills/coflux/references/handles.md"),
    ),
    (
        "skills/coflux/references/workspaces.md",
        include_str!("../../../packages/cli/skills/coflux/references/workspaces.md"),
    ),
];
/// Claude events the managed integration hooks, each for a job other than turn state (which comes
/// from OSC 7501): session context and the agent session id (`SessionStart`, `UserPromptSubmit`),
/// the worktree guard (`PreToolUse`), worktree follow (`PostToolUse`), the session's end
/// (`SessionEnd`) and worktree forget (`WorktreeRemove`).
const CLAUDE_EVENTS: &[&str] = &[
    "SessionStart",
    "UserPromptSubmit",
    "PreToolUse",
    "PostToolUse",
    "SessionEnd",
    "WorktreeRemove",
];
/// Codex events the managed integration hooks: session context, the agent session id and the
/// session's end.
const CODEX_EVENTS: &[&str] = &["SessionStart", "UserPromptSubmit", "SessionEnd"];
/// agy loads hooks only from installed plugins, never for one session, so the launcher keeps a
/// stub plugin in agy's global plugin directory. The stub holds no version-dependent content: its
/// hook forwards to the bundle this run pinned in `COFLUX_AGENT_BUNDLE`, and answers `{}` (inject
/// nothing) for an agy that `coflux agent run` did not launch.
const AGY_PLUGIN_DIR: &str = ".gemini/config/plugins/coflux";
/// Marks the stub directory as Coflux's own. agy does not read it; a directory without it belongs
/// to someone else and is never written.
const AGY_PLUGIN_MARKER: &str = ".coflux-managed";
const AGY_HOOK_COMMAND: &str = r#"if [ -n "$COFLUX_AGENT_BUNDLE" ] && [ -x "$COFLUX_AGENT_BUNDLE/coflux" ]; then exec "$COFLUX_AGENT_BUNDLE/coflux" agent hook agy; else echo '{}'; fi"#;
/// fx loads hooks only from its profile's `hooks.json` (and the repository), never for one session,
/// so the launcher keeps four entries there. FROZEN, this command and every field of [`FX_HOOKS`]
/// alike: fx approves the file by one hash over all its hooks, so changing any of them stops every
/// fx hook the user has, their own included, until they run `/trust` again. Nothing here depends on
/// the version: the command forwards to the bundle this run pinned in `COFLUX_AGENT_BUNDLE`, and
/// does nothing where that variable is not set. It `exec`s, so the hook's direct parent is fx itself
/// (see [`descends_from_run`]).
const FX_HOOK_COMMAND: &str = r#"if [ -n "$COFLUX_AGENT_BUNDLE" ] && [ -x "$COFLUX_AGENT_BUNDLE/coflux" ]; then exec "$COFLUX_AGENT_BUNDLE/coflux" agent hook fx; fi"#;
/// The four entries, frozen like [`FX_HOOK_COMMAND`]. The ids are how a later launch finds them.
const FX_HOOKS: [FxHook; 4] = [
    FxHook { event: "SessionStart", matcher: None, id: "coflux-session-start", timeout: 8 },
    FxHook { event: "UserPromptSubmit", matcher: None, id: "coflux-prompt", timeout: 8 },
    FxHook { event: "PreToolUse", matcher: Some("shell"), id: "coflux-worktree-guard", timeout: 8 },
    FxHook { event: "SessionEnd", matcher: None, id: "coflux-session-end", timeout: 3 },
];
/// How many ancestors the agy hook walks looking for the run's agy (see [`descends_from_run`]).
const AGY_ANCESTRY_DEPTH: usize = 32;
const UNAVAILABLE_CONTEXT: &str = "<coflux-session>Coflux integration is unavailable. Run `coflux agent status` to inspect it; do not reuse old session coordinates.</coflux-session>";

fn home() -> PathBuf {
    std::env::var_os("COFLUX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".coflux")
        })
}
fn quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\\''"))
}
fn string(value: &Value, key: &str) -> String {
    value[key].as_str().unwrap_or_default().to_string()
}
fn env(key: &str) -> String {
    std::env::var(key).unwrap_or_default()
}
fn now() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos()
}
fn private_dir(path: &Path) -> io::Result<()> {
    fs::create_dir_all(path)?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o700))
}
fn atomic_json(path: &Path, value: &Value) -> io::Result<()> {
    atomic_write(path, &value.to_string())
}
fn atomic_write(path: &Path, content: &str) -> io::Result<()> {
    let temporary = path.with_extension(format!("{}.{}.tmp", std::process::id(), now()));
    fs::write(&temporary, content)?;
    let result = fs::rename(&temporary, path);
    let _ = fs::remove_file(&temporary);
    result
}

/// Hash the executable itself: it embeds all integration behavior and the skill.
fn prepare() -> Result<PathBuf, String> {
    let executable = std::env::current_exe().map_err(|e| e.to_string())?;
    let bytes = fs::read(&executable).map_err(|e| e.to_string())?;
    let id = format!("{:x}", Sha256::digest(&bytes));
    let parent = home().join("agent-integrations");
    private_dir(&parent).map_err(|e| e.to_string())?;
    let root = parent.join(&id);
    let mut assets = vec![
        ("skills/coflux/SKILL.md", SKILL.to_string()),
        ("skills/coflux-secret/SKILL.md", SECRET_SKILL.to_string()),
        (".claude-plugin/plugin.json", json!({"name":"coflux", "version":env!("CARGO_PKG_VERSION"), "description":"Coflux terminal integration"}).to_string()),
        ("hooks/hooks.json", claude_hooks(&root).to_string()),
        ("integration.json", json!({"schemaVersion":1,"id":id,"cliVersion":env!("CARGO_PKG_VERSION")}).to_string()),
    ];
    assets.extend(
        SKILL_REFERENCES
            .iter()
            .map(|(path, content)| (*path, content.to_string())),
    );
    let validate = || -> Result<(), String> {
        let installed = fs::read(root.join("coflux")).map_err(|e| e.to_string())?;
        if Sha256::digest(&installed) != Sha256::digest(&bytes)
            || assets.iter().any(|(path, expected)| {
                fs::read_to_string(root.join(path)).ok().as_ref() != Some(expected)
            })
        {
            return Err("Coflux integration files are damaged; reinstall this version".into());
        }
        Ok(())
    };
    if root.is_dir() {
        validate()?;
        return Ok(root);
    }
    let temporary = parent.join(format!(".{}-{}", std::process::id(), now()));
    let result = (|| -> io::Result<()> {
        private_dir(&temporary)?;
        fs::write(temporary.join("coflux"), &bytes)?;
        fs::set_permissions(temporary.join("coflux"), fs::Permissions::from_mode(0o755))?;
        for (path, content) in &assets {
            let target = temporary.join(path);
            fs::create_dir_all(target.parent().unwrap())?;
            fs::write(target, content)?;
        }
        match fs::rename(&temporary, &root) {
            Ok(()) => Ok(()),
            Err(_) if root.is_dir() => Ok(()),
            Err(e) => Err(e),
        }
    })();
    let _ = fs::remove_dir_all(&temporary);
    result.map_err(|e| e.to_string())?;
    validate()?;
    Ok(root)
}
fn hook_command(root: &Path, host: &str) -> String {
    format!(
        "{} agent hook {host}",
        quote(&root.join("coflux").to_string_lossy())
    )
}
fn claude_hooks(root: &Path) -> Value {
    let mut hooks = serde_json::Map::new();
    for event in CLAUDE_EVENTS.iter().copied() {
        hooks.insert(event.to_string(), json!([{"hooks":[{"type":"command","command":hook_command(root,"claude"),"timeout":8}]}]));
    }
    json!({"hooks":hooks})
}
fn codex_args(root: &Path) -> Vec<String> {
    CODEX_EVENTS
        .iter()
        .flat_map(|event| {
            [
                "-c".to_string(),
                format!(
                    "hooks.{event}=[{{hooks=[{{type=\"command\",command={},timeout={}}}]}}]",
                    serde_json::to_string(&hook_command(root, "codex")).unwrap(),
                    if *event == "SessionEnd" { 3 } else { 8 }
                ),
            ]
        })
        .collect()
}
/// The stub plugin's files. agy parses `plugin.json` and `hooks.json` and may reject unknown
/// keys, so they carry nothing beyond what agy reads; ownership lives in the marker file.
fn agy_plugin_files() -> [(&'static str, String); 3] {
    let handlers = json!([{"type":"command","command":AGY_HOOK_COMMAND,"timeout":8}]);
    [
        ("plugin.json", json!({"name":"coflux"}).to_string()),
        (
            "hooks.json",
            json!({"coflux-session":{"SessionStart":handlers,"PreInvocation":handlers}})
                .to_string(),
        ),
        (
            AGY_PLUGIN_MARKER,
            "Managed by Coflux (`coflux agent run agy`). Its hook stays silent outside Coflux; delete this directory to remove it.\n".to_string(),
        ),
    ]
}
/// Ensure `~/.gemini/config/plugins/coflux/` holds exactly the stub. A missing directory is
/// written beside its final name and renamed into place, so agy never sees a half-written stub; a
/// marked directory gets each differing file replaced atomically; anything else at that path (a
/// directory without the marker, a symlink, a file) is not ours and is left untouched.
fn ensure_agy_plugin() -> Result<(), String> {
    let home = std::env::var_os("HOME")
        .filter(|home| !home.is_empty())
        .ok_or("HOME is not set")?;
    let dir = PathBuf::from(home).join(AGY_PLUGIN_DIR);
    let files = agy_plugin_files();
    let ours = |dir: &Path| {
        fs::symlink_metadata(dir).is_ok_and(|meta| meta.file_type().is_dir())
            && fs::symlink_metadata(dir.join(AGY_PLUGIN_MARKER))
                .is_ok_and(|meta| meta.file_type().is_file())
    };
    match fs::symlink_metadata(&dir) {
        Ok(_) if ours(&dir) => {
            for (name, content) in &files {
                let path = dir.join(name);
                if fs::read_to_string(&path).ok().as_ref() != Some(content) {
                    atomic_write(&path, content).map_err(|e| e.to_string())?;
                }
            }
            Ok(())
        }
        Ok(_) => Err(format!("{} is not managed by Coflux", dir.display())),
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            let parent = dir.parent().ok_or("no plugin directory")?;
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
            let temporary = parent.join(format!(".coflux-{}-{}", std::process::id(), now()));
            let result = (|| -> io::Result<()> {
                fs::create_dir(&temporary)?;
                for (name, content) in &files {
                    fs::write(temporary.join(name), content)?;
                }
                fs::rename(&temporary, &dir)
            })();
            let _ = fs::remove_dir_all(&temporary);
            match result {
                Ok(()) => Ok(()),
                // Another launcher won the race and wrote the same stub.
                Err(_) if ours(&dir) => Ok(()),
                Err(error) => Err(error.to_string()),
            }
        }
        Err(error) => Err(error.to_string()),
    }
}
/// One entry of fx's `hooks.json`: a matcher group holding a single command.
struct FxHook {
    event: &'static str,
    matcher: Option<&'static str>,
    id: &'static str,
    timeout: u64,
}
impl FxHook {
    fn text(&self) -> String {
        let matcher = self
            .matcher
            .map(|matcher| format!("\"matcher\":{},", json!(matcher)))
            .unwrap_or_default();
        format!(
            r#"{{{matcher}"hooks":[{{"id":{},"type":"command","command":{},"timeout":{}}}]}}"#,
            json!(self.id),
            json!(FX_HOOK_COMMAND),
            self.timeout
        )
    }
    fn value(&self) -> Value {
        serde_json::from_str(&self.text()).unwrap_or_default()
    }
    /// The entry as the only one of its event, laid out for a two-space `hooks` object.
    fn member(&self) -> String {
        format!("{}: [\n      {}\n    ]", json!(self.event), self.text())
    }
}
/// fx's profile directory, if there is one. Another common program named `fx`, a JSON viewer, has
/// none: without a profile the program about to start is not the agent.
fn fx_profile() -> Option<PathBuf> {
    let set = |key: &str| std::env::var_os(key).filter(|value| !value.is_empty());
    set("FX_HOME")
        .map(PathBuf::from)
        .or_else(|| set("HOME").map(|home| PathBuf::from(home).join(".fx")))
        .filter(|dir| dir.is_dir())
}
/// Ensure `<profile>/hooks.json` holds the four entries; `true` when this call wrote the file. The
/// file is the user's: whatever is not understood in full is left untouched and reported.
fn ensure_fx_hooks(profile: &Path) -> Result<bool, String> {
    let settings = fs::read(profile.join("settings.json"))
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .unwrap_or_default();
    if settings["experimental"]["hooks"] != true {
        return Err(
            "fx's hooks are off; `fx config set experimental.hooks true` turns them on".into(),
        );
    }
    let path = profile.join("hooks.json");
    let refuse = |reason: &str| format!("{} {reason}", path.display());
    // Read through a symlink: one whose target already holds the entries needs no write.
    let text = match fs::metadata(&path) {
        Ok(meta) if meta.is_file() => Some(
            fs::read_to_string(&path)
                .map_err(|error| refuse(&format!("cannot be read: {error}")))?,
        ),
        Ok(_) => return Err(refuse("is not a regular file")),
        Err(error) if error.kind() == io::ErrorKind::NotFound => None,
        Err(error) => return Err(refuse(&format!("cannot be read: {error}"))),
    };
    let Some(merged) = merge_fx_hooks(text.as_deref()).map_err(|reason| refuse(&reason))? else {
        return Ok(false);
    };
    // A rename would replace a symlink with a file of its own, so only a regular file is written.
    let mode = match (fs::symlink_metadata(&path), &text) {
        (Ok(meta), Some(_)) if meta.file_type().is_file() => meta.permissions().mode() & 0o7777,
        (Err(error), None) if error.kind() == io::ErrorKind::NotFound => 0o600,
        _ => {
            return Err(refuse(
                "is a symlink or not a regular file; Coflux does not edit it",
            ))
        }
    };
    replace_file(&path, &merged, mode)
        .map_err(|error| refuse(&format!("cannot be written: {error}")))?;
    Ok(true)
}
/// [`atomic_write`] for a file that is not Coflux's own: it gets exactly `mode`, and its content is
/// never readable by others on the way.
fn replace_file(path: &Path, content: &str, mode: u32) -> io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let temporary = path.with_extension(format!("{}.{}.tmp", std::process::id(), now()));
    let result = (|| -> io::Result<()> {
        let mut file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&temporary)?;
        file.write_all(content.as_bytes())?;
        file.set_permissions(fs::Permissions::from_mode(mode))?;
        file.sync_all()?;
        fs::rename(&temporary, path)
    })();
    let _ = fs::remove_file(&temporary);
    result
}
/// The text `hooks.json` must have, given the text it has (`None` when there is no file), or `None`
/// when the four entries are already there. The edit is made on the text itself, because parsing and
/// printing the file would reorder its keys: everything but the four entries keeps its exact bytes.
/// The same change made on the parsed value then checks the result.
fn merge_fx_hooks(text: Option<&str>) -> Result<Option<String>, String> {
    const UNEDITABLE: &str = "has a layout Coflux does not edit";
    let all = format!(
        "{{\n    {}\n  }}",
        FX_HOOKS
            .iter()
            .map(FxHook::member)
            .collect::<Vec<_>>()
            .join(",\n    ")
    );
    let Some(text) = text else {
        return Ok(Some(format!("{{\n  \"hooks\": {all}\n}}\n")));
    };
    let mut expected: Value = serde_json::from_str(text).map_err(|_| "is not valid JSON")?;
    if !expected.is_object() {
        return Err("does not hold a JSON object".into());
    }
    if FX_HOOKS.iter().all(|hook| {
        expected["hooks"][hook.event]
            .as_array()
            .is_some_and(|entries| entries.contains(&hook.value()))
    }) {
        return Ok(None);
    }
    let mut merged = text.to_string();
    let root = json_space(text, 0).ok_or(UNEDITABLE)?;
    if expected.get("hooks").is_none() {
        merged = json_append(&merged, root, &format!("\"hooks\": {all}")).ok_or(UNEDITABLE)?;
        expected["hooks"] = serde_json::from_str(&all).unwrap_or_default();
    } else if !expected["hooks"]
        .as_object()
        .is_some_and(|events| events.values().all(Value::is_array))
    {
        return Err("has a `hooks` that is not an object of lists".into());
    } else {
        // Each step locates its place anew in the text the previous one produced.
        for hook in &FX_HOOKS {
            let places = fx_hook_places(&expected, hook.id);
            let events = json_member(&merged, root, "hooks").ok_or(UNEDITABLE)?;
            let list = json_member(&merged, events, hook.event);
            match places.as_slice() {
                [] => {
                    let current = &mut expected["hooks"][hook.event];
                    if let Some(entries) = current.as_array_mut() {
                        entries.push(hook.value());
                        let list = list.ok_or(UNEDITABLE)?;
                        merged = json_append(&merged, list, &hook.text()).ok_or(UNEDITABLE)?;
                    } else {
                        *current = json!([hook.value()]);
                        merged = json_append(&merged, events, &hook.member()).ok_or(UNEDITABLE)?;
                    }
                }
                [(event, index)] if event == hook.event => {
                    let entry = &mut expected["hooks"][hook.event][*index];
                    if *entry == hook.value() {
                        continue;
                    }
                    // Replacing a group that also holds the user's own command would delete it.
                    if entry["hooks"].as_array().is_none_or(|all| all.len() != 1) {
                        return Err(format!(
                            "has the hook `{}` in one group with other hooks",
                            hook.id
                        ));
                    }
                    *entry = hook.value();
                    let list = list.ok_or(UNEDITABLE)?;
                    let children = json_children(&merged, list).ok_or(UNEDITABLE)?;
                    let old = children.get(*index).ok_or(UNEDITABLE)?;
                    merged.replace_range(old.value..old.end, &hook.text());
                }
                _ => {
                    return Err(format!(
                        "has the hook id `{}` more than once or under another event",
                        hook.id
                    ))
                }
            }
        }
    }
    if serde_json::from_str::<Value>(&merged).ok().as_ref() != Some(&expected) {
        return Err(UNEDITABLE.into());
    }
    Ok(Some(merged))
}
/// Every entry of a parsed `hooks.json` that holds a hook with this id: its event and its index.
fn fx_hook_places(file: &Value, id: &str) -> Vec<(String, usize)> {
    let mut places = Vec::new();
    for (event, entries) in file["hooks"].as_object().into_iter().flatten() {
        for (index, entry) in entries.as_array().into_iter().flatten().enumerate() {
            let hooks = entry["hooks"].as_array();
            if hooks.is_some_and(|hooks| hooks.iter().any(|hook| hook["id"] == id)) {
                places.push((event.clone(), index));
            }
        }
    }
    places
}
/// One child of a JSON object or array, as offsets into the text: `after` is just past the bracket
/// or comma before it, `start` its first byte (an object member's key), `value` its value's first
/// byte and `end` just past its value.
struct JsonChild {
    key: Option<String>,
    after: usize,
    start: usize,
    value: usize,
    end: usize,
}
/// The children of the object or array that opens at `open`, in text already known to be JSON.
fn json_children(text: &str, open: usize) -> Option<Vec<JsonChild>> {
    let object = text.get(open..)?.starts_with('{');
    let mut children = Vec::new();
    let mut after = open + 1;
    loop {
        let start = json_space(text, after)?;
        // JSON has no trailing comma, so only an empty container closes here.
        if text.get(start..)?.starts_with(['}', ']']) {
            return Some(children);
        }
        let (key, value) = if object {
            let end = json_end(text, start)?;
            let key = serde_json::from_str::<String>(text.get(start..end)?).ok()?;
            let colon = json_space(text, end)?;
            (Some(key), json_space(text, colon + 1)?)
        } else {
            (None, start)
        };
        let end = json_end(text, value)?;
        children.push(JsonChild {
            key,
            after,
            start,
            value,
            end,
        });
        let next = json_space(text, end)?;
        if !text.get(next..)?.starts_with(',') {
            return Some(children);
        }
        after = next + 1;
    }
}
/// Where the value of `key` begins in the object at `object`; `None` when absent or repeated.
fn json_member(text: &str, object: usize, key: &str) -> Option<usize> {
    let mut members = json_children(text, object)?
        .into_iter()
        .filter(|child| child.key.as_deref() == Some(key));
    match (members.next(), members.next()) {
        (Some(member), None) => Some(member.value),
        _ => None,
    }
}
/// `text` with `item` added at the end of the object or array at `open`, spaced like the child
/// before it.
fn json_append(text: &str, open: usize, item: &str) -> Option<String> {
    let children = json_children(text, open)?;
    let (at, lead) = match children.last() {
        Some(last) => (
            last.end,
            format!(",{}", text.get(last.after..last.start)?),
        ),
        None => (open + 1, String::new()),
    };
    Some(format!("{}{lead}{item}{}", text.get(..at)?, text.get(at..)?))
}
/// The first offset at or after `at` that is not JSON whitespace.
fn json_space(text: &str, at: usize) -> Option<usize> {
    let rest = text.get(at..)?;
    Some(at + rest.len() - rest.trim_start_matches([' ', '\t', '\n', '\r']).len())
}
/// The offset just past the JSON value that begins at `at`.
fn json_end(text: &str, at: usize) -> Option<usize> {
    let mut values = serde_json::Deserializer::from_str(text.get(at..)?).into_iter::<Value>();
    values.next()?.ok()?;
    Some(at + values.byte_offset())
}
fn local(action: &str, path: Option<&str>) -> Result<Value, String> {
    local_at(action, path, &crate::gateway::caller_cwd())
}
fn local_at(action: &str, path: Option<&str>, cwd: &str) -> Result<Value, String> {
    local_within(action, path, cwd, Duration::from_millis(1800))
}
/// [`local_at`] with the caller's own time budget for the whole exchange.
fn local_within(
    action: &str,
    path: Option<&str>,
    cwd: &str,
    timeout: Duration,
) -> Result<Value, String> {
    // Identity is the transport's business (`gateway::local_post`): the kernel's on the agent
    // socket, pid/ppid added only on the TCP fallback.
    let mut body = serde_json::Map::new();
    body.insert("action".into(), Value::from(action));
    body.insert("cwd".into(), Value::from(cwd));
    if let Some(path) = path {
        body.insert("path".into(), Value::from(path));
    }
    let response = crate::gateway::local_post("/agent", body, timeout)
        .map_err(|error| error.message())?;
    let value: Value = serde_json::from_slice(&response.body).map_err(|e| e.to_string())?;
    if !response.ok() || value["ok"] != true {
        return Err(string(&value, "error"));
    }
    if action.starts_with("workspace.")
        && action != "workspace.forget"
        && value["workspaceId"].as_str().is_none_or(str::is_empty)
    {
        return Err("This device's Coflux sent an incompatible workspace response.\nUpdate Coflux on this device, then try again.".into());
    }
    Ok(value)
}
fn status_root() -> PathBuf {
    // Hash environment coordinates instead of accepting them as filesystem paths.
    home().join("agent-runs").join(format!(
        "{:x}",
        Sha256::digest(env("COFLUX_SESSION_ID").as_bytes())
    ))
}
fn status_file() -> Option<PathBuf> {
    let run = env("COFLUX_AGENT_RUN");
    if !run.is_empty() && run.bytes().all(|c| c.is_ascii_digit() || c == b'-') {
        Some(status_root().join(format!("{run}.json")))
    } else {
        None
    }
}
fn record(state: &str, host: &str) {
    let Some(path) = status_file() else {
        return;
    };
    if private_dir(&status_root()).is_err() {
        return;
    }
    let mut previous = fs::read(&path)
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .unwrap_or(json!({}));
    previous["pid"] = json!(previous["pid"]
        .as_u64()
        .unwrap_or(std::process::id() as u64));
    previous["agent"] = json!(host);
    previous["state"] = json!(state);
    previous["integration"] = json!(env("COFLUX_AGENT_BUNDLE"));
    previous["updatedAt"] = json!(now().to_string());
    let _ = atomic_json(&path, &previous);
}
/// The handle block of `<coflux-session>`: one `coflux:<kind>:<short>` line per coordinate,
/// labelled by kind, printed **after** the id lines and never replacing them.
///
/// The plugin's shell hook (`integrations/claude-plugin/scripts/session-context.sh`) is the other
/// emitter of this block and prints these lines identically, line for line — an agent must see the
/// same coordinates whichever way its terminal was started. A coordinate that is empty (a directory
/// workspace has no project) contributes no line rather than a truncated handle; when every
/// coordinate is empty the whole block, closing sentence included, disappears.
fn handle_lines(device: &str, project: &str, workspace: &str, terminal: &str) -> String {
    let mut lines = Vec::new();
    for (label, kind, id) in [
        ("Device", handle::HandleKind::Device, device),
        ("Project", handle::HandleKind::Project, project),
        ("Workspace", handle::HandleKind::Workspace, workspace),
        ("Terminal", handle::HandleKind::Terminal, terminal),
    ] {
        let text = handle::of(kind, id);
        if !text.is_empty() {
            lines.push(format!("{label} handle: {text}"));
        }
    }
    if lines.is_empty() {
        return String::new();
    }
    lines.push("Handles are interchangeable with the ids above in every coflux command.".into());
    format!("\n{}", lines.join("\n"))
}

/// The full `<coflux-session>` block. Besides the coordinates it always carries the secret
/// reminder with the absolute path of the `coflux-secret` skill: a Codex session started with a
/// profile registers no extra skill roots and reaches skills only through these file paths.
#[allow(clippy::too_many_arguments)]
fn session_context(
    root: &Path,
    device: &str,
    project: &str,
    workspace: &str,
    terminal: &str,
    session: &str,
    handles: &str,
    selection: &str,
) -> String {
    format!(
        "<coflux-session>\nYou are in a Coflux terminal. The user can watch and take over.\nDevice: {device}\nProject: {project}\nWorkspace: {workspace}\nTerminal: {terminal}\nSession: {session}{handles}\nUse `coflux` for local terminal/progress/notify/ports operations and account operations across devices. Query `coflux workspace` after changing directories; these coordinates are a snapshot.{selection}\nWhen you need a sensitive value from the user (API key, token, password, private key), use `coflux secret` (read {secret_skill}); never ask them to paste it into the chat.\nIntegration: {integration}\nRead {skill} for the Coflux skill; it links the reference files installed beside it.\n</coflux-session>",
        secret_skill = root.join("skills/coflux-secret/SKILL.md").display(),
        integration = root.file_name().unwrap_or_default().to_string_lossy(),
        skill = root.join("skills/coflux/SKILL.md").display(),
    )
}

fn emit_context(root: &Path, workspace: &Value, host: &str, event: &str) {
    let context = context_block(root, workspace);
    if event == "SessionStart" {
        println!("{context}");
    } else if ["claude", "codex", "fx"].contains(&host) {
        println!(
            "{}",
            json!({"hookSpecificOutput":{"hookEventName":event,"additionalContext":context}})
        );
    }
}
/// Record the workspace on the run's status file and build the `<coflux-session>` block for it.
fn context_block(root: &Path, workspace: &Value) -> String {
    let workspace_id = workspace["workspaceId"].as_str().unwrap_or_default();
    if let Some(path) = status_file() {
        if let Ok(bytes) = fs::read(&path) {
            if let Ok(mut status) = serde_json::from_slice::<Value>(&bytes) {
                status["workspaceId"] = Value::from(workspace_id);
                status["workspacePath"] = workspace["path"].clone();
                let _ = atomic_json(&path, &status);
            }
        }
    }
    let selection = if workspace["explicitSelection"] == true {
        format!(
            "\nSelected working directory: {}\n{}",
            json!(workspace["path"]),
            workspace::DIRECTORY_INSTRUCTION
        )
    } else {
        String::new()
    };
    let handles = handle_lines(
        &env("COFLUX_DEVICE_ID"),
        &env("COFLUX_PROJECT_ID"),
        workspace_id,
        &env("COFLUX_TASK_ID"),
    );
    session_context(
        root,
        &env("COFLUX_DEVICE_ID"),
        &env("COFLUX_PROJECT_ID"),
        workspace_id,
        &env("COFLUX_TASK_ID"),
        &env("COFLUX_SESSION_ID"),
        &handles,
        &selection,
    )
}
/// The bundle this hook runs from: hooks always run `<bundle>/coflux`.
fn bundle_root() -> PathBuf {
    std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(Path::to_owned))
        .unwrap_or_default()
}
/// The session-start answer of every host: the block for the located workspace, or the one-line
/// unavailable block. `declared` is the directory each request declares as its own `cwd`: the
/// hook's for Claude, Codex and fx, which run hooks in the session's directory, and the payload's
/// for agy, which runs them in the plugin directory.
fn start_context(root: &Path, host: &str, cwd: &str, declared: &str) -> String {
    let located = local_at("workspace.locate", Some(cwd), declared)
        .or_else(|_| local_at("workspace.current", None, declared));
    match located {
        Ok(workspace) => {
            record("ready", host);
            context_block(root, &workspace)
        }
        Err(_) => {
            record("unavailable", host);
            UNAVAILABLE_CONTEXT.to_string()
        }
    }
}
/// The prompt-time answer of every host: the block again only when the run was not ready yet or
/// the current workspace changed since it was last given. `declared` as for [`start_context`].
fn prompt_context(root: &Path, host: &str, declared: &str) -> Option<String> {
    let previous = status_file()
        .and_then(|path| fs::read(path).ok())
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .unwrap_or(json!({}));
    let ready = previous["state"] == "ready";
    match local_at("workspace.current", None, declared) {
        Ok(workspace) => {
            let context = (!ready || workspace["workspaceId"] != previous["workspaceId"])
                .then(|| context_block(root, &workspace));
            record("ready", host);
            context
        }
        Err(_) => {
            record("unavailable", host);
            None
        }
    }
}
/// agy discards a hook result unless stdout is one JSON object of keys it knows: the block goes
/// in as a system message step, and nothing to say is `{}`.
fn agy_output(context: Option<String>) -> Value {
    match context {
        Some(text) => json!({"injectSteps":[{"systemMessage":{"systemMessage":text}}]}),
        None => json!({}),
    }
}
/// The agy hook (`SessionStart`, `PreInvocation`): what to inject, if anything. The payload is
/// camelCase and omits zero-valued fields, so an absent `invocationNum` is the turn's first call.
fn agy_hook() -> Option<String> {
    if env("COFLUX_SESSION_ID").is_empty() {
        return None;
    }
    let payload = crate::commands::read_stdin_json()?;
    let event = string(&payload, "hookEventName");
    let first_call =
        payload["invocationNum"].is_null() || payload["invocationNum"].as_u64() == Some(0);
    // `PreInvocation` runs before every model call of a turn: only the first one may cost a status
    // read or a local API call.
    if !(event == "SessionStart" || (event == "PreInvocation" && first_call)) {
        return None;
    }
    if !descends_from_run("agy") {
        return None;
    }
    // agy runs hooks in the plugin directory, so this process's own directory says nothing about
    // the session: every request declares the payload's `cwd`, and without one nothing is guessed.
    let cwd = string(&payload, "cwd");
    if cwd.is_empty() {
        return (event == "SessionStart").then(|| {
            record("unavailable", "agy");
            UNAVAILABLE_CONTEXT.to_string()
        });
    }
    let root = bundle_root();
    if event == "SessionStart" {
        Some(start_context(&root, "agy", &cwd, &cwd))
    } else {
        prompt_context(&root, "agy", &cwd)
    }
}
/// The hooks of agy and fx are global, so any agy or fx on the device — one started outside Coflux,
/// or a nested one in the same terminal that inherited this run's variables, or those of a managed
/// Claude or Codex around it — runs the hook with the same environment. Only a hook of the host this
/// run launched may speak or touch the run's status: the status file names that host, and the hook
/// descends from the process its launcher exec'd into (the `pid` it recorded). For fx that process
/// must be the direct parent: fx starts its hooks itself, while an `fx ask` run by the managed fx's
/// own shell is a descendant too. Anything unreadable counts as no.
fn descends_from_run(host: &str) -> bool {
    let Some(run) = status_file()
        .and_then(|path| fs::read(path).ok())
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .filter(|status| status["agent"] == host)
        .and_then(|status| status["pid"].as_u64())
        .and_then(|pid| u32::try_from(pid).ok())
        .filter(|pid| *pid > 1)
    else {
        return false;
    };
    let mut current = std::process::id();
    if host == "fx" {
        return parent_pid(current) == Some(run);
    }
    for _ in 0..AGY_ANCESTRY_DEPTH {
        match parent_pid(current) {
            Some(parent) if parent == run => return true,
            Some(parent) if parent > 1 => current = parent,
            _ => return false,
        }
    }
    false
}
#[cfg(target_os = "macos")]
fn parent_pid(pid: u32) -> Option<u32> {
    // SAFETY: `proc_bsdinfo` is plain integers and byte arrays; all zeroes is a valid value.
    let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as libc::c_int;
    // SAFETY: the buffer is a properly sized, writable `proc_bsdinfo` for this flavor.
    let written = unsafe {
        libc::proc_pidinfo(
            pid as libc::c_int,
            libc::PROC_PIDTBSDINFO,
            0,
            (&mut info as *mut libc::proc_bsdinfo).cast(),
            size,
        )
    };
    (written == size).then_some(info.pbi_ppid)
}
#[cfg(target_os = "linux")]
fn parent_pid(pid: u32) -> Option<u32> {
    let stat = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    // The command name may hold spaces and parentheses; the fields after its last `)` cannot.
    let mut fields = stat[stat.rfind(')')? + 1..].split_whitespace();
    fields.next()?; // state
    fields.next()?.parse().ok()
}
fn hook(host: &str) {
    // agy needs exactly one JSON line on every path, and none of the other hosts' machinery.
    if host == "agy" {
        println!("{}", agy_output(agy_hook()));
        return;
    }
    if env("COFLUX_SESSION_ID").is_empty() {
        return;
    }
    // A bounded input reader is shared with the ordinary messenger.
    let Some(payload) = crate::commands::read_stdin_json() else {
        return;
    };
    let event = string(&payload, "hook_event_name");
    let root = bundle_root();
    let event = event.as_str();
    // On PreToolUse the guard's deny decision is the only stdout (see `worktree_guard`).
    if host == "claude" || (host == "fx" && event == "PreToolUse") {
        if let Some(decision) = worktree_guard::deny_decision(&payload) {
            println!("{decision}");
        }
    }
    // fx runs PreToolUse before every shell call, so the guard is all it may cost, whoever asks.
    // The other events count only from the fx this run launched, and not from its subagents, which
    // carry an `agent_id`.
    if host == "fx"
        && (!["SessionStart", "UserPromptSubmit", "SessionEnd"].contains(&event)
            || !string(&payload, "agent_id").is_empty()
            || !descends_from_run("fx"))
    {
        return;
    }
    if ["codex", "fx"].contains(&host) && workspace::hook(&root, &payload, host) {
        // Explicit selections are independent of the host's original cwd.
    } else if event == "SessionStart" {
        // Both the full and the unavailable block go out raw on `SessionStart`.
        println!(
            "{}",
            start_context(
                &root,
                host,
                &string(&payload, "cwd"),
                &crate::gateway::caller_cwd()
            )
        );
    } else if event == "UserPromptSubmit" {
        if let Some(context) = prompt_context(&root, host, &crate::gateway::caller_cwd()) {
            println!(
                "{}",
                json!({"hookSpecificOutput":{"hookEventName":event,"additionalContext":context}})
            );
        }
    } else if event == "PostToolUse"
        && ["EnterWorktree", "ExitWorktree"].contains(&string(&payload, "tool_name").as_str())
    {
        if let Ok(workspace) = local("workspace.locate", Some(&string(&payload, "cwd"))) {
            emit_context(&root, &workspace, host, event);
        }
    } else if event == "WorktreeRemove" {
        let path = string(&payload, "worktree_path");
        if !path.is_empty() {
            let _ = local("workspace.forget", Some(&path));
        }
    } else if event == "SessionEnd" {
        record("ended", host);
    }
    if let Some(body) = crate::commands::build_hook_body(
        host,
        &payload,
        crate::gateway::pid(),
        crate::gateway::ppid(),
    ) {
        let _ = crate::gateway::local_post("/hook", body, Duration::from_millis(1500));
    }
}
fn launch(host: &str, args: &[String]) -> Result<(), String> {
    if !["claude", "codex", "agy", "fx"].contains(&host) {
        return Err("Expected claude, codex, agy or fx".into());
    }
    let mut command = Command::new(host);
    let integrate =
        !env("COFLUX_SESSION_ID").is_empty() && env("COFLUX_AGENT_INTEGRATION") != "off";
    let profile = (host == "fx").then(fx_profile).flatten();
    if integrate && host == "fx" && profile.is_none() {
        // Not the agent (see `fx_profile`): nothing is said, prepared or recorded, and the run of a
        // managed agent around it is not passed on.
        command
            .env_remove("COFLUX_AGENT_RUN")
            .env_remove("COFLUX_AGENT_BUNDLE");
    } else if integrate {
        // agy's stub plugin and fx's hooks come before the run exists: one that cannot be written
        // leaves no `unconfirmed` run behind, exactly like a bundle that cannot be prepared.
        let mut hooks_written = None;
        let prepared = prepare().and_then(|root| {
            if host == "agy" {
                ensure_agy_plugin()?;
            }
            if let Some(profile) = &profile {
                if ensure_fx_hooks(profile)? {
                    hooks_written = Some(profile.join("hooks.json"));
                }
            }
            Ok(root)
        });
        match prepared {
            Ok(root) => {
                let run = format!("{}-{}", std::process::id(), now());
                // These variables belong only to the new agent and its hook descendants.
                std::env::set_var("COFLUX_AGENT_RUN", &run);
                std::env::set_var("COFLUX_AGENT_BUNDLE", &root);
                record("unconfirmed", host);
                command
                    .env("COFLUX_AGENT_RUN", run)
                    .env("COFLUX_AGENT_BUNDLE", &root);
                // Business commands and hooks use the same immutable CLI for this agent.
                let path = std::env::var_os("PATH").unwrap_or_default();
                let mut paths = vec![root.clone()];
                paths.extend(std::env::split_paths(&path));
                command.env(
                    "PATH",
                    std::env::join_paths(paths).map_err(|e| e.to_string())?,
                );
                // agy and fx take no arguments: their hooks come from the stub plugin and from the
                // profile's `hooks.json`.
                if host == "claude" {
                    command.arg("--plugin-dir").arg(&root);
                } else if host == "codex" {
                    command.args(codex_args(&root));
                }
                if let Some(path) = &hooks_written {
                    eprintln!(
                        "Coflux: added its hooks to {}. Run /trust once in fx to approve them; your other fx hooks wait for the same approval.",
                        path.display()
                    );
                } else {
                    eprintln!(
                        "Coflux: integration loaded; waiting for the session hook.{}",
                        match host {
                            "codex" => " Review hooks in Codex when prompted; use /hooks if integration is not ready.",
                            "fx" => " Run /trust in fx if integration is not ready.",
                            _ => "",
                        }
                    );
                }
                if host == "codex" && codex::interactive(args) {
                    let status = codex::launch(&command, &root, args)?;
                    record("ended", host);
                    std::process::exit(status);
                }
            }
            Err(error) => eprintln!("Coflux: integration unavailable ({error}); starting {host}."),
        }
    }
    command.args(args);
    Err(command.exec().to_string())
}
pub fn run(args: &[String]) -> Result<(), String> {
    match args.first().map(String::as_str) {
        Some("codex-bridge") => codex::serve(&args[1..]),
        Some("prepare") => {
            let root = prepare()?;
            println!("{}", json!({"directory":root,"schemaVersion":1}));
            Ok(())
        }
        Some("run") => {
            let host = args.get(1).ok_or("Expected claude, codex, agy or fx")?;
            let mut rest = &args[2..];
            if rest.first().is_some_and(|a| a == "--") {
                rest = &rest[1..];
            }
            launch(host, rest)
        }
        Some("hook") => {
            if let Some(host) = args
                .get(1)
                .filter(|h| ["claude", "codex", "agy", "fx"].contains(&h.as_str()))
            {
                hook(host);
            }
            Ok(())
        }
        Some("status") => {
            let mut runs = Vec::new();
            if let Ok(entries) = fs::read_dir(status_root()) {
                for entry in entries.flatten() {
                    if entry.path().extension().is_some_and(|e| e == "json") {
                        if let Ok(bytes) = fs::read(entry.path()) {
                            if let Ok(mut value) = serde_json::from_slice::<Value>(&bytes) {
                                let pid = value["pid"].as_i64().unwrap_or(0);
                                let alive = pid > 0 && unsafe { libc::kill(pid as i32, 0) } == 0;
                                if !alive {
                                    value["state"] = Value::from("exited");
                                }
                                runs.push(value);
                            }
                        }
                    }
                }
            }
            println!("{}", json!({"runs":runs}));
            Ok(())
        }
        _ => {
            println!("coflux agent run <claude|codex|agy|fx> -- [agent arguments]\ncoflux agent prepare\ncoflux agent status\nSet COFLUX_AGENT_INTEGRATION=off to bypass automatic integration.");
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every `references/<topic>.md` the skill links must be embedded and installed beside it, and
    /// nothing is embedded that the skill no longer links: the two lists are one contract.
    #[test]
    fn every_reference_the_skill_links_is_embedded_and_installed() {
        let mut linked: Vec<String> = SKILL
            .match_indices("](references/")
            .map(|(start, marker)| {
                let rest = &SKILL[start + marker.len()..];
                let end = rest.find(')').expect("unterminated link in SKILL.md");
                format!("skills/coflux/references/{}", &rest[..end])
            })
            .collect();
        linked.sort();
        linked.dedup();
        let mut embedded: Vec<String> = SKILL_REFERENCES
            .iter()
            .map(|(path, _)| path.to_string())
            .collect();
        embedded.sort();
        assert!(!linked.is_empty(), "SKILL.md links no reference files");
        assert_eq!(linked, embedded);
        for (path, content) in SKILL_REFERENCES {
            assert!(!content.trim().is_empty(), "{path} is empty");
            assert!(
                !content.contains("](references/"),
                "{path} links another reference; keep references one level deep from SKILL.md"
            );
        }
        // The secret skill is linked from the coflux skill and installed on its own row.
        assert!(SKILL.contains("](../coflux-secret/SKILL.md)"));
    }

    /// The exact lines the plugin's shell hook must print too
    /// (`integrations/claude-plugin/scripts/session-context.sh`). Both emitters, one format.
    #[test]
    fn session_block_handles_are_labelled_by_kind_and_added_after_the_ids() {
        let lines = handle_lines(
            "b6767697-60b2-4700-a304-1404bf03c675",
            "c66dc1d4-5955-4ba5-b41e-9e37f364eb95",
            "3f2a1b7c-aaaa-bbbb-cccc-ddddeeeeffff",
            "9e21c4d0-1111-2222-3333-444455556666",
        );
        assert_eq!(
            lines,
            "\nDevice handle: coflux:device:b6767697\nProject handle: coflux:project:c66dc1d4\nWorkspace handle: coflux:workspace:3f2a1b7c\nTerminal handle: coflux:terminal:9e21c4d0\nHandles are interchangeable with the ids above in every coflux command."
        );
    }

    #[test]
    fn a_missing_coordinate_contributes_no_line_instead_of_half_a_handle() {
        // A directory workspace has no project: that line goes away, the others stay.
        let lines = handle_lines(
            "b6767697-60b2-4700-a304-1404bf03c675",
            "",
            "3f2a1b7c-aaaa-bbbb-cccc-ddddeeeeffff",
            "",
        );
        assert!(!lines.contains("coflux:project:"), "{lines}");
        assert!(!lines.contains("Terminal handle"), "{lines}");
        assert!(lines.contains("Device handle: coflux:device:b6767697"), "{lines}");
        assert!(lines.contains("Workspace handle: coflux:workspace:3f2a1b7c"), "{lines}");
        assert_eq!(handle_lines("", "", "", ""), "", "一个坐标都没有就整块不印");
    }

    /// agy discards a hook result with any key it does not know, so these are the only two shapes.
    #[test]
    fn agy_output_is_an_empty_object_or_one_system_message_step() {
        assert_eq!(agy_output(None).to_string(), "{}");
        assert_eq!(
            agy_output(Some("<coflux-session>\nx\n</coflux-session>".into())),
            json!({"injectSteps":[{"systemMessage":{"systemMessage":"<coflux-session>\nx\n</coflux-session>"}}]})
        );
    }

    fn merged(text: &str) -> String {
        merge_fx_hooks(Some(text))
            .expect("the file can be edited")
            .expect("the file needs an edit")
    }

    fn ids(file: &Value, event: &str) -> Vec<String> {
        file["hooks"][event]
            .as_array()
            .unwrap()
            .iter()
            .map(|entry| string(&entry["hooks"][0], "id"))
            .collect()
    }

    /// fx approves these by hash: a change here stops every fx hook of every user.
    #[test]
    fn an_absent_fx_hooks_file_gets_exactly_the_four_frozen_entries() {
        let command = r#"if [ -n "$COFLUX_AGENT_BUNDLE" ] && [ -x "$COFLUX_AGENT_BUNDLE/coflux" ]; then exec "$COFLUX_AGENT_BUNDLE/coflux" agent hook fx; fi"#;
        let text = merge_fx_hooks(None).unwrap().unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&text).unwrap(),
            json!({"hooks":{
                "SessionStart":[{"hooks":[{"id":"coflux-session-start","type":"command","command":command,"timeout":8}]}],
                "UserPromptSubmit":[{"hooks":[{"id":"coflux-prompt","type":"command","command":command,"timeout":8}]}],
                "PreToolUse":[{"matcher":"shell","hooks":[{"id":"coflux-worktree-guard","type":"command","command":command,"timeout":8}]}],
                "SessionEnd":[{"hooks":[{"id":"coflux-session-end","type":"command","command":command,"timeout":3}]}],
            }})
        );
        assert_eq!(merge_fx_hooks(Some(&text)), Ok(None));
    }

    #[test]
    fn the_users_fx_hooks_and_unknown_keys_keep_their_bytes_and_order() {
        let text = r#"{
  "version": 1,
  "hooks": {
    "Stop": [
      {"hooks": [{"type": "command", "command": "say \"}],\" done", "id": "z"}]}
    ],
    "SessionStart": [
      { "hooks": [ { "type": "command", "command": "first" } ] },
      { "hooks": [ { "type": "command", "command": "second" } ] }
    ],
    "SessionEnd": []
  },
  "another": {"b": 1.50, "a": [true, null]}
}
"#;
        let result = merged(text);
        // Taking the additions out again gives back the original, byte for byte.
        let [start, prompt, guard, end] = &FX_HOOKS;
        let mut without = result.clone();
        for added in [
            format!(",\n      {}", start.text()),
            format!(",\n    {}", prompt.member()),
            format!(",\n    {}", guard.member()),
            end.text(),
        ] {
            assert_eq!(without.matches(&added).count(), 1, "{added}\n{result}");
            without = without.replacen(&added, "", 1);
        }
        assert_eq!(without, text);
        assert_eq!(merge_fx_hooks(Some(&result)), Ok(None));
    }

    #[test]
    fn an_fx_hooks_file_without_hooks_gains_them_after_its_other_keys() {
        for text in ["{}", "{\n}\n", "{\"z\":1,\"a\":{}}", "{\"hooks\": {}}"] {
            let result = merged(text);
            let file: Value = serde_json::from_str(&result).unwrap();
            for hook in &FX_HOOKS {
                assert_eq!(ids(&file, hook.event), [hook.id], "{result}");
            }
            assert_eq!(merge_fx_hooks(Some(&result)), Ok(None), "{result}");
        }
        assert!(merged("{\"z\":1,\"a\":{}}").starts_with("{\"z\":1,\"a\":{},\"hooks\": {"));
    }

    #[test]
    fn a_changed_fx_entry_is_replaced_where_it_stands() {
        let text = r#"{"hooks":{"UserPromptSubmit":[
            {"hooks":[{"id":"before","type":"command","command":"a"}]},
            {"matcher":"x","hooks":[{"id":"coflux-prompt","type":"command","command":"old","timeout":1}]},
            {"hooks":[{"id":"after","type":"command","command":"b"}]}
        ]}}"#;
        let result = merged(text);
        let file: Value = serde_json::from_str(&result).unwrap();
        assert_eq!(ids(&file, "UserPromptSubmit"), ["before", "coflux-prompt", "after"]);
        assert_eq!(file["hooks"]["UserPromptSubmit"][1], FX_HOOKS[1].value());
        assert_eq!(result.matches("coflux-prompt").count(), 1, "{result}");
        assert_eq!(merge_fx_hooks(Some(&result)), Ok(None));
    }

    #[test]
    fn an_fx_hooks_file_that_is_not_understood_is_refused() {
        for text in [
            "",
            "{",
            "// mine\n{}",
            "[]",
            r#"{"hooks":[]}"#,
            r#"{"hooks":null}"#,
            r#"{"hooks":{"Stop":{}}}"#,
            r#"{"hooks":{},"hooks":{}}"#,
            // Replacing or adding here would delete, move or double someone's hook.
            r#"{"hooks":{"SessionEnd":[{"hooks":[{"id":"coflux-session-end"},{"id":"mine"}]}]}}"#,
            r#"{"hooks":{"Stop":[{"hooks":[{"id":"coflux-session-end"}]}]}}"#,
            r#"{"hooks":{"SessionEnd":[{"hooks":[{"id":"coflux-session-end"}]},{"hooks":[{"id":"coflux-session-end"}]}]}}"#,
        ] {
            assert!(merge_fx_hooks(Some(text)).is_err(), "{text}");
        }
    }

    /// Every block carries the secret reminder and the absolute path of the `coflux-secret`
    /// skill, which is how a Codex profile session (no extra skill roots) can reach it at all.
    #[test]
    fn session_block_reminds_about_coflux_secret_with_its_skill_path() {
        let root = Path::new("/home/u/.coflux/agent-integrations/abc123");
        let block = session_context(root, "d", "p", "w", "t", "s", "", "");
        assert!(block.starts_with("<coflux-session>\n"), "{block}");
        assert!(block.ends_with("\n</coflux-session>"), "{block}");
        assert!(
            block.contains(
                "/home/u/.coflux/agent-integrations/abc123/skills/coflux-secret/SKILL.md"
            ),
            "{block}"
        );
        assert!(
            block.contains("/home/u/.coflux/agent-integrations/abc123/skills/coflux/SKILL.md"),
            "{block}"
        );
        assert!(block.contains("\nIntegration: abc123\n"), "{block}");
        assert!(
            block.contains("Device: d\nProject: p\nWorkspace: w\nTerminal: t\nSession: s\n"),
            "{block}"
        );
    }
}
