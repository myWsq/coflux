# Device integration is resolved at invocation time. For each of claude, codex, agy and fx: with no
# function of that name, define the Coflux wrapper; a self-referencing alias (`alias agy 'agy --x'`)
# is replaced by the wrapper with the alias's arguments placed before the caller's; any other
# user-defined function keeps precedence. The rule runs when this file loads (covering autoloaded
# function files) and once more at the first prompt, after config.fish has run.
#
# Shell-integration marks: the supervisor hands this session's mark secret over in
# COFLUX_TERMINAL_SECRET. Copy it into a plain global and erase the environment variable before
# the user's config runs, so nested shells, ssh and child processes never carry it. The marks are
# OSC 133 with the secret: prompt-start before every prompt, command-start before a command line
# runs, command-end with its exit status right after.
if set -q COFLUX_TERMINAL_SECRET; and test -n "$COFLUX_TERMINAL_SECRET"
    set -g __coflux_mark_secret $COFLUX_TERMINAL_SECRET
    set -e COFLUX_TERMINAL_SECRET
    set -g __coflux_mark_active 0
    function __coflux_mark_prompt --on-event fish_prompt
        printf '\033]133;A;coflux=%s\007' $__coflux_mark_secret
    end
    function __coflux_mark_preexec --on-event fish_preexec
        set -g __coflux_mark_active 1
        printf '\033]133;C;coflux=%s\007' $__coflux_mark_secret
    end
    function __coflux_mark_postexec --on-event fish_postexec
        set -l __coflux_status $status
        if test "$__coflux_mark_active" = 1
            set -g __coflux_mark_active 0
            printf '\033]133;D;%s;coflux=%s\007' $__coflux_status $__coflux_mark_secret
        end
    end
end

# A self-referencing alias is recognised by the function fish's own `alias` (and `alias --save`)
# produces: the header carries at most --wraps and --description, and the whole body is one
# command, `command NAME ARGS $argv`, whose ARGS hold no unquoted separator, pipe, redirection,
# comment or command substitution. ARGS are reused as source text, so their quoting survives.
function __coflux_wrap_agent --argument-names name label
    set -l args ''
    if functions -q $name
        set -l word '(?:[^\s\'"\\\\;|&<>()#]|\\\\.|\'(?:[^\'\\\\]|\\\\.)*\'|"(?:[^"\\\\]|\\\\.)*")+'
        set -l lines (functions --no-details $name)
        test (count $lines) -eq 3; and test "$lines[3]" = end
        and string match -rq '^function '$name'(?: --wraps='$word')*(?: --description '$word')?$' -- $lines[1]
        and set args (string replace -rf '^\s*command '$name'((?:\s+'$word')*)\s+\$argv$' '$1' -- $lines[2])
        or return 0
    end
    set -l source \
        "function $name --description \"Start $label with this device's Coflux integration\"" \
        '    if test -n "$COFLUX_HOME"; and test -x "$COFLUX_HOME/bin/coflux"' \
        '        "$COFLUX_HOME/bin/coflux" agent run '$name' --'$args' $argv'
    if test $name = claude
        set -a source \
            '    else if test -n "$COFLUX_CLAUDE_PLUGIN_DIR"; and test -d "$COFLUX_CLAUDE_PLUGIN_DIR"' \
            '        command claude --plugin-dir "$COFLUX_CLAUDE_PLUGIN_DIR"'$args' $argv'
    end
    set -a source '    else' '        command '$name$args' $argv' '    end' end
    string join \n -- $source | source
end

function __coflux_wrap_agents
    __coflux_wrap_agent claude Claude
    __coflux_wrap_agent codex Codex
    __coflux_wrap_agent agy agy
    __coflux_wrap_agent fx fx
end

__coflux_wrap_agents

# config.fish runs after this file and may define an alias that replaces a wrapper defined above.
# Apply the rule once more before the first prompt is drawn, then remove the helpers.
function __coflux_wrap_agents_after_config --on-event fish_prompt
    functions -e __coflux_wrap_agents_after_config
    __coflux_wrap_agents
    functions -e __coflux_wrap_agents __coflux_wrap_agent
end
