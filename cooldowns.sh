#!/usr/bin/env bash
#
# cooldowns.sh -- set and check dependency cooldown configurations
#
# Usage:
#   cooldowns.sh set <tool> <duration>    Set cooldown for a package manager
#   cooldowns.sh check                    Check cooldown status for all tools
#
# Examples:
#   cooldowns.sh set pip 3d         # Uses P3D format if pip >= 26.1, else shell wrapper
#   cooldowns.sh set uv "3 days"
#   cooldowns.sh set npm 7d
#   cooldowns.sh check
#
# Changelog:
#   2026-12-21  Fixed 'set pnpm' failing on pnpm 11 when pnpm's global bin directory is not in PATH
#   2026-11-16  Added nuget support (minPublishAgeHours on the nuget.org source, .NET SDK >= 11.0.100)
#   2026-11-12  Cargo >= 1.100: no longer require cargo-cooldown; detect global-min-publish-age in ~/.cargo/config.toml; warn when cargo's cooldown is "0"
#   2026-09-29  Fixed npm check reporting an unset min-release-age ("null") as configured
#   2026-09-22  Write bun's bunfig to $XDG_CONFIG_HOME/.bunfig.toml when XDG_CONFIG_HOME is set
#   2026-09-14  Switched cargo to CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE (COOLDOWN_MINUTES is deprecated since cargo-cooldown 0.3.1)
#   2026-08-03  Added pdm support (strategy.exclude-newer via pdm config, pdm >= 2.27.0)
#   2026-06-04  Added bundler support (BUNDLE_COOLDOWN export, Bundler >= 4.0.13)
#   2026-06-01  Added poetry support (solver.min-release-age, poetry >= 2.4.0)
#   2026-05-28  Use pnpm config set --global for pnpm to avoid npm unknown-key warnings
#   2026-05-07  Added pip 26.1+ duration format support (e.g. P3D)
#
# Supported tools: pip, uv, poetry, pdm, npm, pnpm, yarn, bun, deno, cargo, bundler, nuget
#
# Where configs are written:
#   pip    Shell wrapper (pip < 26.1) or env var export (pip >= 26.1)
#          in /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
#          - pip 26.1+ uses duration format: PIP_UPLOADED_PRIOR_TO="P3D"
#          - pip < 26.1 uses shell wrapper with absolute timestamps
#   uv     UV_EXCLUDE_NEWER export in /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
#   poetry solver.min-release-age via poetry config (writes to poetry's config.toml)
#   pdm    strategy.exclude-newer via pdm config (writes to pdm's global config.toml)
#   npm    min-release-age in ~/.npmrc
#   pnpm   minimum-release-age via pnpm config set --location=global (writes to pnpm's global config.yaml, or rc on v10)
#   yarn   YARN_NPM_MINIMAL_AGE_GATE export in /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
#   bun    minimumReleaseAge in ~/.bunfig.toml (or $XDG_CONFIG_HOME/.bunfig.toml)
#   deno   Aliases in /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
#   cargo  CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE export in /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
#          (read natively by Cargo >= 1.100, and by cargo-cooldown >= 0.3.1 on older Cargo)
#   bundler BUNDLE_COOLDOWN export in /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
#          (requires Bundler >= 4.0.13)
#   nuget  minPublishAgeHours on the nuget.org source in ~/.nuget/NuGet/NuGet.Config
#          (requires .NET SDK >= 11.0.100)
#
# Profile scripts fall back to the user's rc file (~/.zshrc or ~/.bashrc, based
# on $SHELL) when /etc/profile.d is not writable.
# All paths are user-wide; project-level configs are not modified.
#
# In a Containerfile:
#   COPY cooldowns.sh /usr/local/bin/
#   RUN cooldowns.sh set pip 3d && cooldowns.sh set uv 3d

set -euo pipefail

# All platform-specific knobs live here. Callers (and emitted wrappers) never
# branch at invocation time.
#   SED_INPLACE      array form of `sed -i` for the local platform
#   date_to_epoch    YYYY-MM-DD -> epoch seconds
#   _date_days_ago   emits a `date ...` command string for "N days ago in UTC"
#   copy_mode_from   chmod DEST to SRC's mode (mktemp files are often 0600)
# Detect sed FLAVOR (not OS) -- BSD and GNU sed disagree on -i semantics:
#   BSD sed:  -i SUFFIX     ('' means no backup, requires the empty arg)
#   GNU sed:  -i[SUFFIX]    (no space; passing -i '' treats '' as the script)
# Macs commonly have GNU sed in PATH (brew install gnu-sed), so OSTYPE alone
# is not enough -- ask sed itself.
if sed --version 2>/dev/null | grep -q "GNU sed"; then
    SED_INPLACE=(sed -i)
else
    SED_INPLACE=(sed -i '')
fi

case "$OSTYPE" in
    darwin*|*bsd*)
        date_to_epoch()   { date -j -f '%Y-%m-%d' "$1" +%s 2>/dev/null || echo ""; }
        _date_days_ago()  { echo "date -u -v-${1}d '+%Y-%m-%dT%H:%M:%SZ'"; }
        # macOS chmod has no --reference; %OLp is permission bits (not full st_mode).
        copy_mode_from() { local src="$1" dest="$2"; chmod "$(stat -f %OLp "$src")" "$dest"; }
        ;;
    *)
        date_to_epoch()   { date -d "$1" +%s 2>/dev/null || echo ""; }
        _date_days_ago()  { echo "date -u -d '$1 days ago' '+%Y-%m-%dT%H:%M:%SZ'"; }
        # GNU chmod: clone mode from SRC (see `chmod --help`).
        copy_mode_from() { local src="$1" dest="$2"; chmod --reference="$src" "$dest"; }
        ;;
esac

# ---------------------------------------------------------------------------
# Version detection
# ---------------------------------------------------------------------------

# Get pip version (e.g., "26.1.0" -> "26.1.0")
# Returns empty string if neither pip nor pip3 is on PATH (e.g. Homebrew only ships pip3)
get_pip_version() {
    local pip_cmd=""
    if command -v pip &>/dev/null; then
        pip_cmd=pip
    elif command -v pip3 &>/dev/null; then
        pip_cmd=pip3
    else
        echo ""
        return 1
    fi

    local version
    version=$(command "$pip_cmd" --version 2>/dev/null | awk '{print $2; exit}')
    echo "$version"
}

version_gte() {
    local ver="$1" target="$2"
    local -a v t
    IFS=. read -ra v <<< "$ver"
    IFS=. read -ra t <<< "$target"
    local i
    for i in "${!t[@]}"; do
        [[ "${v[i]:-0}" -gt "${t[i]:-0}" ]] && return 0
        [[ "${v[i]:-0}" -lt "${t[i]:-0}" ]] && return 1
    done
    return 0
}

