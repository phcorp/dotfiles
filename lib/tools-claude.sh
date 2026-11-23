# Declared Claude Code plugins and their language servers. Source this file;
# functions return statuses. Undeclared plugins are never disabled or removed.
# shellcheck disable=SC2154

_claude_ledger() { printf '%s\n' "$DOTFILES_STATE/claude-npm"; }
_claude_rows() {
    awk -F '\t' 'NR > 1 && NF {print}' "$DOTFILES_SOURCE/lib/claude-plugins.tsv"
}
_claude_enabled_ids() { _claude_rows | awk -F '\t' '$5 == "enabled" {print $1}'; }
# Reject declaration values that could reach a command line unexpectedly.
# Columns: id, marketplace (GitHub owner/repo or ./path in this repository),
# language server command, npm packages, enabled|disabled, minimum major version.
_claude_row_valid() {
    [ $# = 6 ] || return 1
    case $1 in *@*) ;; *) return 1 ;; esac
    case $1 in *[!a-z0-9@-]*|@*|*@|*@*@*) return 1 ;; esac
    case $2 in
        ./*) case $2 in ./|*/|*//*|*/./*|*/.|*/../*|*/..|*[!A-Za-z0-9_./-]*) return 1 ;; esac ;;
        */*/*|/*|*/|*[!A-Za-z0-9_./-]*) return 1 ;;
        */*) ;;
        *) return 1 ;;
    esac
    case $3 in -) ;; ''|*[!a-z0-9_-]*) return 1 ;; esac
    case $4 in -) [ "$3" = - ] || return 1 ;; ''|*[!a-z0-9@/._\ -]*) return 1 ;; *) [ "$3" != - ] || return 1 ;; esac
    case $5 in enabled) ;; disabled) [ "$3" = - ] || return 1 ;; *) return 1 ;; esac
    case $6 in -) ;; ''|*[!0-9]*) return 1 ;; *) [ "$3" != - ] ;; esac
}
# Resolve a declared marketplace source: ./path is relative to this repository.
_claude_source() {
    case $1 in ./*) printf '%s/%s\n' "$DOTFILES_SOURCE" "${1#./}" ;; *) printf '%s\n' "$1" ;; esac
}
# Print the first integer of "<command> --version", or nothing.
_claude_major() {
    "$1" --version 2>/dev/null | sed -n 's/^[^0-9]*\([0-9][0-9]*\).*/\1/p' | sed -n 1p
}
_claude_require() {
    command -v claude >/dev/null 2>&1 || { fail 'Claude Code CLI (claude) is not installed; install it first.'; return 1; }
    command -v python3 >/dev/null 2>&1 || { fail 'python3 is required to read Claude plugin state.'; return 1; }
}
# Print user-scope plugin states ("id<TAB>enabled|disabled") or marketplace names.
_claude_state() (
    case $1 in
        plugins) _claude_json=$(claude plugin list --json) || { fail 'Could not read Claude plugin state.'; return 1; } ;;
        marketplaces) _claude_json=$(claude plugin marketplace list --json) || { fail 'Could not read Claude marketplaces.'; return 1; } ;;
    esac
    printf '%s' "$_claude_json" | python3 -I -c '
import json, sys
for item in json.load(sys.stdin):
    if sys.argv[1] == "marketplaces":
        print(item["name"])
    elif item.get("scope") == "user":
        print("%s\t%s" % (item["id"], "enabled" if item.get("enabled") else "disabled"))
