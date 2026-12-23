readonly UPDATE_TIMESTAMPS_DIR="${HOME}/.local/state/zsh"
readonly UPDATE_REMINDER_FREQUENCY_DAYS=30
readonly UPDATE_TASKS=(
  # emoji|description|timestamp_file|update_command
  "🧩|zsh plugins|${UPDATE_TIMESTAMPS_DIR}/zsh_plugins_last_update|zshup"
  "🍺|brew|${UPDATE_TIMESTAMPS_DIR}/brew_last_update|brewup"
  "📦|cargo|${UPDATE_TIMESTAMPS_DIR}/cargo_last_update|cargoup"
  "🔨|built packages|${UPDATE_TIMESTAMPS_DIR}/build_last_update|buildup"
  "🟢|fnm|${UPDATE_TIMESTAMPS_DIR}/fnm_last_update|fnmup"
  "🛠️|skills|${UPDATE_TIMESTAMPS_DIR}/skills_last_update|skillsup"
)

# ======================================================================================================================
# Shared helpers
# ======================================================================================================================

function _update_timestamps() {
  if [[ ! -d "${UPDATE_TIMESTAMPS_DIR}" ]]; then
    mkdir -p "${UPDATE_TIMESTAMPS_DIR}" >/dev/null
  fi

  date "+%s" >"${UPDATE_TIMESTAMPS_DIR}/$1"

  print "\nUpdate timestamp updated, next reminder in ${UPDATE_REMINDER_FREQUENCY_DAYS} days."
}

# Returns 0 for yes and 1 for no. If an alternative answer is given, it is selected by its first letter and returns 2.
function _confirm_removal() {
  local heading="$1"
  local items="$2"
  local alternative="$3"
  local response

  print -r -- $'\n'"${heading}"
  print -r -- "${items}"$'\n'

  if [[ ! -t 0 ]]; then
    print "Skipping removal (no terminal to confirm)."
    return 1
  fi

  # `read "name?prompt"` only shows its prompt in interactive shells, but setup.sh also calls these functions.
  print -n "Remove? (y/N${alternative:+/${alternative[1]} = ${alternative}}) "
  read -r response

  if [[ -n "${alternative}" && "${response:l}" == "${alternative[1]:l}" ]]; then
    return 2
  fi

  [[ "${response}" =~ ^[Yy]$ ]]
}

# Removes a temporary path from a signal trap, then lets the signal take its usual effect.
function _clean_up_on_signal() {
  local signal="$1"
  local temporary_path="$2"

  command rm -rf -- "${temporary_path:?}"
  trap - "${signal}"

  # Unlike `$$`, this is also correct in a subshell.
  zmodload zsh/system
  kill "-${signal}" "${sysparams[pid]}"
}