# Extract the first `key = value` style value from a file. Tolerates an
# optional `export ` prefix, whitespace around `=`, and surrounding quotes.
# Prints the value (no newline stripping beyond trailing WS/comment) and
# returns 0 if found, 1 otherwise. Portable alternative to `grep -oP ... \K`
# (which isn't available on macOS's BSD grep).
extract_kv() {
    local key="$1" file="$2" val
    [[ -f "$file" ]] || return 1
    val=$(awk -v key="$key" '
        {
            sub(/\r$/, "")
            if (match($0, "^[[:space:]]*(export[[:space:]]+)?" key "[[:space:]]*=[[:space:]]*")) {
                val = substr($0, RSTART + RLENGTH)
                sub(/[[:space:]]*(#.*)?$/, "", val)
                if (val ~ /^".*"$/ || val ~ /^'\''.*'\''$/) {
                    val = substr(val, 2, length(val) - 2)
                }
                print val
                exit
            }
        }
    ' "$file")
    [[ -n "$val" ]] && { printf '%s\n' "$val"; return 0; }
    return 1
}

PROFILE_DIR="/etc/profile.d"
PROFILE_SCRIPT="$PROFILE_DIR/cooldowns.sh"

# Pick the user's rc file based on $SHELL (used when /etc/profile.d isn't writable).
user_rc_file() {
    case "$(basename "${SHELL:-}")" in
        zsh)  echo "${ZDOTDIR:-$HOME}/.zshrc" ;;
        bash) echo "$HOME/.bashrc" ;;
        *)    echo "$HOME/.profile" ;;
    esac
}

# All locations where we might have written cooldown config
PROFILE_CANDIDATES=(
    "$PROFILE_DIR/cooldowns.sh"
    "${ZDOTDIR:-$HOME}/.zshrc"
    "$HOME/.bashrc"
    "$HOME/.profile"
)

# Search all candidate profile files for a marker
find_in_profiles() {
    local marker="$1"
    for f in "${PROFILE_CANDIDATES[@]}"; do
        if [[ -f "$f" ]] && grep -q "$marker" "$f" 2>/dev/null; then
            echo "$f"
            return 0
        fi
    done
    return 1
}

# ---------------------------------------------------------------------------
# Duration parsing
# ---------------------------------------------------------------------------

parse_days() {
    local input="$1"
    # Strip quotes, lowercase, trim whitespace
    input=$(echo "$input" | tr -d '"'"'" | tr '[:upper:]' '[:lower:]' | xargs)

    # Match: "3d", "3 days", "3days", "3 day", or just "3"
    if [[ "$input" =~ ^([0-9]+)[[:space:]]*(d|days?)?$ ]]; then
        echo "${BASH_REMATCH[1]}"
    else
        echo "error: can't parse duration '$input' (expected something like '3d' or '3 days')" >&2
        return 1
    fi
}

minutes_to_days() {
    echo $(( $1 / 1440 ))
}

# Format duration for tools that want their own syntax
duration_for_tool() {
    local days="$1"
    local tool="$2"
    case "$tool" in
        uv)       echo "$days days" ;;
        pdm)      echo "${days}d" ;;                     # relative duration
        npm)      echo "$days" ;;                       # days
        pnpm)     echo $(( days * 24 * 60 )) ;;         # minutes
        bun)      echo $(( days * 24 * 60 * 60 )) ;;    # seconds
        deno)     echo "P${days}D" ;;                    # ISO 8601
        yarn)     echo $(( days * 24 * 60 )) ;;          # minutes
        cargo)    echo "$days days" ;;                   # RFC 3923 duration
        bundler)  echo "$days" ;;                         # integer days
        nuget)    echo $(( days * 24 )) ;;               # hours
        *)        echo "$days" ;;
    esac
}

# ---------------------------------------------------------------------------
# Set cooldown
# ---------------------------------------------------------------------------

ensure_profile_dir() {
    if [[ ! -d "$PROFILE_DIR" ]] || [[ ! -w "$PROFILE_DIR" ]]; then
        PROFILE_SCRIPT="$(user_rc_file)"
    fi
}

# Remove any previous cooldown config for a tool from the profile script
clean_previous() {
    local tool="$1"
    local target="$2"
    if [[ -f "$target" ]]; then
        # Remove lines between markers
        "${SED_INPLACE[@]}" "/^# cooldowns:${tool}:start$/,/^# cooldowns:${tool}:end$/d" "$target"
    fi
}

set_pip() {
    local days="$1"
    local pip_version
    pip_version=$(get_pip_version) || pip_version=""

    if [[ -z "$pip_version" ]]; then
        echo "pip: not installed, skipping"
        return
    fi

    ensure_profile_dir

    # Check for existing configs and skip if found (keep existing logic)
    if ! find_in_profiles "cooldowns:pip:start" &>/dev/null; then
        if [[ -n "${PIP_UPLOADED_PRIOR_TO:-}" ]]; then
            echo "pip: PIP_UPLOADED_PRIOR_TO is already set to '$PIP_UPLOADED_PRIOR_TO', skipping"
            return
        fi
        for candidate in \
            "${HOME}/.config/pip/pip.conf" \
            "${HOME}/.pip/pip.conf" \
            "/etc/pip.conf" \
            "${XDG_CONFIG_HOME:-$HOME/.config}/pip/pip.conf"; do
            if [[ -f "$candidate" ]] && grep -q "uploaded-prior-to" "$candidate" 2>/dev/null; then
                echo "pip: uploaded-prior-to is already configured in $candidate, skipping"
                return
            fi
        done
        local existing_file
        if existing_file=$(find_in_profiles "PIP_UPLOADED_PRIOR_TO="); then
            echo "pip: PIP_UPLOADED_PRIOR_TO is already configured in $existing_file, skipping"
            return
        fi
    fi

    clean_previous pip "$PROFILE_SCRIPT"

    # Use duration format for pip >= 26.1
    if [[ -n "$pip_version" ]] && version_gte "$pip_version" "26.1"; then
        cat >> "$PROFILE_SCRIPT" << SHELL
# cooldowns:pip:start
export PIP_UPLOADED_PRIOR_TO="P${days}D"
# cooldowns:pip:end
SHELL
        echo "pip: set PIP_UPLOADED_PRIOR_TO=\"P${days}D\" in $PROFILE_SCRIPT"
    else
        # Use shell wrapper for older pip or when pip is not installed
        local date_cmd pip_for_command
        date_cmd=$(_date_days_ago "$days")
        pip_for_command=pip
        command -v pip &>/dev/null || pip_for_command=pip3

        cat >> "$PROFILE_SCRIPT" << SHELL
# cooldowns:pip:start
${pip_for_command}() {
    local pip_major cutoff
    pip_major=\$(command ${pip_for_command} --version 2>/dev/null | awk '{ split(\$2, a, "."); print a[1]; exit }')
    case "\$1" in
        install|download|wheel)
            if [[ "\${pip_major:-0}" -ge 26 ]]; then
                cutoff=\$($date_cmd)
                command ${pip_for_command} "\$1" --uploaded-prior-to "\$cutoff" "\${@:2}"
            else
                echo "warning: pip \${pip_major:-unknown} does not support --uploaded-prior-to (need >= 26), skipping cooldown" >&2
                command ${pip_for_command} "\$@"
            fi
            ;;
        *)
            command ${pip_for_command} "\$@"
            ;;
    esac
}
# cooldowns:pip:end
SHELL
        echo "pip: installed shell wrapper with ${days}-day cooldown in $PROFILE_SCRIPT"
        echo "  note: pip $pip_version uses absolute timestamps. Upgrade to pip 26.1+ for simpler duration format."
    fi
}

