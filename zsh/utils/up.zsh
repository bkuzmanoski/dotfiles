readonly UPDATE_TIMESTAMPS_DIR="${HOME}/.local/state/zsh"
readonly UPDATE_REMINDER_FREQUENCY_DAYS=30
readonly UPDATE_TASKS=(
  # emoji|description|timestamp_file|update_command
  "🧩|zsh plugins|${UPDATE_TIMESTAMPS_DIR}/zsh_plugins_last_update|zshup"
  "🍺|brew|${UPDATE_TIMESTAMPS_DIR}/brew_last_update|brewup"
  "📦|cargo|${UPDATE_TIMESTAMPS_DIR}/cargo_last_update|cargoup"
  "🔨|built packages|${UPDATE_TIMESTAMPS_DIR}/build_last_update|buildup"
  "🟢|fnm|${UPDATE_TIMESTAMPS_DIR}/fnm_last_update|fnmup"
)

function _update_timestamps() {
  if [[ ! -d "${UPDATE_TIMESTAMPS_DIR}" ]]; then
    mkdir -p "${UPDATE_TIMESTAMPS_DIR}" >/dev/null
  fi

  date "+%s" >"${UPDATE_TIMESTAMPS_DIR}/$1"

  print "\nUpdate timestamp updated, next reminder in ${UPDATE_REMINDER_FREQUENCY_DAYS} days."
}