' "$1" || { fail 'Unreadable Claude plugin state.'; return 1; }
)
# Emit planned steps, one per line:
#   marketplace<TAB>name<TAB>source | install<TAB>id | enable<TAB>id | unchanged<TAB>id
#   disable<TAB>id | retired<TAB>id
#   npm<TAB>command<TAB>packages | npm-missing<TAB>command<TAB>packages | present<TAB>command
#   outdated<TAB>command<TAB>found-major<TAB>minimum-major
_claude_plan() (
    _claude_require || return
    _claude_markets=$(_claude_state marketplaces) || return
    _claude_plugins=$(_claude_state plugins) || return
    _claude_tab=$(printf '\t')
    _claude_rows | while IFS=$_claude_tab read -r _claude_id _claude_repo _claude_cmd _claude_npm _claude_want _claude_min _claude_extra; do
        _claude_row_valid "$_claude_id" "$_claude_repo" "$_claude_cmd" "$_claude_npm" "$_claude_want" "$_claude_min" ${_claude_extra:+"$_claude_extra"} || { fail "Invalid Claude plugin declaration: $_claude_id"; exit 1; }
        _claude_status=$(printf '%s\n' "$_claude_plugins" | awk -F '\t' -v id="$_claude_id" '$1==id {print $2; exit}')
        if [ "$_claude_want" = disabled ]; then
            # Retired plugins are disabled when active, never installed or removed.
            case $_claude_status in enabled) printf 'disable\t%s\n' "$_claude_id" ;; *) printf 'retired\t%s\n' "$_claude_id" ;; esac
            continue
        fi
        _claude_market=${_claude_id#*@}
        if ! printf '%s\n' "$_claude_markets" | grep -Fxq "$_claude_market"; then
            printf 'marketplace\t%s\t%s\n' "$_claude_market" "$(_claude_source "$_claude_repo")"
            _claude_markets=$(printf '%s\n%s' "$_claude_markets" "$_claude_market")
        fi
        case $_claude_status in
            enabled) printf 'unchanged\t%s\n' "$_claude_id" ;;
            disabled) printf 'enable\t%s\n' "$_claude_id" ;;
            *) printf 'install\t%s\n' "$_claude_id" ;;
        esac
        [ "$_claude_cmd" != - ] || continue
        if command -v "$_claude_cmd" >/dev/null 2>&1; then
            if [ "$_claude_min" != - ]; then
                _claude_found=$(_claude_major "$_claude_cmd")
                if [ -z "$_claude_found" ] || [ "$_claude_found" -lt "$_claude_min" ]; then
                    printf 'outdated\t%s\t%s\t%s\n' "$_claude_cmd" "${_claude_found:-unknown}" "$_claude_min"
                    continue
                fi
            fi
            printf 'present\t%s\n' "$_claude_cmd"
        elif command -v npm >/dev/null 2>&1; then printf 'npm\t%s\t%s\n' "$_claude_cmd" "$_claude_npm"
        else printf 'npm-missing\t%s\t%s\n' "$_claude_cmd" "$_claude_npm"; fi
    done
)

claude_plugins_list() (
    printf 'id\tmarketplace\tcommand\tdeclared\tstate\n'
    _claude_plugins=
    if command -v claude >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
        _claude_plugins=$(_claude_state plugins 2>/dev/null) || _claude_plugins=
    fi
    _claude_tab=$(printf '\t')
    _claude_rows | while IFS=$_claude_tab read -r _claude_id _claude_repo _claude_cmd _claude_npm _claude_want _claude_min; do
        _claude_status=$(printf '%s\n' "$_claude_plugins" | awk -F '\t' -v id="$_claude_id" '$1==id {print $2; exit}')
        if [ -z "$_claude_plugins" ]; then _claude_status=unknown; fi
        printf '%s\t%s\t%s\t%s\t%s\n' "$_claude_id" "$_claude_repo" "$_claude_cmd" "$_claude_want" "${_claude_status:-missing}"
    done
)