set_uv() {
    local days="$1"
    if ! command -v uv &>/dev/null; then
        echo "uv: not installed, skipping"
        return
    fi
    local duration
    duration=$(duration_for_tool "$days" uv)
    ensure_profile_dir

    if ! find_in_profiles "cooldowns:uv:start" &>/dev/null; then
        if [[ -n "${UV_EXCLUDE_NEWER:-}" ]]; then
            echo "uv: UV_EXCLUDE_NEWER is already set to '$UV_EXCLUDE_NEWER', skipping"
            return
        fi
        local uv_toml="${HOME}/.config/uv/uv.toml"
        if [[ -f "$uv_toml" ]] && grep -q "exclude-newer" "$uv_toml" 2>/dev/null; then
            echo "uv: exclude-newer is already configured in $uv_toml, skipping"
            return
        fi
        local existing_file
        if existing_file=$(find_in_profiles "UV_EXCLUDE_NEWER="); then
            echo "uv: UV_EXCLUDE_NEWER is already configured in $existing_file, skipping"
            return
        fi
    fi

    clean_previous uv "$PROFILE_SCRIPT"

    cat >> "$PROFILE_SCRIPT" << SHELL
# cooldowns:uv:start
export UV_EXCLUDE_NEWER="$duration"
# cooldowns:uv:end
SHELL
    echo "uv: set UV_EXCLUDE_NEWER=\"$duration\" in $PROFILE_SCRIPT"
}

set_poetry() {
    local days="$1"
    if ! command -v poetry &>/dev/null; then
        echo "poetry: not installed, skipping"
        return
    fi

    local poetry_version
    poetry_version=$(poetry --version 2>/dev/null | awk '{ gsub(/[()]/, ""); print $NF }')
    if [[ -n "$poetry_version" ]] && ! version_gte "$poetry_version" "2.4.0"; then
        echo "poetry: solver.min-release-age requires poetry >= 2.4.0 (found $poetry_version), skipping"
        return
    fi

    local existing
    existing=$(poetry config solver.min-release-age 2>/dev/null || true)
    if [[ -n "$existing" && "$existing" != "Not set" && "$existing" != "0" ]]; then
        echo "poetry: solver.min-release-age is already set to '$existing', skipping"
        return
    fi

    if [[ -n "${POETRY_SOLVER_MIN_RELEASE_AGE:-}" ]]; then
        echo "poetry: POETRY_SOLVER_MIN_RELEASE_AGE is already set to '$POETRY_SOLVER_MIN_RELEASE_AGE', skipping"
        return
    fi

    local existing_file
    if existing_file=$(find_in_profiles "POETRY_SOLVER_MIN_RELEASE_AGE="); then
        echo "poetry: POETRY_SOLVER_MIN_RELEASE_AGE is already configured in $existing_file, skipping"
        return
    fi

    poetry config solver.min-release-age "$days"
    echo "poetry: set solver.min-release-age=$days in poetry config"
}

set_pdm() {
    local days="$1"
    if ! command -v pdm &>/dev/null; then
        echo "pdm: not installed, skipping"
        return
    fi

    local pdm_version
    pdm_version=$(pdm --version 2>/dev/null | awk '{ print $NF }')
    if [[ -n "$pdm_version" ]] && ! version_gte "$pdm_version" "2.27.0"; then
        echo "pdm: strategy.exclude-newer requires pdm >= 2.27.0 (found $pdm_version), skipping"
        return
    fi

    local existing
    existing=$(pdm config strategy.exclude-newer 2>/dev/null || true)
    if [[ -n "$existing" && "$existing" != "None" ]]; then
        echo "pdm: strategy.exclude-newer is already set to '$existing', skipping"
        return
    fi

    local duration
    duration=$(duration_for_tool "$days" pdm)
    pdm config strategy.exclude-newer "$duration"
    echo "pdm: set strategy.exclude-newer=$duration in pdm config"
}

set_npmrc_key() {
    local tool="$1" key="$2" days="$3"
    local duration
    duration=$(duration_for_tool "$days" "$tool")
    local npmrc="${HOME}/.npmrc"

    if [[ -f "$npmrc" ]] && grep -q "^${key}=" "$npmrc" 2>/dev/null; then
        local val
        val=$(extract_kv "$key" "$npmrc" || echo "")
        echo "${tool}: ${key}=${val} is already configured in $npmrc, skipping"
        return
    fi

    echo "${key}=$duration" >> "$npmrc"
    echo "${tool}: set ${key}=$duration in $npmrc"
}

set_npm() {
    if command -v npm &>/dev/null; then
        local npm_major
        npm_major=$(npm --version 2>/dev/null | cut -d. -f1)
        if [[ -n "$npm_major" ]] && [[ "$npm_major" -lt 11 ]]; then
            echo "npm: warning: min-release-age requires npm >= 11 (found npm ${npm_major}.x)" >&2
        fi
    fi
    set_npmrc_key npm min-release-age "$1"
}

set_pnpm() {
    local days="$1"
    if ! command -v pnpm &>/dev/null; then
        echo "pnpm: not installed, skipping"
        return
    fi
    local duration
    duration=$(duration_for_tool "$days" pnpm)

    local existing
    existing=$(pnpm config get minimum-release-age 2>/dev/null || true)
    if [[ -n "$existing" && "$existing" != "undefined" ]]; then
        echo "pnpm: minimum-release-age is already set to '$existing', skipping"
        return
    fi

    # Not --global: with it, pnpm 11 fails if its global bin directory is not in PATH
    pnpm config set --location=global minimum-release-age "$duration"
    local globalconfig
    globalconfig=$(pnpm config get globalconfig 2>/dev/null || true)
    [[ -z "$globalconfig" || "$globalconfig" == "undefined" ]] && globalconfig="pnpm global config"
    echo "pnpm: set minimum-release-age=$duration in $globalconfig"
}

set_yarn() {
    local days="$1"
    local minutes
    minutes=$(duration_for_tool "$days" yarn)
    ensure_profile_dir

    if ! find_in_profiles "cooldowns:yarn:start" &>/dev/null; then
        if [[ -n "${YARN_NPM_MINIMAL_AGE_GATE:-}" ]]; then
            echo "yarn: YARN_NPM_MINIMAL_AGE_GATE is already set to '$YARN_NPM_MINIMAL_AGE_GATE', skipping"
            return
        fi
        local existing_file
        if existing_file=$(find_in_profiles "YARN_NPM_MINIMAL_AGE_GATE="); then
            echo "yarn: YARN_NPM_MINIMAL_AGE_GATE is already configured in $existing_file, skipping"
            return
        fi
    fi

    clean_previous yarn "$PROFILE_SCRIPT"

    cat >> "$PROFILE_SCRIPT" << SHELL
# cooldowns:yarn:start
export YARN_NPM_MINIMAL_AGE_GATE="$minutes"
# cooldowns:yarn:end
SHELL
    echo "yarn: set YARN_NPM_MINIMAL_AGE_GATE=$minutes in $PROFILE_SCRIPT"
    echo "  note: yarn usually reads from .yarnrc.yml per-project; add 'npmMinimalAgeGate: $minutes' there too"
}