function check_last_update_time() {
  local now="$(date "+%s")"
  local frequency="$((UPDATE_REMINDER_FREQUENCY_DAYS * 24 * 60 * 60))"
  local -i updates_required=0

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

function zshup() {
  local plugin_count=${#ZSH_PLUGINS[@]}

  if ((${plugin_count} == 0)); then
    print "No plugins found."

    _update_timestamps "zsh_plugins_last_update"

    return 0
  fi

  local -i i

  for ((i = 1; i <= ${plugin_count}; i++)); do
    local plugin_entry="${ZSH_PLUGINS[i]}"
    local parts=("${(@s:|:)plugin_entry}")
    local plugin="${parts[1]}"
    local plugin_dir="${HOME}/.zsh/plugins/${plugin}"

    print -P "Updating %B${plugin}%b...\n"

    if ! (
      cd "${plugin_dir}"

      print -nP '\e[1A\e[2K\r'

      git pull
    ); then
      print -u2 "\n${plugin} update failed."
      return 1
    fi

    if ((i < ${plugin_count})); then
      print
    fi
  done

  _update_timestamps "zsh_plugins_last_update"
}

function brewup() {
  if ! command -v brew >/dev/null; then
    print -u2 -P "%Bbrew%b is not installed."
    return 1
  fi

  if ! brew upgrade; then
    print -u2 "\nbrew upgrade failed."
    return 1
  fi

  if ! brew bundle --global; then
    print -u2 "\nbrew bundle failed."
    return 1
  fi

  if ! brew bundle --global cleanup --force --zap; then
    print -u2 "\nbrew bundle cleanup failed."
    return 1
  fi

  if ! brew autoremove; then
    print -u2 "\nbrew autoremove failed."
    return 1
  fi

  if ! brew cleanup --prune all; then
    print -u2 "\nbrew cleanup failed."
    return 1
  fi

  _update_timestamps "brew_last_update"
}

function cargoup() {
  setopt localoptions extendedglob

  local cargofile_path="${HOME}/.dotfiles/Cargofile"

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

  if [[ ! -f "${cargofile_path}" ]]; then
    print -u2 -P "%BCargofile%b not found."
    return 1
  fi

  local entries=(${(f)"$(<${cargofile_path})"})
  entries=(${entries##[[:space:]]#})
  entries=(${entries%%[[:space:]]#})
  entries=(${entries:#[[:space:]]#\#*})
  entries=(${entries:#[[:space:]]#})

  if ((${#entries[@]} == 0)); then
    print "No Cargo packages found."

    _update_timestamps "cargo_last_update"

    return 0
  fi

  local -a packages=()
  local -A binaries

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

  for tool in "${packages[@]}"; do
    if ! command -v "${binaries["${tool}"]}" >/dev/null; then
      missing_tools+=("${tool}")
    fi
  done

  if ((${#missing_tools[@]} > 0)) && ! cargo binstall "${missing_tools[@]}" --no-confirm; then
    print -u2 "\nFailed to install Cargo tools."
    return 1
  fi

  if ! cargo install-update -a; then
    print -u2 "\nFailed to update Cargo packages."
    return 1
  fi

  _update_timestamps "cargo_last_update"
}

function buildup() {
  setopt localoptions extendedglob

  local buildfile_path="${HOME}/.dotfiles/Buildfile"
  local build_sources_dir="${HOME}/.local/src"

  if [[ ! -f "${buildfile_path}" ]]; then
    print -u2 -P "%BBuildfile%b not found."
    return 1
  fi

  local entries=(${(f)"$(<${buildfile_path})"})
  entries=(${entries##[[:space:]]#})
  entries=(${entries%%[[:space:]]#})
  entries=(${entries:#[[:space:]]#\#*})
  entries=(${entries:#[[:space:]]#})

  local entry_count=${#entries[@]}

  if ((entry_count == 0)); then
    print "No build entries found."

    _update_timestamps "build_last_update"

    return 0
  fi

  local -i i

  for ((i = 1; i <= entry_count; i++)); do
    local parts=("${(@s:|:)entries[i]}")
    local package="${parts[1]}"
    local git_repository="${parts[2]}"
    local install_command="${parts[3]}"
    local installed_path="${parts[4]}"

    if [[ -z "${package}" || -z "${git_repository}" || -z "${install_command}" ]]; then
      print -u2 "Invalid Buildfile entry: ${entries[i]}"
      return 1
    fi

    local source_dir="${build_sources_dir}/${package}"
    local -i needs_installation=0

    if [[ ! -d "${source_dir}" ]]; then
      print -P "Cloning %B${package}%b...\n"

      mkdir -p "${build_sources_dir}"

      if ! git clone --recursive "${git_repository}" "${source_dir}"; then
        print -u2 "\n${package} clone failed."
        return 1
      fi

      needs_installation=1
    else
      print -P "Updating %B${package}%b...\n"

      local previous_revision="$(git -C "${source_dir}" rev-parse HEAD)"

      if ! git -C "${source_dir}" pull --recurse-submodules; then
        print -u2 "\n${package} update failed."
        return 1
      fi

      if [[ "$(git -C "${source_dir}" rev-parse HEAD)" != "${previous_revision}" ]]; then
        needs_installation=1
      fi
    fi

    if [[ -n "${installed_path}" && ! -e "${installed_path}" ]]; then
      needs_installation=1
    fi

    if ((needs_installation)); then
      print -P "\nInstalling %B${package}%b...\n"

      if ! (
        cd "${source_dir}"
        eval "${install_command}"
      ); then
        print -u2 "\n${package} installation failed."
        return 1
      fi
    fi

    if ((i < entry_count)); then
      print
    fi
  done

  _update_timestamps "build_last_update"
}

function _fnm_installed_versions() {
  local list

  if ! list="$(fnm ls)"; then
    return 1
  fi

  print -r -- "${list}" | grep -o "v[0-9][0-9.]*"

  return 0
}

function fnmup() {
  if ! command -v fnm >/dev/null; then
    print -u2 -P "%Bfnm%b is not installed."
    return 1
  fi

  local version_list

  if ! version_list="$(_fnm_installed_versions)"; then
    print -u2 "Failed to list installed Node versions."
    return 1
  fi

  local installed_versions=(${(f)version_list})

  if ((${#installed_versions[@]} == 0)); then
    print "No Node versions installed."

    _update_timestamps "fnm_last_update"

    return 0
  fi

  local current_version="$(fnm current)"
  local latest_version="$(
    set -o pipefail
    fnm ls-remote --lts | tail -n1 | cut -d' ' -f1
  )"

  if [[ -z "${latest_version}" ]]; then
    print -u2 "Failed to query latest Node LTS version."
    return 1
  fi

  if [[ "${current_version}" == "${latest_version}" ]]; then
    print "Already up to date."

    _update_timestamps "fnm_last_update"

    return 0
  fi

  print "Current version: ${current_version}"
  print "Latest version: ${latest_version}\n"

  read -r "response?Install latest version? (y/N) "

  if [[ ! "${response}" =~ ^[Yy]$ ]]; then
    _update_timestamps "fnm_last_update"

    return 0
  fi

  if ! fnm install "${latest_version}"; then
    print -u2 "\nFailed to install Node ${latest_version}."
    return 1
  fi

  print

  read -r "default?Set as default? (y/N) "

  if [[ "${default}" =~ ^[Yy]$ ]]; then
    if ! fnm default "${latest_version}"; then
      print -u2 "\nFailed to set Node ${latest_version} as default."
      return 1
    fi

    print "Node ${latest_version} is now default."
  fi

  print

  read -r "cleanup?Clean up old versions? (y/N) "

  if [[ "${cleanup}" =~ ^[Yy]$ ]]; then
    if ! version_list="$(_fnm_installed_versions)"; then
      print -u2 "Failed to list installed Node versions."
      return 1
    fi

    local old_versions=(${${(f)version_list}:#${latest_version}})

    if ((${#old_versions[@]} > 0)); then
      print "The following version(s) will be removed:"
      print "${(F)old_versions}\n"

      read -r "confirm?Proceed? (y/N) "

      if [[ "${confirm}" =~ ^[Yy]$ ]]; then
        local version

        for version in "${old_versions[@]}"; do
          print "Removing ${version}...\n"

          if ! fnm uninstall "${version}"; then
            print -u2 "\nFailed to remove Node ${version}."
            return 1
          fi
        done

        print "\nCleanup complete."
      fi
    else
      print "No old versions to clean up."
    fi
  fi

  _update_timestamps "fnm_last_update"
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