# Populates `reply` with the entries of a manifest file, without comments, blank lines or surrounding whitespace.
function _read_manifest_entries() {
  setopt localoptions extendedglob

  local manifest_path="$1"

  if [[ ! -f "${manifest_path}" ]]; then
    print -u2 -P "%B${manifest_path:t}%b not found."
    return 1
  fi

  reply=(${(f)"$(<"${manifest_path}")"})
  reply=(${reply##[[:space:]]#})
  reply=(${reply%%[[:space:]]#})
  reply=(${reply:#\#*})
}

# Records that a checkout belongs to `zshup` or `buildup`, so that cleanup never considers unrelated repositories.
function _mark_checkout_managed() {
  # A linked worktree has a `.git` file and shares its config with the main checkout, which may be unrelated.
  if [[ -d "$1/.git" ]]; then
    git -C "$1" config --local dotfiles.managed true
  fi
}

# Populates `REPLY` with why removing a checkout could lose work in it or its submodules, or an empty string if it's
# safe to remove.
function _resolve_checkout_keep_reasons() {
  local checkout_dir="$1"
  local submodule_list
  local output
  local dir
  local location

  if ! submodule_list="$(git -C "${checkout_dir}" submodule --quiet foreach --recursive pwd)"; then
    REPLY="couldn't check submodules"
    return 0
  fi

  local -a checkout_dirs=("${checkout_dir}" ${(f)submodule_list})
  local -a worktrees=()
  local -aU reasons=()

  for dir in "${checkout_dirs[@]}"; do
    location=""

    if [[ "${dir}" != "${checkout_dir}" ]]; then
      location=" in a submodule"
    fi

    if ! output="$(git -C "${dir}" status --porcelain --untracked-files=normal --ignore-submodules=none)"; then
      reasons+=("couldn't check for local changes${location}")
    elif [[ -n "${output}" ]]; then
      reasons+=("local changes${location}")
    fi
  done

  # Submodules that aren't currently checked out can still have commits in the main repository's `.git/modules`. Their
  # configured work tree may no longer exist, which makes git fail unless it's overridden.
  for dir in "${checkout_dirs[@]}" "${checkout_dir}"/.git/modules/**/objects(N/:h); do
    location=""

    if [[ "${dir}" != "${checkout_dir}" ]]; then
      location=" in a submodule"
    fi

    if ! output="$(git -C "${dir}" --work-tree=. rev-list --max-count=1 HEAD --branches --not --remotes --)"; then
      reasons+=("couldn't check for unpushed commits${location}")
    elif [[ -n "${output}" ]]; then
      reasons+=("unpushed commits${location}")
    fi

    if git -C "${dir}" --work-tree=. rev-parse --quiet --verify refs/stash >/dev/null; then
      reasons+=("stashes${location}")
    fi

    # Linked worktrees stop working without the main repository, which also holds their commits.
    if ! output="$(git -C "${dir}" --work-tree=. worktree list --porcelain)"; then
      reasons+=("couldn't check for linked worktrees${location}")
      continue
    fi

    worktrees=(${(M)${(f)output}:#worktree *})

    if ((${#worktrees[@]} > 1)); then
      reasons+=("linked worktrees${location}")
    fi
  done

  REPLY="${(j:, :)reasons}"
}

# Compares file identity instead of names because the file system can be case-insensitive.
function _is_declared() {
  local name="$1"
  local parent_dir="$2"
  local declared_name

  shift 2 # Leaves the declared names in argv.

  for declared_name in "$@"; do
    if [[ "${parent_dir}/${name}" -ef "${parent_dir}/${declared_name}" ]]; then
      return 0
    fi
  done

  return 1
}

function _remove_undeclared_checkouts() {
  local heading="$1"
  local parent_dir="$2"

  shift 2 # Leaves the declared names in argv.

  local -a installed=("${parent_dir}"/*/.git(N/^D:h:t))
  local -a undeclared=()
  local -a kept=()
  local name

  local REPLY

  for name in "${installed[@]}"; do
    if _is_declared "${name}" "${parent_dir}" "$@"; then
      continue
    fi

    if [[ "$(git -C "${parent_dir}/${name}" config --local --type=bool dotfiles.managed 2>/dev/null)" != "true" ]]; then
      continue
    fi

    _resolve_checkout_keep_reasons "${parent_dir}/${name}"

    if [[ -n "${REPLY}" ]]; then
      kept+=("${parent_dir}/${name} (${REPLY})")
    else
      undeclared+=("${name}")
    fi
  done

  if ((${#kept[@]} > 0)); then
    print -r -- $'\n'"Undeclared, but kept to avoid losing work:"
    print -r -- "${(F)kept}"
  fi

  if ((${#undeclared[@]} == 0)) || ! _confirm_removal "${heading}" "${(F)undeclared}"; then
    return 0
  fi

  if ! command rm -rf -- "${parent_dir:?}/"${^undeclared}; then
    print -u2 "\nFailed to remove undeclared checkouts from \"${parent_dir}\"."
    return 1
  fi
}

# ======================================================================================================================
# Update tasks
# ======================================================================================================================

function zshup() {
  local plugins_dir="${HOME}/.zsh/plugins"
  local plugin_count=${#ZSH_PLUGINS[@]}
  local -a declared_plugins=()
  local -i i

  if ((${plugin_count} == 0)); then
    print "No plugins found."
  fi

  for ((i = 1; i <= ${plugin_count}; i++)); do
    local plugin_entry="${ZSH_PLUGINS[i]}"
    local parts=("${(@s:|:)plugin_entry}")
    local plugin="${parts[1]}"
    local git_repository="${parts[2]}"
    local plugin_dir="${plugins_dir}/${plugin}"

    declared_plugins+=("${plugin}")

    if [[ ! -d "${plugin_dir}" ]]; then
      print -P "Cloning %B${plugin}%b...\n"

      if ! git clone "${git_repository}" "${plugin_dir}"; then
        print -u2 "\nFailed to clone ${plugin}."
        return 1
      fi
    else
      print -P "Updating %B${plugin}%b...\n"

      if ! git -C "${plugin_dir}" pull; then
        print -u2 "\nFailed to update ${plugin}."
        return 1
      fi
    fi

    _mark_checkout_managed "${plugin_dir}"

    if ((i < ${plugin_count})); then
      print
    fi
  done

  if ! _remove_undeclared_checkouts "Not declared in ZSH_PLUGINS:" "${plugins_dir}" "${declared_plugins[@]}"; then
    return 1
  fi

  _update_timestamps "zsh_plugins_last_update"
}

function brewup() {
  if ! command -v brew >/dev/null; then
    print -u2 -P "%Bbrew%b is not installed."
    return 1
  fi

  if ! brew upgrade --yes; then
    print -u2 "\nFailed to upgrade Homebrew packages."
    return 1
  fi

  if ! brew bundle --global; then
    print -u2 "\nFailed to install Homebrew bundle."
    return 1
  fi

  if ! brew autoremove; then
    print -u2 "\nFailed to remove unused Homebrew dependencies."
    return 1
  fi

  if ! brew cleanup --prune all; then
    print -u2 "\nFailed to clean up Homebrew cache."
    return 1
  fi

  local cleanup_preview

  # Without a terminal, this only lists what it would remove, exiting with 1 if there is anything to uninstall.
  if ! cleanup_preview="$(brew bundle --global cleanup </dev/null)"; then
    if [[ "${cleanup_preview}" != *"Would un"(install|tap)* ]]; then
      print -u2 "\nFailed to list undeclared Homebrew packages."
      return 1
    fi

    # Drop the trailing "Would `brew cleanup`" and "Run `brew bundle cleanup --force`" sections.
    local undeclared="${cleanup_preview%%[[:space:]](Would|Run) ?brew *}"

    if _confirm_removal "Not declared in Brewfile (removing casks also deletes their app data):" "${undeclared}" \
      && ! brew bundle --global cleanup --force --zap; then
      print -u2 "\nFailed to remove undeclared Homebrew packages."
      return 1
    fi
  fi

  _update_timestamps "brew_last_update"
}

function cargoup() {
  if ! command -v rustup >/dev/null; then
    print -u2 -P "%Brustup%b is not installed."
    return 1
  fi

  if ! rustup update stable; then
    print -u2 "Failed to update Rust toolchain."
    return 1
  fi

  print

  if ! command -v cargo-binstall >/dev/null; then
    print -u2 -P "%Bcargo-binstall%b is not installed."
    return 1
  fi

  local -a reply

  if ! _read_manifest_entries "${HOME}/.dotfiles/Cargofile"; then
    return 1
  fi

  local -a entries=("${reply[@]}")

  if ((${#entries[@]} == 0)); then
    print "No Cargo packages found."
  fi

  local -a packages=()
  local -A binaries
  local entry

  for entry in "${entries[@]}"; do
    if [[ "${entry}" == *:* ]]; then
      local package="${entry%%:*}"
      local binary="${entry##*:}"

      packages+=("${package}")
      binaries["${package}"]="${binary}"
    else
      packages+=("${entry}")
      binaries["${entry}"]="${entry}"
    fi
  done

  local missing_tools=()
  local tool

  for tool in "${packages[@]}"; do
    if ! command -v "${binaries["${tool}"]}" >/dev/null; then
      missing_tools+=("${tool}")
    fi
  done

  if ((${#missing_tools[@]} > 0)) && ! cargo binstall "${missing_tools[@]}" --no-confirm; then
    print -u2 "\nFailed to install Cargo packages."
    return 1
  fi

  if ((${#packages[@]} > 0)) && ! cargo install-update -a; then
    print -u2 "\nFailed to update Cargo packages."
    return 1
  fi

  local installed_list

  if ! installed_list="$(cargo install --list)"; then
    print -u2 "\nFailed to list installed Cargo packages."
    return 1
  fi

  # Package lines look like "name v1.2.3:", followed by an indented line for each binary.
  local -a installed_packages=(${(f)installed_list})
  installed_packages=(${${installed_packages:#[[:space:]]*}%% *})

  local -a undeclared_packages=(${installed_packages:|packages})

  if ((${#undeclared_packages[@]} > 0)) \
    && _confirm_removal "Not declared in Cargofile:" "${(F)undeclared_packages}" \
    && ! cargo uninstall "${undeclared_packages[@]}"; then
    print -u2 "\nFailed to remove undeclared Cargo packages."
    return 1
  fi

  _update_timestamps "cargo_last_update"
}

function buildup() {
  setopt localoptions extendedglob

  local build_sources_dir="${HOME}/.local/src"

  local -a reply

  if ! _read_manifest_entries "${HOME}/.dotfiles/Buildfile"; then
    return 1
  fi

  local -a entries=("${reply[@]}")
  local entry_count=${#entries[@]}
  local -a declared_packages=()
  local -i i

  if ((entry_count == 0)); then
    print "No build entries found."
  fi

  for ((i = 1; i <= entry_count; i++)); do
    local parts=("${(@s:|:)entries[i]}")
    parts=("${parts[@]##[[:space:]]#}")
    parts=("${parts[@]%%[[:space:]]#}")

    local package="${parts[1]}"
    local git_repository="${parts[2]}"
    local install_command="${parts[3]}"
    local installed_path="${parts[4]}"

    if [[ -z "${package}" || -z "${git_repository}" || -z "${install_command}" ]]; then
      print -ru2 -- "Invalid Buildfile entry: ${entries[i]}"
      return 1
    fi

    declared_packages+=("${package}")

    local source_dir="${build_sources_dir}/${package}"

    if [[ ! -d "${source_dir}" ]]; then
      print -P "Cloning %B${package}%b...\n"

      mkdir -p "${build_sources_dir}"

      if ! git clone --recursive "${git_repository}" "${source_dir}"; then
        print -u2 "\nFailed to clone ${package}."
        return 1
      fi
    else
      print -P "Updating %B${package}%b...\n"

      if ! git -C "${source_dir}" pull --recurse-submodules; then
        print -u2 "\nFailed to update ${package}."
        return 1
      fi
    fi

    _mark_checkout_managed "${source_dir}"

    # This ref is only set after a successful installation, so that failed ones are retried.
    local installed_ref="refs/worktree/dotfiles-installed"
    local installed_revision="$(git -C "${source_dir}" rev-parse --quiet --verify "${installed_ref}")"

    if [[ "$(git -C "${source_dir}" rev-parse HEAD)" != "${installed_revision}" ]] \
      || [[ -n "${installed_path}" && ! -e "${installed_path}" ]]; then
      print -P "\nInstalling %B${package}%b...\n"

      if ! (
        cd "${source_dir}"
        eval "${install_command}"
      ); then
        print -u2 "\nFailed to install ${package}."
        return 1
      fi

      git -C "${source_dir}" update-ref "${installed_ref}" HEAD
    fi

    if ((i < entry_count)); then
      print
    fi
  done

  if ! _remove_undeclared_checkouts \
    "Not declared in Buildfile (only the source is removed, uninstall any built files manually):" \
    "${build_sources_dir}" \
    "${declared_packages[@]}"; then
    return 1
  fi

  _update_timestamps "build_last_update"
}

# Populates `reply` with the installed Node versions.
function _list_node_versions() {
  local list

  if ! list="$(fnm ls)"; then
    return 1
  fi

  # Lines look like "* v1.2.3 default, other-alias". Aliases can contain anything, so only read the version column.
  reply=(${(f)"$(print -r -- "${list}" | sed -nE 's/^\* (v[0-9][^[:space:]]*).*/\1/p')"})
}

function fnmup() {
  if ! command -v fnm >/dev/null; then
    print -u2 -P "%Bfnm%b is not installed."
    return 1
  fi

  local -a reply

  if ! _list_node_versions; then
    print -u2 "Failed to list installed Node versions."
    return 1
  fi

  local -a installed_versions=("${reply[@]}")
  local latest_version="$(
    set -o pipefail
    fnm ls-remote --lts | tail -n1 | cut -d' ' -f1
  )"

  if [[ -z "${latest_version}" ]]; then
    print -u2 "Failed to query latest Node LTS version."
    return 1
  fi

  # Fails if there is no default version yet. Installing the first version also makes it the default.
  local previous_default_version="$(fnm default 2>/dev/null)"

  if ((${installed_versions[(Ie)${latest_version}]})); then
    print "Node ${latest_version} is already installed."
  elif ! fnm install "${latest_version}"; then
    print -u2 "\nFailed to install Node ${latest_version}."
    return 1
  fi

  # Uninstalling a version also deletes its aliases, so move the default to the latest version before any removal.
  if ! fnm default "${latest_version}"; then
    print -u2 "\nFailed to set Node ${latest_version} as default."
    return 1
  fi

  if [[ "${previous_default_version}" != "${latest_version}" ]]; then
    print "Node ${latest_version} is now default."
  fi

  autoload -Uz is-at-least

  local version
  local -a older_versions=()
  local -a newer_versions=()

  for version in ${installed_versions:#${latest_version}}; do
    if is-at-least "${latest_version#v}" "${version#v}"; then
      newer_versions+=("${version}")
    else
      older_versions+=("${version}")
    fi
  done

  local -a versions_to_remove=()

  if ((${#older_versions[@]} + ${#newer_versions[@]} > 0)); then
    local -a listed_versions=("${older_versions[@]}" "${(@)^newer_versions} (newer)")
    local alternative=""

    if ((${#older_versions[@]} > 0 && ${#newer_versions[@]} > 0)); then
      alternative="older only"
    fi

    _confirm_removal \
      "Node versions other than the latest LTS (${latest_version}):" \
      "${(F)listed_versions}" \
      "${alternative}"

    case $? in
    0) versions_to_remove=("${older_versions[@]}" "${newer_versions[@]}") ;;
    2) versions_to_remove=("${older_versions[@]}") ;;
    esac
  fi

  # Fails if `fnm env` hasn't been applied to this shell, in which case there is no active version to switch.
  local current_version="$(fnm current 2>/dev/null)"

  # Don't leave the current shell without a version, or on one that is about to be removed.
  if [[ "${current_version}" == "none" ]] || ((${versions_to_remove[(Ie)${current_version}]})); then
    if ! fnm use "${latest_version}"; then
      print -u2 "\nFailed to switch to Node ${latest_version}."
      return 1
    fi
  fi

  # Installing the first version also activates it, so commands hashed from elsewhere can be stale without a switch.
  rehash

  for version in "${versions_to_remove[@]}"; do
    if ! fnm uninstall "${version}"; then
      print -u2 "\nFailed to remove Node ${version}."
      return 1
    fi
  done

  _update_timestamps "fnm_last_update"
}

# Quits Xcode processes that aren't in the given list of process IDs, unless they have been brought into view.
function _quit_launched_xcode() {
  local -a launched_pids=($(pgrep -u "${UID}" -x Xcode 2>/dev/null))
  launched_pids=(${launched_pids:|argv})

  if ((${#launched_pids[@]} == 0)); then
    return 0
  fi

  osascript -l JavaScript - "${launched_pids[@]}" >/dev/null 2>&1 <<-'EOF'
		ObjC.import("AppKit");

		function run(pids) {
		  for (const pid of pids) {
		    const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(pid));

		    if (!app.isNil() && app.bundleIdentifier.js === "com.apple.dt.Xcode" && app.hidden) {
		      app.terminate;
		    }
		  }
		}
	EOF
}

# Populates `reply` with the names of the skills in the export record (a build version, then one skill name per line).
# Returns 1 if the record is for another Xcode build, or if any of the skills are missing.
function _read_xcode_skills_record() {
  local record_path="$1"
  local build_version="$2"
  local shared_dir="$3"
  local skill_name

  reply=()

  if [[ -z "${build_version}" || ! -f "${record_path}" ]]; then
    return 1
  fi

  local -a record=(${(f)"$(<"${record_path}")"})

  if [[ "${record[1]}" != "${build_version}" ]] || ((${#record[@]} < 2)); then
    return 1
  fi

  for skill_name in "${(@)record[2,-1]}"; do
    if [[ ! -f "${shared_dir}/${skill_name}/SKILL.md" ]]; then
      return 1
    fi
  done

  reply=("${(@)record[2,-1]}")
}

# Populates `reply` with the names of the exported skills.
function _sync_xcode_skills() {
  local shared_dir="$1"
  local export_dir
  local skill_dir

  reply=()

  if ! command -v xcrun >/dev/null || ! xcrun --find agent >/dev/null 2>&1; then
    print -u2 -P "%Bxcrun agent%b is not available (requires Xcode)."
    return 1
  fi

  # The skills are part of Xcode's app bundle, so they only need to be exported again when its build version changes.
  local record_path="${UPDATE_TIMESTAMPS_DIR}/xcode_skills"
  local developer_dir="$(xcode-select -p)"
  local build_version="$(defaults read "${developer_dir:h}/version.plist" ProductBuildVersion 2>/dev/null)"

  if _read_xcode_skills_record "${record_path}" "${build_version}" "${shared_dir}"; then
    print -P "%BApple developer skills%b are up to date (Xcode ${build_version})."
    return 0
  fi

  print -P "Exporting %BApple developer skills%b...\n"

  # Exported skills carry no record of their origin, so they are exported to a temporary directory first to find out
  # which come from Xcode.
  if ! export_dir="$(mktemp -d)"; then
    print -u2 "Failed to create temporary directory."
    return 1
  fi

  # The export launches Xcode in the background if it isn't running, and leaves it running.
  local -a initial_xcode_pids=($(pgrep -u "${UID}" -x Xcode 2>/dev/null))

  setopt localoptions localtraps

  # `always` doesn't run if a signal ends the shell.
  trap '_quit_launched_xcode "${initial_xcode_pids[@]}"; _clean_up_on_signal HUP "${export_dir}"' HUP
  trap '_quit_launched_xcode "${initial_xcode_pids[@]}"; _clean_up_on_signal INT "${export_dir}"' INT
  trap '_quit_launched_xcode "${initial_xcode_pids[@]}"; _clean_up_on_signal TERM "${export_dir}"' TERM

  {
    if ! xcrun agent skills export --output-dir "${export_dir}" >/dev/null; then
      print -u2 "Failed to export Apple developer skills."
      return 1
    fi

    for skill_dir in "${export_dir}"/*/SKILL.md(N^D:h); do
      if ! command rm -rf -- "${shared_dir:?}/${skill_dir:t}" || ! command mv -- "${skill_dir}" "${shared_dir}/"; then
        print -ru2 -- "Failed to replace \"${shared_dir}/${skill_dir:t}\"."
        return 1
      fi

      reply+=("${skill_dir:t}")

      print -r -- "  ✓ ${skill_dir:t}"
    done
  } always {
    command rm -rf -- "${export_dir}"
    _quit_launched_xcode "${initial_xcode_pids[@]}"
  }

  if ((${#reply[@]} == 0)); then
    print -u2 "Failed to export Apple developer skills (none were exported)."
    return 1
  fi

  if [[ -n "${build_version}" ]] && command mkdir -p "${record_path:h}"; then
    print -rl -- "${build_version}" "${reply[@]}" >"${record_path}"
  fi
}

# Populates `reply` with the names of the installed skills.
function _sync_npx_skills() {
  setopt localoptions extendedglob

  local source="$1"
  local skill_names="$2"
  local action="install"
  local progress="Installing"
  local results
  local installed_names

  local REPLY

  reply=()

  if ! command -v npx >/dev/null; then
    print -u2 -P "%Bnpx%b is not installed."
    return 1
  fi

  # The global `universal` target installs into ~/.agents/skills/, leaving client symlinks to `_sync_skill_links`.
  local -a npx_command=(
    npx --yes skills add "${source}"
    --global
    --agent universal
    --yes
    --no-config
    --no-telemetry
    --json
  )

  if [[ -n "${skill_names}" ]]; then
    local -a requested_skills=("${(@s:,:)skill_names}")
    requested_skills=(${requested_skills##[[:space:]]#})
    requested_skills=(${requested_skills%%[[:space:]]#})
    requested_skills=(${requested_skills:#[[:space:]]#})

    if ((${#requested_skills[@]} > 0)); then
      npx_command+=(--skill "${requested_skills[@]}")
    fi
  fi

  _resolve_skills_lock_path

  # The lock file records GitHub sources as "owner/repository", even if they were installed from a URL.
  if jq -e --arg source "${source}" --arg repository "${${source#https://github.com/}%.git}" \
    'any(.skills[]?; .source == $source or .source == $repository)' "${REPLY}" >/dev/null 2>&1; then
    action="update"
    progress="Updating"
  fi

  print -P "${progress} %B${source}%b...\n"

  # Progress is written to stderr, leaving only a JSON array with the outcome for each skill on stdout. The command
  # fails if any skill was skipped or failed, and `jq -e` fails if none were installed.
  if ! results="$("${npx_command[@]}")" || ! installed_names="$(
    jq -er '.[] | select(.status == "installed") | .path | rtrimstr("/") | split("/") | last' <<<"${results}"
  )"; then
    print -u2 "\nFailed to ${action} skills from \"${source}\"."

    # The output isn't valid JSON if npx itself failed, but it has already printed why in that case.
    jq -r '.[] | select(.name and .status != "installed") | "\(.name): \(.reason // .error)"' \
      <<<"${results}" >&2 2>/dev/null

    return 1
  fi

  reply=(${(f)installed_names})
}

# Populates `reply` with the name of the linked skill.
function _sync_local_skill() {
  local shared_dir="$1"
  local source="$2"

  reply=()

  if [[ "${source}" != /* ]]; then
    source="${HOME}/.dotfiles/${source}"
  fi

  source="${source:a}"

  if [[ ! -f "${source}/SKILL.md" ]]; then
    print -ru2 -- "Failed to link local skill \"${source}\" (SKILL.md not found)."
    return 1
  fi

  local shared_link="${shared_dir}/${source:t}"

  if [[ "${shared_link}" -ef "${source}" ]]; then
    print -P "Local skill %B${source:t}%b is already linked."

  elif [[ -e "${shared_link}" ]]; then
    print -ru2 -- "Failed to link local skill \"${source}\" (\"${shared_link}\" already exists)."
    return 1

  elif ln -s "${source}" "${shared_link}"; then
    print -P "Linked local skill %B${source:t}%b."

  else
    print -ru2 -- "Failed to link local skill \"${source}\"."
    return 1
  fi

  reply=("${source:t}")
}

# Populates `reply` with the names of the skills that a Skillsfile entry declares.
function _sync_skillsfile_entry() {
  setopt localoptions extendedglob

  local shared_dir="$1"
  local entry="$2"
  local parts=("${(@s:|:)entry}")
  parts=("${parts[@]##[[:space:]]#}")
  parts=("${parts[@]%%[[:space:]]#}")

  local provider="${parts[1]}"
  local source="${parts[2]}"
  local skill_names="${parts[3]}"

  reply=()

  case "${provider}" in
  xcode)
    if ((${#parts[@]} == 1)); then
      _sync_xcode_skills "${shared_dir}"
      return
    fi
    ;;
  npx)
    if [[ -n "${source}" ]] && ((${#parts[@]} <= 3)); then
      _sync_npx_skills "${source}" "${skill_names}"
      return
    fi
    ;;
  local)
    if [[ -n "${source}" ]] && ((${#parts[@]} == 2)); then
      _sync_local_skill "${shared_dir}" "${source}"
      return
    fi
    ;;
  ?*)
    print -ru2 -- "Unknown Skillsfile provider \"${provider}\": ${entry}"
    return 1
    ;;
  esac

  print -ru2 -- "Invalid Skillsfile entry: ${entry}"
  return 1
}

# Populates `REPLY` with the path of the skills CLI's global lock file.
function _resolve_skills_lock_path() {
  if [[ -n "${XDG_STATE_HOME}" ]]; then
    REPLY="${XDG_STATE_HOME}/skills/.skill-lock.json"
  else
    REPLY="${HOME}/.agents/.skill-lock.json"
  fi
}

# `skills remove` also deletes unrelated skills with the same name from every agent's own directory, so remove the
# shared copies directly.
function _remove_shared_skills() {
  local shared_dir="$1"

  shift # Leaves the skill names in argv.

  local REPLY
  local updated_lock

  _resolve_skills_lock_path

  local lock_path="${REPLY}"

  if ! command rm -rf -- "${shared_dir:?}/"${^argv}; then
    return 1
  fi

  if [[ -f "${lock_path}" ]]; then
    # `directory_name` mirrors how the skills CLI names directories. A mismatch only leaves a stale lock entry behind.
    if ! updated_lock="$(
      jq '
        def trim_separators: sub("^[.-]+"; "") | sub("[.-]+$"; "");
        def directory_name:
          ascii_downcase
          | (gsub("[^a-z0-9._]+"; "-") | trim_separators) as $ascii_name
          | if $ascii_name | test("[a-z0-9]") then
              $ascii_name
            else
              gsub("[^\\p{L}\\p{M}\\p{N}]+"; "-") | trim_separators
            end;

        if (.skills | type) == "object" then
          .skills |= with_entries(select(.key | directory_name | IN($ARGS.positional[]) | not))
        end
      ' "${lock_path}" --args "$@"
    )"; then
      return 1
    fi

    setopt localoptions localtraps

    local temporary_lock_path="${lock_path}.tmp"

    trap '_clean_up_on_signal HUP "${temporary_lock_path}"' HUP
    trap '_clean_up_on_signal INT "${temporary_lock_path}"' INT
    trap '_clean_up_on_signal TERM "${temporary_lock_path}"' TERM

    if ! print -r -- "${updated_lock}" >"${temporary_lock_path}" \
      || ! command mv -f "${temporary_lock_path}" "${lock_path}"; then
      command rm -f "${temporary_lock_path}"
      return 1
    fi
  fi
}

# Links every shared skill into each client's skills directory and prunes links to skills that no longer exist.
function _sync_skill_links() {
  local shared_dir="$1"
  local -a client_targets=(
    # client_dir|relative_target
    "${HOME}/.claude/skills|../../.agents/skills"
    "${HOME}/.gemini/config/skills|../../../.agents/skills"
  )
  local target
  local skill_dir
  local link_path
  local link_target
  local resolved_target
  local -i added_count=0
  local -i pruned_count=0
  local -i conflict_count=0
  local -i failed_count=0

  for target in "${client_targets[@]}"; do
    local parts=("${(@s:|:)target}")
    local client_dir="${parts[1]}"
    local relative_dir="${parts[2]}"

    if ! command mkdir -p "${client_dir}"; then
      print -ru2 -- "Failed to create \"${client_dir}\"."
      return 1
    fi

    # Only prune dangling symlinks directly inside the client's skills folder that target ~/.agents/skills.
    for link_path in "${client_dir}"/*(N-@^D); do
      if ! link_target="$(readlink "${link_path}")"; then
        print -ru2 -- "Failed to read symlink \"${link_path}\"."

        ((failed_count++))

        continue
      fi

      if [[ "${link_target}" == /* ]]; then
        resolved_target="${link_target:a}"
      else
        resolved_target="${client_dir}/${link_target}"
        resolved_target="${resolved_target:a}"
      fi

      if [[ "${resolved_target}" != "${shared_dir:a}/"* && "${resolved_target}" != "${shared_dir:A}/"* ]]; then
        continue
      fi

      if ! unlink "${link_path}"; then
        print -ru2 -- "Failed to remove dangling symlink \"${link_path}\"."
        return 1
      fi

      ((pruned_count++))
    done

    for skill_dir in "${shared_dir}"/*(N-/^D); do
      if [[ ! -f "${skill_dir}/SKILL.md" ]]; then
        continue
      fi

      link_path="${client_dir}/${skill_dir:t}"

      if [[ "${link_path}" -ef "${skill_dir}" ]]; then
        continue
      fi

      if [[ -e "${link_path}" || -L "${link_path}" ]]; then
        print -ru2 -- "Failed to link \"${link_path}\" (path already exists)."
        ((conflict_count++))
        continue
      fi

      if ! ln -s "${relative_dir}/${skill_dir:t}" "${link_path}"; then
        print -ru2 -- "Failed to link \"${link_path}\"."
        return 1
      fi

      ((added_count++))
    done
  done

  print "Skill links: ${added_count} added, ${pruned_count} pruned, ${conflict_count} conflicts."

  ((failed_count == 0 && conflict_count == 0))
}

function skillsup() {
  local shared_dir="${HOME}/.agents/skills"
  local -a reply

  if ! _read_manifest_entries "${HOME}/.dotfiles/Skillsfile"; then
    return 1
  fi

  local -a entries=("${reply[@]}")

  if ! command mkdir -p "${shared_dir}"; then
    print -ru2 -- "Failed to create \"${shared_dir}\"."
    return 1
  fi

  if ((${#entries[@]} == 0)); then
    print "No skill entries found.\n"
  fi

  local entry
  local link_path
  local -a declared_skills=()
  local -i removed_link_count=0
  local -i failed_count=0

  # Dangling links, such as those left by a deleted local skill, have nothing to lose so they don't need confirmation.
  for link_path in "${shared_dir}"/*(N-@^D); do
    if unlink "${link_path}"; then
      print -r -- "Removed dangling symlink \"${link_path}\"."
      ((removed_link_count++))
    else
      print -ru2 -- "Failed to remove dangling symlink \"${link_path}\"."
      ((failed_count++))
    fi
  done

  if ((removed_link_count > 0)); then
    print
  fi

  for entry in "${entries[@]}"; do
    if _sync_skillsfile_entry "${shared_dir}" "${entry}"; then
      declared_skills+=("${reply[@]}")
    else
      ((failed_count++))
    fi

    print
  done

  # Skills from a failed entry can't be told apart from undeclared ones, so only check when every entry succeeded.
  if ((failed_count > 0)); then
    print -u2 "Skipping check for undeclared skills because of the errors above.\n"
  else
    local -a installed_skills=("${shared_dir}"/*/SKILL.md(N^D:h:t))
    local -a undeclared_skills=()
    local skill_name

    for skill_name in "${installed_skills[@]}"; do
      if ! _is_declared "${skill_name}" "${shared_dir}" "${declared_skills[@]}"; then
        undeclared_skills+=("${skill_name}")
      fi
    done

    if ((${#undeclared_skills[@]} > 0)); then
      # Links left behind in client directories are pruned below.
      if _confirm_removal "Not declared in Skillsfile:" "${(F)undeclared_skills}" \
        && ! _remove_shared_skills "${shared_dir}" "${undeclared_skills[@]}"; then
        print -u2 "\nFailed to remove undeclared skills."
        ((failed_count++))
      fi

      print
    fi
  fi

  if ! _sync_skill_links "${shared_dir}"; then
    ((failed_count++))
  fi

  if ((failed_count > 0)); then
    return 1
  fi

  _update_timestamps "skills_last_update"
}

# ======================================================================================================================
# Entry points
# ======================================================================================================================

function check_last_update_time() {
  local now="$(date "+%s")"
  local frequency="$((UPDATE_REMINDER_FREQUENCY_DAYS * 24 * 60 * 60))"
  local -i updates_required=0
  local update_task

  for update_task in "${UPDATE_TASKS[@]}"; do
    local parts=("${(@s:|:)update_task}")
    local emoji="${parts[1]}"
    local description="${parts[2]}"
    local timestamp_file="${parts[3]}"
    local command="${parts[4]}"
    local last_update_timestamp=0

    if [[ -f "${timestamp_file}" ]]; then
      last_update_timestamp="$(<"${timestamp_file}")"

      if [[ ! "${last_update_timestamp}" =~ ^[0-9]+$ ]]; then
        last_update_timestamp=0
      fi
    fi

    local time_since_last_update="$((now - last_update_timestamp))"

    if ((time_since_last_update > frequency)); then
      print -P "${emoji} It's been a month since the last ${description} update! Run: %B${command}%b"
      ((updates_required++))
    fi
  done

  if ((updates_required)); then
    if ((updates_required > 1)); then
      print -P "\nRun %Bup%b to update all."
    fi

    print
  fi
}

function up() {
  local update_task_count=${#UPDATE_TASKS[@]}

  if ((update_task_count == 0)); then
    print "No update tasks defined."
    return 0
  fi

  local -i i

  for ((i = 1; i <= update_task_count; i++)); do
    local task="${UPDATE_TASKS[i]}"
    local parts=("${(@s:|:)task}")
    local command="${parts[4]}"

    print -P "%B${parts[1]} Updating ${parts[2]}...%b\n"

    if ! ${command}; then
      return 1
    fi

    if ((i < update_task_count)); then
      print
    fi
  done
}