set_bun() {
    local days="$1"
    local duration
    duration=$(duration_for_tool "$days" bun)
    # Bun reads $XDG_CONFIG_HOME/.bunfig.toml when XDG_CONFIG_HOME is set, with no fallback to $HOME.
    local bunfig="${XDG_CONFIG_HOME:-$HOME}/.bunfig.toml"

    if [[ -f "$bunfig" ]] && grep -q "minimumReleaseAge" "$bunfig" 2>/dev/null; then
        local val
        val=$(extract_kv minimumReleaseAge "$bunfig" || echo "")
        echo "bun: minimumReleaseAge is already configured as $val in $bunfig, skipping"
        return
    fi

    if [[ -f "$bunfig" ]]; then
        if grep -q '^\[install\]' "$bunfig"; then
            # Insert `minimumReleaseAge = ...` right after the [install] header.
            # Use awk for portability: BSD sed's `a` command has different
            # syntax than GNU sed's.
            local tmp
            # mktemp files are often 0600; copy_mode_from matches bunfig mode on $tmp before mv.
            tmp=$(mktemp)
            awk -v line="minimumReleaseAge = $duration" '
                { print }
                /^\[install\][[:space:]]*$/ && !done { print line; done=1 }
            ' "$bunfig" > "$tmp" && copy_mode_from "$bunfig" "$tmp" && mv "$tmp" "$bunfig"
        else
            printf '\n[install]\nminimumReleaseAge = %s\n' "$duration" >> "$bunfig"
        fi
    else
        mkdir -p "$(dirname "$bunfig")"
        printf '[install]\nminimumReleaseAge = %s\n' "$duration" > "$bunfig"
    fi
    echo "bun: set minimumReleaseAge = $duration in $bunfig"
}

set_deno() {
    local days="$1"
    if ! command -v deno &>/dev/null; then
        echo "deno: not installed, skipping"
        return
    fi
    local duration
    duration=$(duration_for_tool "$days" deno)
    ensure_profile_dir
    clean_previous deno "$PROFILE_SCRIPT"

    cat >> "$PROFILE_SCRIPT" << SHELL
# cooldowns:deno:start
alias deno-update='deno update --minimum-dependency-age=$duration'
alias deno-outdated='deno outdated --minimum-dependency-age=$duration'
# cooldowns:deno:end
SHELL
    echo "deno: created aliases deno-update and deno-outdated with ${days}-day cooldown in $PROFILE_SCRIPT"
    echo "  note: deno has no persistent config for this; use 'deno-update' and 'deno-outdated' aliases"
}