# Read-only: format the plan for --dry-run.
claude_plugins_preview() (
    case $1 in
        list) claude_plugins_list; return ;;
        install) ;;
        update)
            _claude_require || return
            _claude_enabled_ids | while IFS= read -r _claude_id; do
                printf 'PLAN update Claude plugin %s if installed.\n' "$_claude_id"
            done
            if [ -s "$(_claude_ledger)" ]; then say 'PLAN update npm packages installed by dotfiles for Claude plugins.'; fi
            say 'NEEDS INFO final plugin versions require marketplace metadata at execution.'
            return ;;
        *) fail 'Choose plugins list, install, or update'; return 1 ;;
    esac
    _claude_steps=$(_claude_plan) || return
    _claude_failed=0
    _claude_tab=$(printf '\t')
    printf '%s\n' "$_claude_steps" | {
        while IFS=$_claude_tab read -r _claude_step _claude_a _claude_b _claude_c; do
            case $_claude_step in
                marketplace)
                    case $_claude_b in
                        /*) printf 'PLAN add Claude marketplace %s from %s.\n' "$_claude_a" "$_claude_b" ;;
                        *) printf 'PLAN add Claude marketplace %s from GitHub %s.\n' "$_claude_a" "$_claude_b" ;;
                    esac ;;
                disable) printf 'PLAN disable Claude plugin %s (retired; not uninstalled).\n' "$_claude_a" ;;
                retired) printf 'UNCHANGED Claude plugin %s: retired and not active.\n' "$_claude_a" ;;
                outdated) printf 'BLOCKED language server %s: found major version %s, need %s or later; upgrade it first.\n' "$_claude_a" "$_claude_b" "$_claude_c"; _claude_failed=1 ;;
                install) printf 'PLAN install Claude plugin %s (user scope).\n' "$_claude_a" ;;
                enable) printf 'PLAN enable Claude plugin %s.\n' "$_claude_a" ;;
                unchanged) printf 'UNCHANGED Claude plugin %s: installed and enabled.\n' "$_claude_a" ;;
                present) printf 'UNCHANGED language server %s: already available; existing installation preserved.\n' "$_claude_a" ;;
                npm) printf 'PLAN install language server %s via npm (%s).\n' "$_claude_a" "$_claude_b" ;;
                npm-missing) printf 'BLOCKED language server %s: npm is not installed; select the runtimes profile and install node.\n' "$_claude_a"; _claude_failed=1 ;;
            esac
        done
        exit "$_claude_failed"
    }
)

claude_plugins_install() (
    umask 077
    _claude_steps=$(_claude_plan) || return
    _claude_safe || return
    mkdir -p "$DOTFILES_STATE" || return
    _claude_lock=$DOTFILES_STATE/claude-plugins.lock
    if ! mkdir "$_claude_lock" 2>/dev/null; then printf '%s\n' 'Another Claude plugin operation is running; retry later.' >&2; return 1; fi
    trap 'rmdir "$_claude_lock" 2>/dev/null || :' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _claude_failed=0
    _claude_tab=$(printf '\t')
    # Feed steps through a file so failures update this shell, not a pipeline subshell.
    _claude_work=$(mktemp "$DOTFILES_STATE/claude-plan.XXXXXX") || return
    trap 'rm -f "$_claude_work"; rmdir "$_claude_lock" 2>/dev/null || :' EXIT
    printf '%s\n' "$_claude_steps" > "$_claude_work" || return
    while IFS=$_claude_tab read -r _claude_step _claude_a _claude_b _claude_c; do
        case $_claude_step in
            marketplace) claude plugin marketplace add "$_claude_b" || { printf 'Could not add Claude marketplace %s.\n' "$_claude_a" >&2; _claude_failed=1; } ;;
            install) claude plugin install "$_claude_a" --scope user || { printf 'Could not install Claude plugin %s.\n' "$_claude_a" >&2; _claude_failed=1; } ;;
            enable) claude plugin enable "$_claude_a" || { printf 'Could not enable Claude plugin %s.\n' "$_claude_a" >&2; _claude_failed=1; } ;;
            disable) claude plugin disable "$_claude_a" || { printf 'Could not disable Claude plugin %s.\n' "$_claude_a" >&2; _claude_failed=1; } ;;
            unchanged|present|retired) ;;
            outdated) printf 'Cannot use %s: found major version %s, need %s or later; upgrade it first.\n' "$_claude_a" "$_claude_b" "$_claude_c" >&2; _claude_failed=1 ;;
            npm) _claude_npm_install "$_claude_a" "$_claude_b" || _claude_failed=1 ;;
            npm-missing) printf 'Cannot install %s: npm is not installed; select the runtimes profile and install node.\n' "$_claude_a" >&2; _claude_failed=1 ;;
        esac
    done < "$_claude_work"
    [ "$_claude_failed" = 0 ] || return 1
    say 'Claude plugins are installed; restart Claude Code to load changes.'
)

claude_plugins_update() (
    umask 077
    _claude_require || return
    _claude_safe || return
    _claude_plugins=$(_claude_state plugins) || return
    mkdir -p "$DOTFILES_STATE" || return
    _claude_lock=$DOTFILES_STATE/claude-plugins.lock
    if ! mkdir "$_claude_lock" 2>/dev/null; then printf '%s\n' 'Another Claude plugin operation is running; retry later.' >&2; return 1; fi
    trap 'rmdir "$_claude_lock" 2>/dev/null || :' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _claude_failed=0
    claude plugin marketplace update || _claude_failed=1
    for _claude_id in $(_claude_enabled_ids); do
        if printf '%s\n' "$_claude_plugins" | awk -F '\t' -v id="$_claude_id" '$1==id {found=1} END {exit !found}'; then
            claude plugin update "$_claude_id" --scope user || _claude_failed=1
        else
            printf 'Skipping %s: not installed; use plugins install.\n' "$_claude_id"
        fi
    done
    _claude_owned=$(awk -F '\t' '$2=="created-by-dotfiles" {print $1}' "$(_claude_ledger)" 2>/dev/null || :)
    if [ -n "$_claude_owned" ]; then
        if command -v npm >/dev/null 2>&1; then
            # shellcheck disable=SC2086
            npm update -g $_claude_owned || _claude_failed=1
        else
            printf '%s\n' 'Skipping npm language servers: npm is not installed.' >&2; _claude_failed=1
        fi
    fi
    return "$_claude_failed"
)

_claude_safe() {
    _tools_safe_ancestor "$(_claude_ledger)" || return
    for _claude_private in "$(_claude_ledger)" "$DOTFILES_STATE/claude-plugins.lock"; do
        [ ! -L "$_claude_private" ] || { printf '%s\n' 'Refusing symlinked private plugin state.' >&2; return 1; }
    done
}
# Install npm packages; record only packages that were absent before as owned.
_claude_npm_install() {
    _claude_new=
    for _claude_pkg in $2; do
        npm ls -g --depth=0 "$_claude_pkg" >/dev/null 2>&1 || _claude_new="$_claude_new $_claude_pkg"
    done
    # shellcheck disable=SC2086
    npm install -g $2 || { printf 'Could not install %s via npm.\n' "$1" >&2; return 1; }
    if [ -n "$_claude_new" ]; then
        _claude_ledger_path=$(_claude_ledger)
        touch "$_claude_ledger_path" || return
        _claude_ledger_new=$(mktemp "$_claude_ledger_path.XXXXXX") || return
        for _claude_pkg in $_claude_new; do
            awk -F '\t' -v pkg="$_claude_pkg" '$1==pkg {found=1} END {exit !found}' "$_claude_ledger_path" || printf '%s\tcreated-by-dotfiles\n' "$_claude_pkg"
        done | cat "$_claude_ledger_path" - > "$_claude_ledger_new" || { rm -f "$_claude_ledger_new"; return 1; }
        mv "$_claude_ledger_new" "$_claude_ledger_path" || return
    fi
    if ! command -v "$1" >/dev/null 2>&1; then
        hash -r 2>/dev/null || :
        command -v "$1" >/dev/null 2>&1 || { printf 'Installed %s, but its command is not on PATH; check the npm global prefix.\n' "$1" >&2; return 1; }
    fi
}