# Cargo >= 1.100 reads CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE itself, so the
# cargo-cooldown subcommand is only needed on older toolchains.
cargo_has_native_cooldown() {
    local version
    # "cargo 1.100.0 (abc 2026-11-05)"; strip pre-release suffixes like "-nightly"
    version=$(cargo --version 2>/dev/null | awk '{sub(/-.*/, "", $2); print $2; exit}')
    [[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] && version_gte "$version" "1.100"
}

# Print "<value>\t<file>" for registry.global-min-publish-age in Cargo's user
# config, so check/set can see a cooldown configured there instead of via env.
cargo_config_publish_age() {
    local home="${CARGO_HOME:-$HOME/.cargo}" f val
    # Cargo reads the extensionless legacy file when both exist
    for f in "$home/config" "$home/config.toml"; do
        [[ -f "$f" ]] || continue
        val=$(awk '
            { sub(/\r$/, "") }
            /^[[:space:]]*\[/ { section = $0; sub(/#.*/, "", section); gsub(/[[:space:]]/, "", section); next }
            {
                key = ""
                if (section == "[registry]") key = "global-min-publish-age"
                else if (section == "") key = "registry\\.global-min-publish-age"
                if (key != "" && match($0, "^[[:space:]]*" key "[[:space:]]*=[[:space:]]*")) {
                    val = substr($0, RSTART + RLENGTH)
                    sub(/[[:space:]]*(#.*)?$/, "", val)
                    gsub(/^["'\'']|["'\'']$/, "", val)
                    print val
                    exit
                }
            }
        ' "$f")
        if [[ -n "$val" ]]; then
            printf '%s\t%s\n' "$val" "$f"
            return 0
        fi
    done
    return 1
}

# "0" (with or without a unit) is Cargo's way of turning the cooldown off.
cargo_age_disabled() {
    [[ "$1" =~ ^0+([[:space:]]*[a-z]+)?$ ]]
}

set_cargo() {
    local days="$1"
    if ! command -v cargo &>/dev/null; then
        echo "cargo: not installed, skipping"
        return
    fi
    local value
    value=$(duration_for_tool "$days" cargo)
    ensure_profile_dir

    if ! find_in_profiles "cooldowns:cargo:start" &>/dev/null; then
        local hint=""
        if [[ -n "${CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE:-}" ]]; then
            cargo_age_disabled "$CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE" && hint=" (this disables the cooldown; unset it and re-run)"
            echo "cargo: CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE is already set to '$CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE', skipping$hint"
            return
        fi
        local existing_file
        if existing_file=$(find_in_profiles "CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE="); then
            cargo_age_disabled "$(extract_kv CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE "$existing_file")" \
                && hint=" (it disables the cooldown; remove it and re-run)"
            echo "cargo: CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE is already configured in $existing_file, skipping$hint"
            return
        fi
        # A "0" in Cargo's config is replaced by the env var, which takes precedence
        local cfg
        if cargo_has_native_cooldown && cfg=$(cargo_config_publish_age) \
           && ! cargo_age_disabled "${cfg%%$'\t'*}"; then
            echo "cargo: global-min-publish-age is already set to '${cfg%%$'\t'*}' in ${cfg#*$'\t'}, skipping"
            return
        fi
    fi

    clean_previous cargo "$PROFILE_SCRIPT"

    cat >> "$PROFILE_SCRIPT" << SHELL
# cooldowns:cargo:start
export CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE="$value"
# cooldowns:cargo:end
SHELL
    echo "cargo: set CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE=\"$value\" in $PROFILE_SCRIPT"
    if ! cargo_has_native_cooldown; then
        echo "  note: Cargo < 1.100 has no native cooldown support. You must use 'cargo cooldown <command>' instead of 'cargo <command>'."
        echo "  Install the crate with: cargo install cargo-cooldown (>= 0.3.1)"
    fi
}

set_bundler() {
    local days="$1"
    # Bundler reads BUNDLE_COOLDOWN at runtime; the export is harmless without
    # bundler installed, so (like yarn) we don't gate on `command -v bundle`.
    local value
    value=$(duration_for_tool "$days" bundler)
    ensure_profile_dir

    if ! find_in_profiles "cooldowns:bundler:start" &>/dev/null; then
        if [[ -n "${BUNDLE_COOLDOWN:-}" ]]; then
            echo "bundler: BUNDLE_COOLDOWN is already set to '$BUNDLE_COOLDOWN', skipping"
            return
        fi
        local existing_file
        if existing_file=$(find_in_profiles "BUNDLE_COOLDOWN="); then
            echo "bundler: BUNDLE_COOLDOWN is already configured in $existing_file, skipping"
            return
        fi
    fi

    clean_previous bundler "$PROFILE_SCRIPT"

    cat >> "$PROFILE_SCRIPT" << SHELL
# cooldowns:bundler:start
export BUNDLE_COOLDOWN="$value"
# cooldowns:bundler:end
SHELL
    echo "bundler: set BUNDLE_COOLDOWN=$value in $PROFILE_SCRIPT"
    echo "  note: requires Bundler >= 4.0.13. Per-project you can instead run 'bundle config set cooldown $value' or add 'cooldown: $value' to a Gemfile source."
}

NUGET_ORG_URL="https://api.nuget.org/v3/index.json"

# The user-level config that `dotnet nuget` reads on Linux and macOS.
nuget_user_config() {
    echo "$HOME/.nuget/NuGet/NuGet.Config"
}

# SDK version from / so that a global.json in the current directory can't pin
# an older SDK. A prerelease suffix ("11.0.100-rc.2...") is dropped.
nuget_sdk_version() {
    local version
    version=$(cd / && dotnet --version 2>/dev/null) || return 1
    echo "${version%%-*}"
}

# Print "<key><TAB><minPublishAgeHours>" for the nuget.org package source in the
# given config (age is empty when unset). The source is matched by its key or by
# its URL, ignoring case and a trailing slash; <add> elements outside
# <packageSources> (e.g. <auditSources>) are not sources. NuGet writes each <add>
# on one line.
nuget_org_source() {
    local file="$1"
    [[ -f "$file" ]] || return 1
    awk -v url="$NUGET_ORG_URL" '
        function attr(line, name,    m) {
            if (match(line, name "=\"[^\"]*\"")) {
                m = substr(line, RSTART + length(name) + 2, RLENGTH - length(name) - 3)
                return m
            }
            return ""
        }
        /<packageSources[[:space:]>]/ { in_sources = 1 }
        /<\/packageSources>/ { in_sources = 0 }
        in_sources && /<add[[:space:]]/ {
            key = attr($0, "key")
            value = tolower(attr($0, "value"))
            sub(/\/$/, "", value)
            if (tolower(key) == "nuget.org" || value == url) {
                printf "%s\t%s\n", key, attr($0, "minPublishAgeHours")
                found = 1
                exit
            }
        }
        END { exit !found }
    ' "$file"
}

set_nuget() {
    local days="$1"
    if ! command -v dotnet &>/dev/null; then
        echo "nuget: not installed, skipping"
        return
    fi
    local sdk_version
    sdk_version=$(nuget_sdk_version) || sdk_version=""
    if [[ -z "$sdk_version" ]] || ! version_gte "$sdk_version" "11.0.100"; then
        echo "nuget: minPublishAgeHours requires .NET SDK >= 11.0.100 (found ${sdk_version:-none}), skipping"
        return
    fi

    local hours cfg source key="" age=""
    hours=$(duration_for_tool "$days" nuget)
    cfg=$(nuget_user_config)
    if source=$(nuget_org_source "$cfg"); then
        key="${source%%$'\t'*}"
        age="${source#*$'\t'}"
    fi
    if [[ -n "$age" && "$age" != "0" ]]; then
        echo "nuget: minPublishAgeHours is already set to '$age' on source '$key' in $cfg, skipping"
        return
    fi

    # Run from / so a nuget.config in the current directory isn't consulted.
    # dotnet prints its errors on stdout, so show the output only on failure.
    local out
    if [[ -n "$key" ]]; then
        out=$(cd / && dotnet nuget update source "$key" --min-publish-age-hours "$hours" --configfile "$cfg" 2>&1) \
            || { echo "nuget: failed to update source '$key' in $cfg: $out" >&2; return 1; }
    else
        key="nuget.org"
        mkdir -p "$(dirname "$cfg")"
        [[ -f "$cfg" ]] || printf '<?xml version="1.0" encoding="utf-8"?>\n<configuration>\n</configuration>\n' > "$cfg"
        out=$(cd / && dotnet nuget add source "$NUGET_ORG_URL" -n "$key" --min-publish-age-hours "$hours" --configfile "$cfg" 2>&1) \
            || { echo "nuget: failed to add source '$key' to $cfg: $out" >&2; return 1; }
    fi
    echo "nuget: set minPublishAgeHours=$hours on source '$key' in $cfg"
    echo "  note: applies to 'dotnet package add' and 'dotnet package update'; a project nuget.config that redefines this source, or any other source, needs its own minPublishAgeHours."
}

do_set() {
    if [[ $# -lt 2 ]]; then
        echo "usage: cooldowns.sh set <tool> <duration>" >&2
        echo "tools: pip, uv, poetry, pdm, npm, pnpm, yarn, bun, deno, cargo, bundler, nuget" >&2
        return 1
    fi

    local tool="$1"
    local days
    days=$(parse_days "$2") || return 1

    case "$tool" in
        pip)   set_pip "$days" ;;
        uv)    set_uv "$days" ;;
        poetry) set_poetry "$days" ;;
        pdm)   set_pdm "$days" ;;
        npm)   set_npm "$days" ;;
        pnpm)  set_pnpm "$days" ;;
        yarn)  set_yarn "$days" ;;
        bun)   set_bun "$days" ;;
        deno)  set_deno "$days" ;;
        cargo) set_cargo "$days" ;;
        bundler) set_bundler "$days" ;;
        nuget) set_nuget "$days" ;;
        *)
            echo "error: unknown tool '$tool'" >&2
            echo "supported: pip, uv, poetry, pdm, npm, pnpm, yarn, bun, deno, cargo, bundler, nuget" >&2
            return 1
            ;;
    esac
}

# ---------------------------------------------------------------------------
# Check cooldowns
# ---------------------------------------------------------------------------

STATUS_OK=0
STATUS_WARN=1
STATUS_MISSING=2

check_results=()

record() {
    local tool="$1" status="$2" detail="$3"
    check_results+=("$status|$tool|$detail")
}

check_date_staleness() {
    local tool="$1" label="$2" raw_date="$3"
    local configured_date="${raw_date%%T*}"
    local configured_epoch today_epoch age_days
    configured_epoch=$(date_to_epoch "$configured_date")
    if [[ -z "$configured_epoch" ]]; then
        record "$tool" $STATUS_WARN "$label (can't parse date)"
        return
    fi
    today_epoch=$(date +%s)
    age_days=$(( (today_epoch - configured_epoch) / 86400 ))
    if [[ $age_days -gt 14 ]]; then
        record "$tool" $STATUS_WARN "$label (${age_days} days old, probably stale)"
    else
        record "$tool" $STATUS_OK "$label (${age_days}-day effective cooldown)"
    fi
}

check_pip() {
    local profile_file

    # Check for marked section in profile files (new or old approach)
    if profile_file=$(find_in_profiles "cooldowns:pip:start"); then
        # Determine if it's an env var export (duration format) or shell wrapper
        if grep -q "export PIP_UPLOADED_PRIOR_TO=" "$profile_file" 2>/dev/null; then
            local val sourced=""
            val=$(extract_kv PIP_UPLOADED_PRIOR_TO "$profile_file" || echo "")
            [[ -z "${PIP_UPLOADED_PRIOR_TO:-}" ]] && sourced=" (not yet sourced)"
            if [[ "$val" =~ ^P[0-9]+D$ ]]; then
                local days="${val#P}"; days="${days%D}"
                record pip $STATUS_OK "PIP_UPLOADED_PRIOR_TO='$val' (${days}-day cooldown) in $profile_file$sourced"
            elif [[ "$val" =~ ^P[0-9YMWDTHS]+$ ]]; then
                record pip $STATUS_OK "PIP_UPLOADED_PRIOR_TO='$val' (duration) in $profile_file$sourced"
            else
                check_date_staleness pip "PIP_UPLOADED_PRIOR_TO='$val' in $profile_file$sourced" "$val"
            fi
        else
            # Shell wrapper - extract days from wrapper code
            local days
            # GNU date embeds "N days ago" in the emitted command; BSD/macOS uses -v-Nd.
            days=$(grep -Eo '[0-9]+ days ago' "$profile_file" 2>/dev/null | head -1 | awk '{ print $1 }') || true
            if [[ -z "$days" ]]; then
                days=$(grep -Eo -- '-v-[0-9]+d' "$profile_file" 2>/dev/null | head -1 | sed -e 's/-v-//' -e 's/d//') || true
            fi
            if [[ -n "$days" ]]; then
                record pip $STATUS_OK "shell wrapper with ${days}-day cooldown in $profile_file"
            else
                record pip $STATUS_OK "shell wrapper with cooldown in $profile_file"
            fi
        fi
        return
    fi

    # Check current env var (not in profile yet, or set externally)
    if [[ -n "${PIP_UPLOADED_PRIOR_TO:-}" ]]; then
        if [[ "$PIP_UPLOADED_PRIOR_TO" =~ ^P[0-9]+D$ ]]; then
            local days="${PIP_UPLOADED_PRIOR_TO#P}"; days="${days%D}"
            record pip $STATUS_OK "PIP_UPLOADED_PRIOR_TO='$PIP_UPLOADED_PRIOR_TO' (${days}-day cooldown)"
        elif [[ "$PIP_UPLOADED_PRIOR_TO" =~ ^P[0-9YMWDTHS]+$ ]]; then
            record pip $STATUS_OK "PIP_UPLOADED_PRIOR_TO='$PIP_UPLOADED_PRIOR_TO' (duration)"
        else
            check_date_staleness pip "PIP_UPLOADED_PRIOR_TO='$PIP_UPLOADED_PRIOR_TO'" "$PIP_UPLOADED_PRIOR_TO"
        fi
        return
    fi

    # Check pip.conf files for uploaded-prior-to
    local pip_conf=""
    for candidate in \
        "${HOME}/.config/pip/pip.conf" \
        "${HOME}/.pip/pip.conf" \
        "/etc/pip.conf" \
        "${XDG_CONFIG_HOME:-$HOME/.config}/pip/pip.conf"; do
        if [[ -f "$candidate" ]] && grep -q "uploaded-prior-to" "$candidate" 2>/dev/null; then
            pip_conf="$candidate"
            break
        fi
    done

    if [[ -n "$pip_conf" ]]; then
        local configured_val
        configured_val=$(extract_kv uploaded-prior-to "$pip_conf" || echo "")
        if [[ "$configured_val" =~ ^P[0-9YMWDTHS]+$ ]]; then
            record pip $STATUS_OK "uploaded-prior-to='$configured_val' (duration) in $pip_conf"
        else
            check_date_staleness pip "uploaded-prior-to=$configured_val in $pip_conf" "$configured_val"
        fi
        return
    fi

    # Check for unmarked PIP_UPLOADED_PRIOR_TO in profile files
    if profile_file=$(find_in_profiles "PIP_UPLOADED_PRIOR_TO="); then
        local val
        val=$(extract_kv PIP_UPLOADED_PRIOR_TO "$profile_file" || echo "")
        if [[ "$val" =~ ^P[0-9]+D$ ]]; then
            local days="${val#P}"; days="${days%D}"
            record pip $STATUS_OK "PIP_UPLOADED_PRIOR_TO='$val' (${days}-day cooldown) in $profile_file (not yet sourced)"
        elif [[ "$val" =~ ^P[0-9YMWDTHS]+$ ]]; then
            record pip $STATUS_OK "PIP_UPLOADED_PRIOR_TO='$val' (duration) in $profile_file (not yet sourced)"
        else
            check_date_staleness pip "PIP_UPLOADED_PRIOR_TO='$val' in $profile_file (not yet sourced)" "$val"
        fi
        return
    fi

    record pip $STATUS_MISSING "no cooldown configured"
}

check_uv() {
    if [[ -n "${UV_EXCLUDE_NEWER:-}" ]]; then
        record uv $STATUS_OK "UV_EXCLUDE_NEWER='$UV_EXCLUDE_NEWER'"
        return
    fi

    local uv_toml="${HOME}/.config/uv/uv.toml"
    if [[ -f "$uv_toml" ]] && grep -q "exclude-newer" "$uv_toml" 2>/dev/null; then
        local val
        val=$(extract_kv exclude-newer "$uv_toml" || echo "")
        record uv $STATUS_OK "exclude-newer=\"$val\" in $uv_toml"
        return
    fi

    local profile_file
    if profile_file=$(find_in_profiles "cooldowns:uv:start") \
       || profile_file=$(find_in_profiles "UV_EXCLUDE_NEWER="); then
        local val
        val=$(extract_kv UV_EXCLUDE_NEWER "$profile_file" || echo "")
        record uv $STATUS_OK "UV_EXCLUDE_NEWER=\"$val\" in $profile_file (not yet sourced)"
        return
    fi

    record uv $STATUS_MISSING "no cooldown configured"
}

check_poetry() {
    if [[ -n "${POETRY_SOLVER_MIN_RELEASE_AGE:-}" ]]; then
        record poetry $STATUS_OK "POETRY_SOLVER_MIN_RELEASE_AGE=${POETRY_SOLVER_MIN_RELEASE_AGE} (${POETRY_SOLVER_MIN_RELEASE_AGE}d)"
        return
    fi

    if command -v poetry &>/dev/null; then
        local val
        val=$(poetry config solver.min-release-age 2>/dev/null || true)
        if [[ -n "$val" && "$val" != "Not set" && "$val" != "0" ]]; then
            record poetry $STATUS_OK "solver.min-release-age=$val (poetry config)"
            return
        fi
    fi

    local profile_file
    if profile_file=$(find_in_profiles "POETRY_SOLVER_MIN_RELEASE_AGE="); then
        local val
        val=$(extract_kv POETRY_SOLVER_MIN_RELEASE_AGE "$profile_file" || echo "")
        record poetry $STATUS_OK "POETRY_SOLVER_MIN_RELEASE_AGE=$val in $profile_file (not yet sourced)"
        return
    fi

    record poetry $STATUS_MISSING "no cooldown configured"
}

check_pdm() {
    if command -v pdm &>/dev/null; then
        local val
        val=$(pdm config strategy.exclude-newer 2>/dev/null || true)
        if [[ -n "$val" && "$val" != "None" ]]; then
            record pdm $STATUS_OK "strategy.exclude-newer=$val (pdm config)"
            return
        fi
    fi

    record pdm $STATUS_MISSING "no cooldown configured"
}

check_npm() {
    local npm_major=""
    if command -v npm &>/dev/null; then
        npm_major=$(npm --version 2>/dev/null | cut -d. -f1)
    fi

    local npmrc="${HOME}/.npmrc"
    local val
    if [[ -f "$npmrc" ]]; then
        if val=$(extract_kv min-release-age "$npmrc"); then
            if [[ -n "$npm_major" ]] && [[ "$npm_major" -lt 11 ]]; then
                record npm $STATUS_WARN "min-release-age=$val in $npmrc but npm ${npm_major}.x does not enforce it (need >= 11)"
            else
                record npm $STATUS_OK "min-release-age=$val in $npmrc"
            fi
            return
        fi
    fi

    if [[ -n "$npm_major" ]]; then
        val=$(npm config get min-release-age 2>/dev/null || true)
        if [[ -n "$val" && "$val" != "undefined" && "$val" != "null" ]]; then
            record npm $STATUS_OK "min-release-age=$val (npm config)"
            return
        fi
    fi

    record npm $STATUS_MISSING "no cooldown configured"
}

check_pnpm() {
    local val
    val=$(pnpm config get minimum-release-age 2>/dev/null || true)
    if [[ -n "$val" && "$val" != "undefined" ]]; then
        record pnpm $STATUS_OK "minimum-release-age=$val (pnpm global config)"
        return
    fi
    # pnpm v11+ ships a built-in default of 1440 minutes (1 day)
    local pnpm_ver
    pnpm_ver=$(pnpm --version 2>/dev/null)
    if [[ -n "$pnpm_ver" ]] && version_gte "$pnpm_ver" "11.0.0"; then
        record pnpm $STATUS_OK "v11+ built-in default (1440 min / 1 day)"
        return
    fi
    record pnpm $STATUS_MISSING "no cooldown configured"
}

check_yarn() {
    if [[ -n "${YARN_NPM_MINIMAL_AGE_GATE:-}" ]]; then
        record yarn $STATUS_OK "YARN_NPM_MINIMAL_AGE_GATE=${YARN_NPM_MINIMAL_AGE_GATE} ($(minutes_to_days "$YARN_NPM_MINIMAL_AGE_GATE")d)"
        return
    fi

    local profile_file
    if profile_file=$(find_in_profiles "cooldowns:yarn:start") \
       || profile_file=$(find_in_profiles "YARN_NPM_MINIMAL_AGE_GATE="); then
        local val
        val=$(extract_kv YARN_NPM_MINIMAL_AGE_GATE "$profile_file" || echo "")
        record yarn $STATUS_OK "YARN_NPM_MINIMAL_AGE_GATE=$val ($(minutes_to_days "$val")d) in $profile_file (not yet sourced)"
        return
    fi

    record yarn $STATUS_MISSING "no cooldown configured (check per-project .yarnrc.yml)"
}

check_bun() {
    # Bun reads $XDG_CONFIG_HOME/.bunfig.toml when XDG_CONFIG_HOME is set, with no fallback to $HOME.
    local bunfig="${XDG_CONFIG_HOME:-$HOME}/.bunfig.toml"
    if [[ -f "$bunfig" ]]; then
        local val
        if val=$(extract_kv minimumReleaseAge "$bunfig"); then
            record bun $STATUS_OK "minimumReleaseAge=\"$val\" in $bunfig"
            return
        fi
    fi

    record bun $STATUS_MISSING "no cooldown configured"
}

check_deno() {
    local profile_file
    if profile_file=$(find_in_profiles "cooldowns:deno:start"); then
        record deno $STATUS_OK "aliases configured in $profile_file"
        return
    fi

    record deno $STATUS_MISSING "no cooldown configured (deno only supports CLI flags)"
}

check_cargo() {
    if ! command -v cargo &>/dev/null; then
        record cargo $STATUS_WARN "cargo not found on PATH"
        return
    fi

    local native=0
    cargo_has_native_cooldown && native=1
    if (( ! native )) && ! cargo install --list 2>/dev/null | grep -q '^cargo-cooldown '; then
        record cargo $STATUS_WARN "Cargo < 1.100 and cargo-cooldown crate is not installed"
        return
    fi

    # Sources in Cargo's precedence order: env var, profile export (once
    # sourced), then Cargo's own config
    local val="" desc=""
    if [[ -n "${CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE:-}" ]]; then
        val="$CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE"
        desc="CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE=\"$val\""
    fi

    local profile_file
    if [[ -z "$val" ]] && { profile_file=$(find_in_profiles "cooldowns:cargo:start") \
       || profile_file=$(find_in_profiles "CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE="); }; then
        val=$(extract_kv CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE "$profile_file" || echo "")
        [[ -n "$val" ]] && desc="CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE=\"$val\" in $profile_file (not yet sourced)"
    fi

    # cargo-cooldown reads its own cooldown.toml, so Cargo's config only counts natively
    local cfg
    if [[ -z "$val" ]] && (( native )) && cfg=$(cargo_config_publish_age); then
        val="${cfg%%$'\t'*}"
        desc="global-min-publish-age = \"$val\" in ${cfg#*$'\t'}"
    fi

    if [[ -n "$val" ]]; then
        if cargo_age_disabled "$val"; then
            record cargo $STATUS_WARN "$desc disables the cooldown"
        else
            record cargo $STATUS_OK "$desc"
        fi
        return
    fi

    # Configs written before 2026-09-14 used cargo-cooldown's deprecated variable
    if [[ -n "${COOLDOWN_MINUTES:-}" ]] || find_in_profiles "COOLDOWN_MINUTES=" &>/dev/null; then
        record cargo $STATUS_WARN "COOLDOWN_MINUTES is deprecated since cargo-cooldown 0.3.1; re-run 'cooldowns.sh set cargo <duration>'"
        return
    fi

    record cargo $STATUS_MISSING "no cooldown configured"
}

check_bundler() {
    if [[ -n "${BUNDLE_COOLDOWN:-}" ]]; then
        record bundler $STATUS_OK "BUNDLE_COOLDOWN=$BUNDLE_COOLDOWN (${BUNDLE_COOLDOWN}d)"
        return
    fi

    local profile_file
    if profile_file=$(find_in_profiles "cooldowns:bundler:start") \
       || profile_file=$(find_in_profiles "BUNDLE_COOLDOWN="); then
        local val
        val=$(extract_kv BUNDLE_COOLDOWN "$profile_file" || echo "")
        record bundler $STATUS_OK "BUNDLE_COOLDOWN=$val (${val}d) in $profile_file (not yet sourced)"
        return
    fi

    record bundler $STATUS_MISSING "no cooldown configured"
}

check_nuget() {
    local cfg source key="" age=""
    cfg=$(nuget_user_config)
    if source=$(nuget_org_source "$cfg"); then
        key="${source%%$'\t'*}"
        age="${source#*$'\t'}"
    fi

    if command -v dotnet &>/dev/null; then
        local sdk_version
        sdk_version=$(nuget_sdk_version) || sdk_version=""
        if [[ -z "$sdk_version" ]] || ! version_gte "$sdk_version" "11.0.100"; then
            record nuget $STATUS_WARN ".NET SDK ${sdk_version:-unknown} has no cooldown support (needs >= 11.0.100)"
            return
        fi
    fi

    if [[ "$age" =~ ^[0-9]+$ && "$age" -gt 0 ]]; then
        record nuget $STATUS_OK "minPublishAgeHours=$age ($(( age / 24 ))d) on source '$key' in $cfg"
        return
    fi

    record nuget $STATUS_MISSING "no cooldown configured"
}

tool_is_relevant() {
    local tool="$1"
    command -v "$tool" &>/dev/null && return 0
    find_in_profiles "cooldowns:${tool}:start" &>/dev/null && return 0
    case "$tool" in
        pip)   command -v pip3 &>/dev/null && return 0
               [[ -f "${HOME}/.config/pip/pip.conf" || -f "${HOME}/.pip/pip.conf" || -n "${PIP_UPLOADED_PRIOR_TO:-}" ]] && return 0
               find_in_profiles "PIP_UPLOADED_PRIOR_TO=" &>/dev/null && return 0 ;;
        uv)    [[ -f "${HOME}/.config/uv/uv.toml" || -n "${UV_EXCLUDE_NEWER:-}" ]] && return 0
               find_in_profiles "UV_EXCLUDE_NEWER=" &>/dev/null && return 0 ;;
        poetry) [[ -n "${POETRY_SOLVER_MIN_RELEASE_AGE:-}" ]] && return 0
               find_in_profiles "POETRY_SOLVER_MIN_RELEASE_AGE=" &>/dev/null && return 0 ;;
        npm)   [[ -f "${HOME}/.npmrc" ]] && grep -q "min-release-age" "${HOME}/.npmrc" 2>/dev/null && return 0 ;;
        pnpm)  command -v pnpm &>/dev/null && pnpm config get minimum-release-age 2>/dev/null | grep -qv "^undefined$" && return 0 ;;
        bun)   [[ -f "${HOME}/.bunfig.toml" ]] && return 0 ;;
        cargo) [[ -n "${CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE:-}" || -n "${COOLDOWN_MINUTES:-}" ]] && return 0
               find_in_profiles "CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE=" &>/dev/null && return 0
               find_in_profiles "COOLDOWN_MINUTES=" &>/dev/null && return 0 ;;
        yarn)  [[ -n "${YARN_NPM_MINIMAL_AGE_GATE:-}" ]] && return 0
               find_in_profiles "YARN_NPM_MINIMAL_AGE_GATE=" &>/dev/null && return 0 ;;
        bundler) [[ -n "${BUNDLE_COOLDOWN:-}" ]] && return 0
               find_in_profiles "BUNDLE_COOLDOWN=" &>/dev/null && return 0 ;;
        nuget) command -v dotnet &>/dev/null && return 0
               grep -q "minPublishAgeHours" "$(nuget_user_config)" 2>/dev/null && return 0 ;;
    esac
    return 1
}

do_check() {
    echo "Checking dependency cooldown configurations..."
    echo ""

    local any_checked=false

    for tool in pip uv poetry pdm npm pnpm yarn bun deno cargo bundler nuget; do
        if tool_is_relevant "$tool"; then
            any_checked=true
            "check_${tool}"
        fi
    done

    if [[ "$any_checked" = false ]]; then
        echo "  No supported package managers found on this system."
        return 0
    fi

    local ok=0 warn=0 missing=0

    for entry in "${check_results[@]}"; do
        local status tool detail
        IFS='|' read -r status tool detail <<< "$entry"

        case $status in
            "$STATUS_OK")
                printf "  ok      %-8s %s\n" "$tool" "$detail"
                ok=$(( ok + 1 ))
                ;;
            "$STATUS_WARN")
                printf "  WARN    %-8s %s\n" "$tool" "$detail"
                warn=$(( warn + 1 ))
                ;;
            "$STATUS_MISSING")
                printf "  MISS    %-8s %s\n" "$tool" "$detail"
                missing=$(( missing + 1 ))
                ;;
        esac
    done

    echo ""
    echo "$ok configured, $warn warnings, $missing not configured"

    # Exit non-zero if anything is missing or stale -- useful for CI gates
    if [[ $warn -gt 0 || $missing -gt 0 ]]; then
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

usage() {
    cat << 'EOF'
usage: cooldowns.sh <command> [args]

commands:
  set <tool> <duration>   Configure cooldown for a package manager
  check                   Check cooldown status for all installed tools

tools: pip, uv, poetry, pdm, npm, pnpm, yarn, bun, deno, cargo, bundler, nuget

duration examples: 3d, "3 days", 7d, 1d

where configs are written (all user-wide; project-level configs are not modified):
  pip    env var (26.1+) or shell wrapper (older)
                            /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
  uv     env var export     /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
  poetry poetry config      ~/.config/pypoetry/config.toml (requires >= 2.4.0)
  pdm    pdm config         ~/.config/pdm/config.toml (requires >= 2.27.0)
  npm    .npmrc key         ~/.npmrc
  pnpm   pnpm config        ~/.config/pnpm/config.yaml (v10: ~/.config/pnpm/rc)
  yarn   env var export     /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
  bun    bunfig.toml key    ~/.bunfig.toml
  deno   shell aliases      /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
  cargo  env var export     /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
                            (requires Cargo >= 1.100, or cargo-cooldown >= 0.3.1 via 'cargo cooldown <cmd>')
  bundler env var export    /etc/profile.d/cooldowns.sh (or ~/.zshrc / ~/.bashrc)
                            (requires Bundler >= 4.0.13)
  nuget  NuGet.Config attr  ~/.nuget/NuGet/NuGet.Config (requires .NET SDK >= 11.0.100)

  Fallback chooses ~/.zshrc or ~/.bashrc based on $SHELL.
  On macOS, poetry and pdm use ~/Library/Application Support/<tool>/, and pnpm uses
  ~/Library/Preferences/pnpm/.

examples:
  cooldowns.sh set pip 3d
  cooldowns.sh set uv "3 days"
  cooldowns.sh check
EOF
}

main() {
    if [[ $# -eq 0 ]]; then
        usage
        return 1
    fi

    local cmd="$1"
    shift

    case "$cmd" in
        set)   do_set "$@" ;;
        check) do_check ;;
        -h|--help|help) usage ;;
        *)
            echo "error: unknown command '$cmd'" >&2
            usage
            return 1
            ;;
    esac
}

main "$@"
