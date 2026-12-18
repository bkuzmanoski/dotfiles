#!/bin/zsh

readonly SCRIPT_NAME="${RUN_UTIL_SCRIPT_NAME:-${0:t}}"
readonly SCRIPT_DIR="${0:A:h}"
readonly SOURCES_DIR="${SCRIPT_DIR}/sources"
readonly BIN_DIR="${SCRIPT_DIR}/bin"

readonly MAX_DETACH_AFTER_SECONDS=86400
readonly DETACH_AFTER_SECONDS_PATTERN="<1-${MAX_DETACH_AFTER_SECONDS}>"

readonly SWIFT_COMPILE_COMMANDS_JSON_PATH="${SCRIPT_DIR}/compile_commands.json"
readonly SWIFT_SHARED_DIRECTIVE_PREFIX="// Shared:"
readonly SWIFT_SHARED_SOURCES_DIR="${SOURCES_DIR}/Shared"
readonly -a SWIFT_FLAGS=(
  -O
  -wmo
  -parse-as-library
  -swift-version 6
  -strict-concurrency=complete
  -enable-upcoming-feature ExistentialAny
  -enable-upcoming-feature MemberImportVisibility
)

# ======================================================================================================================
# Helper functions
# ======================================================================================================================

function print_usage() {
  command cat <<-EOF
		Usage:
		  ${SCRIPT_NAME} [options] <utility_or_source_file> [utility_args...]

		Options:
		  -b, --background              Run the utility in the background (no output to terminal)
		  -p, --normal-priority         With --background, use normal priority instead of reduced priority
		  -e, --efficiency              With --background, apply the background policy
		  -d, --detach-after <seconds>  Run in background if not completed within <seconds>
		  -c, --write-compile-commands  Regenerate compile_commands.json for LSP support and exit
		  -B, --build-only              Build the utility if needed and exit
		  -a, --build-all               Build all utilities with changed sources and exit
		  -P, --prune                   Remove binaries without a corresponding source file and exit
		  -h, --help                    Show this help message
	EOF
}

function exit_with_error() {
  print -u2 "Error: $1"
  exit ${2:-1}
}

function exit_with_usage_error() {
  print -u2 "Error: $1\n"
  print_usage >&2
  exit 64
}

# Exits with a usage error unless the option is used without run options or utility arguments.
function validate_standalone_option() {
  local option_name="$1"
  shift

  if ((${#flag_background} > 0 || ${#flag_build_only} > 0)) || [[ -n "${DETACH_AFTER_SECONDS}" ]]; then
    exit_with_usage_error "${option_name} cannot be used with --background, --detach-after, or --build-only."
  fi

  if (($# > 0)); then
    exit_with_usage_error "${option_name} takes no arguments (got '$1')."
  fi
}

function format_build_error() {
  setopt localoptions extendedglob

  local -a output_lines=("${(@f)1}")
  local -a error_lines=("${(@M)output_lines:#*error:*}")
  local -a non_blank_lines=("${(@)output_lines:#[[:space:]]#}")
  local summary_line="${error_lines[1]:-${non_blank_lines[1]-}}"

  print -r -- "${summary_line#"${SOURCES_DIR}/"}"
}

function notify_build_failure() {
  local title="$1"
  local message="$2"

  if [[ -t 2 ]]; then
    return 0
  fi

  osascript - "${title}" "${message}" >/dev/null 2>&1 <<-'EOF'
		on run {notification_title, notification_message}
		  display notification notification_message with title notification_title
		end run
	EOF
}

# Populates `reply` with shared sources referenced directly or transitively by `// Shared: <Name>...` directives.
function resolve_shared_sources() {
  setopt localoptions extendedglob

  local -a files_to_scan=("$1")
  local -a shared_sources=()

  while ((${#files_to_scan[@]} > 0)); do
    local scanned_file="${files_to_scan[1]}"
    shift files_to_scan

    local -a scanned_file_lines=("${(@f)$(<"${scanned_file}")}")
    local -a leading_comment_block=("${(@)scanned_file_lines[1,${scanned_file_lines[(i)^(//*|)]}-1]}")
    local -a shared_directives=("${(@M)leading_comment_block:#"${SWIFT_SHARED_DIRECTIVE_PREFIX}"*}")
    # shellcheck disable=SC2086,SC2206 # Intentionally split the directives into names.
    local -a shared_source_names=(${=shared_directives#"${SWIFT_SHARED_DIRECTIVE_PREFIX}"})

    local shared_source_name

    for shared_source_name in "${shared_source_names[@]}"; do
      local shared_source="${SWIFT_SHARED_SOURCES_DIR}/${shared_source_name}.swift"

      if [[ ! -f "${shared_source}" ]]; then
        print -u2 "Error: Shared source file required by ${scanned_file:t} not found at \"${shared_source#"${SOURCES_DIR}/"}\"."
        return 1
      fi

      if ((! ${shared_sources[(Ie)${shared_source}]})); then
        shared_sources+=("${shared_source}")
        files_to_scan+=("${shared_source}")
      fi
    done
  done

  reply=("${shared_sources[@]}")
}

# Populates `REPLY` with the path of the binary built from a source file.
function resolve_bin_path() {
  local source_file="$1"

  if [[ "${source_file:e}" == "applescript" ]]; then
    REPLY="${BIN_DIR}/${source_file:t:r}.scpt"
  else
    REPLY="${BIN_DIR}/${source_file:t:r}"
  fi
}

# Populates `reply` with the shared sources a source file is built with (Swift-only).
function resolve_build_shared_sources() {
  local source_file="$1"

  if [[ "${source_file:e}" == "swift" ]]; then
    resolve_shared_sources "${source_file}"
  else
    reply=()
  fi
}

function write_compile_commands_json() {
  local sdk_path
  sdk_path="$(xcrun --show-sdk-path 2>/dev/null)"

  local -a sdk_flags=()

  if [[ -n "${sdk_path}" ]]; then
    sdk_flags=(-sdk "${sdk_path}")
  fi

  local -a compile_command_entries=()
  local -a files_with_entries=()
  local source_file
  local entry_file

  for source_file in "${SOURCES_DIR}"/*.swift(N.); do
    local util_name="${source_file:t:r}"

    if ! resolve_shared_sources "${source_file}"; then
      return 1
    fi

    local -a shared_sources=("${reply[@]}")
    local -a arguments=(
      swiftc
      "${sdk_flags[@]}"
      "${SWIFT_FLAGS[@]}"
      -module-name "${util_name}"
      -o "${BIN_DIR}/${util_name}"
      "${source_file}"
      "${shared_sources[@]}"
    )
    local -a quoted_arguments=("\"${^arguments[@]}\"")

    for entry_file in "${source_file}" "${shared_sources[@]}"; do
      if ((${files_with_entries[(Ie)${entry_file}]})); then
        continue # Skip adding an entry for shared files that have already been added.
      fi

      files_with_entries+=("${entry_file}")
      compile_command_entries+=("$(
        command cat <<-EOF
				  {
				    "directory": "${SCRIPT_DIR}",
				    "file": "${entry_file}",
				    "output": "${BIN_DIR}/${util_name}",
				    "arguments": [${(j:, :)quoted_arguments}]
				  }
			EOF
      )")
    done
  done

  print -r -- $'[\n'"${(pj:,\n:)compile_command_entries}"$'\n]' >"${SWIFT_COMPILE_COMMANDS_JSON_PATH}"
}

function needs_build() {
  local bin_path="$1"
  shift

  if [[ ! -e "${bin_path}" ]]; then
    return 0
  fi

  local source_file

  for source_file in "$@"; do
    if [[ "${source_file}" -nt "${bin_path}" ]]; then
      return 0
    fi
  done

  return 1
}

function build_util() {
  local util_name="$1"
  local source_file="$2"
  local source_file_extension="$3"
  local bin_path="$4"
  shift 4

  local -a shared_sources=("$@")

  local -a build_command
  local build_output

  rm -rf "${bin_path}"
  mkdir -p "${bin_path:h}"

  case "${source_file_extension}" in
  swift)
    build_command=(
      swiftc "${SWIFT_FLAGS[@]}" -module-name "${util_name}" -o "${bin_path}" "${source_file}" "${shared_sources[@]}"
    )
    ;;
  applescript)
    build_command=(osacompile -o "${bin_path}" "${source_file}")
    ;;
  *)
    exit_with_error "Unsupported source file type: .${source_file_extension}"
    ;;
  esac

  if ! build_output="$("${build_command[@]}" 2>&1)"; then
    if [[ -n "${build_output}" ]]; then
      print -r -u2 -- "${build_output}"
    fi

    notify_build_failure "${util_name} failed to build" "$(format_build_error "${build_output}")"
    print -u2 "Error: Failed to build ${util_name}."

    return 1
  fi

  if [[ -n "${build_output}" ]]; then
    print -r -u2 -- "${build_output}"
  fi

  if [[ "${source_file_extension}" == "swift" ]] && ! write_compile_commands_json; then
    print -u2 "Warning: Failed to write ${SWIFT_COMPILE_COMMANDS_JSON_PATH}."
  fi

  return 0
}

function build_all_and_exit() {
  local -a failed_util_names=()
  local source_file

  for source_file in "${SOURCES_DIR}"/*.(swift|applescript)(N.); do
    local util_name="${source_file:t:r}"

    resolve_bin_path "${source_file}"

    local bin_path="${REPLY}"

    if ! resolve_build_shared_sources "${source_file}"; then
      failed_util_names+=("${util_name}")
      continue
    fi

    local -a shared_sources=("${reply[@]}")

    if ! needs_build "${bin_path}" "${source_file}" "${shared_sources[@]}"; then
      continue
    fi

    print "Building ${util_name}..."

    if ! build_util "${util_name}" "${source_file}" "${source_file:e}" "${bin_path}" "${shared_sources[@]}"; then
      failed_util_names+=("${util_name}")
    fi
  done

  if ((${#failed_util_names[@]} > 0)); then
    exit_with_error "Failed to build: ${(j:, :)failed_util_names}."
  fi

  exit 0
}

function prune_bins_and_exit() {
  local -a expected_bin_paths=()
  local source_file
  local bin_path

  for source_file in "${SOURCES_DIR}"/*.(swift|applescript)(N.); do
    resolve_bin_path "${source_file}"
    expected_bin_paths+=("${REPLY}")
  done

  for bin_path in "${BIN_DIR}"/*(N); do
    if ((${expected_bin_paths[(Ie)${bin_path}]})); then
      continue
    fi

    if ! rm -rf "${bin_path}"; then
      exit_with_error "Failed to remove \"${bin_path#"${SCRIPT_DIR}/"}\"."
    fi

    print "Removed ${bin_path#"${SCRIPT_DIR}/"}"
  done

  exit 0
}

function run_detaching_after_and_exit() {
  setopt localoptions nobgnice

  local detach_after_seconds="$1"
  shift

  zmodload zsh/datetime

  local stdout_file
  stdout_file="$(mktemp -t "${UTIL_NAME}")"

  local stderr_file
  stderr_file="$(mktemp -t "${UTIL_NAME}")"

  local stdout_write_fd
  local stdout_read_fd
  local stderr_write_fd
  local stderr_read_fd

  # Buffer output in files so callers do not wait while the utility continues running.
  # shellcheck disable=SC2094 # Separate descriptors for writing and reading the same file.
  exec {stdout_write_fd}>"${stdout_file}" {stdout_read_fd}<"${stdout_file}"
  # shellcheck disable=SC2094 # Separate descriptors for writing and reading the same file.
  exec {stderr_write_fd}>"${stderr_file}" {stderr_read_fd}<"${stderr_file}"

  # Unlink the files immediately (the open descriptors keep them available without leaving files behind).
  rm -f "${stdout_file}" "${stderr_file}"

  # shellcheck disable=SC2261 # The descriptors are different, ShellCheck just can't tell.
  "$@" >&"${stdout_write_fd}" 2>&"${stderr_write_fd}" </dev/null &

  local utility_pid=$!
  local deadline=$((EPOCHREALTIME + detach_after_seconds))

  while kill -0 "${utility_pid}" 2>/dev/null && ((EPOCHREALTIME < deadline)); do
    sleep 0.05
  done

  if kill -0 "${utility_pid}" 2>/dev/null; then
    exit 0
  fi

  wait "${utility_pid}"

  local exit_status=$?

  command cat <&"${stdout_read_fd}"
  command cat <&"${stderr_read_fd}" >&2

  exit "${exit_status}"
}

function run_and_exit() {
  local in_background="$1"
  local normal_priority="$2"
  local efficiency="$3"
  local detach_after_seconds="$4"
  shift 4

  if ((in_background)); then
    if ((normal_priority)); then
      setopt localoptions nobgnice
    fi

    if ((efficiency)); then
      nohup taskpolicy -b "$@" >/dev/null 2>&1 &
    else
      nohup "$@" >/dev/null 2>&1 &
    fi

    exit 0

  elif [[ -n "${detach_after_seconds}" ]]; then
    run_detaching_after_and_exit "${detach_after_seconds}" "$@"

  else
    exec "$@"
  fi
}

# ======================================================================================================================
# Parse options
# ======================================================================================================================

typeset -a flag_background
typeset -a flag_normal_priority
typeset -a flag_efficiency
typeset -a option_detach_after
typeset -a flag_write_compile_commands
typeset -a flag_build_only
typeset -a flag_build_all
typeset -a flag_prune
typeset -a flag_help

# shellcheck disable=SC2034
if ! zparseopts -D -F \
  {b,-background}=flag_background \
  {p,-normal-priority}=flag_normal_priority \
  {e,-efficiency}=flag_efficiency \
  {d,-detach-after}:=option_detach_after \
  {c,-write-compile-commands}=flag_write_compile_commands \
  {B,-build-only}=flag_build_only \
  {a,-build-all}=flag_build_all \
  {P,-prune}=flag_prune \
  {h,-help}=flag_help \
  2>/dev/null; then
  exit_with_usage_error "Invalid option(s)."
fi

if ((${#flag_help} > 0)); then
  print_usage
  exit 0
fi

readonly DETACH_AFTER_SECONDS="${option_detach_after[-1]#=}"

# Use pattern matching instead of arithmetic to support leading zeros and avoid overflow for long numbers.
if ((${#option_detach_after} > 0)) && [[ "${DETACH_AFTER_SECONDS}" != ${~DETACH_AFTER_SECONDS_PATTERN} ]]; then
  exit_with_usage_error "--detach-after requires a whole number of seconds from 1 to ${MAX_DETACH_AFTER_SECONDS} (got '${DETACH_AFTER_SECONDS}')."
fi

if ((${#flag_normal_priority} > 0 && ${#flag_background} == 0)); then
  if [[ -n "${DETACH_AFTER_SECONDS}" ]]; then
    exit_with_usage_error "--normal-priority and --detach-after cannot be used together (--detach-after always uses normal priority)."
  fi

  exit_with_usage_error "--normal-priority requires --background."
fi

if ((${#flag_efficiency} > 0 && ${#flag_background} == 0)); then
  exit_with_usage_error "--efficiency requires --background."
fi

if ((${#flag_normal_priority} > 0 && ${#flag_efficiency} > 0)); then
  exit_with_usage_error "--normal-priority and --efficiency cannot be used together."
fi

if ((${#flag_write_compile_commands} + ${#flag_build_all} + ${#flag_prune} > 1)); then
  exit_with_usage_error "--write-compile-commands, --build-all, and --prune cannot be used together."
fi

if ((${#flag_write_compile_commands} > 0)); then
  validate_standalone_option --write-compile-commands "$@"

  if ! write_compile_commands_json; then
    exit_with_error "Failed to write to ${SWIFT_COMPILE_COMMANDS_JSON_PATH}"
  fi

  print "Wrote to ${SWIFT_COMPILE_COMMANDS_JSON_PATH}"
  exit 0
fi

if ((${#flag_build_all} > 0)); then
  validate_standalone_option --build-all "$@"
  build_all_and_exit
fi

if ((${#flag_prune} > 0)); then
  validate_standalone_option --prune "$@"
  prune_bins_and_exit
fi

if ((${#flag_background} > 0 && ${#flag_build_only} > 0)); then
  exit_with_usage_error "--background and --build-only cannot be used together."
fi

if [[ -n "${DETACH_AFTER_SECONDS}" ]] && ((${#flag_background} > 0 || ${#flag_build_only} > 0)); then
  exit_with_usage_error "--detach-after cannot be used with --background or --build-only."
fi

if (($# == 0)); then
  exit_with_usage_error "No utility specified."
fi

# ======================================================================================================================
# Resolve source files
# ======================================================================================================================

set -u

readonly UTIL_NAME="${1:t:r}"
shift

readonly -a CANDIDATE_SOURCE_FILES=("${SOURCES_DIR}/${UTIL_NAME}".*(N.))

if ((${#CANDIDATE_SOURCE_FILES[@]} == 0)); then
  exit_with_error "Missing source file for utility."
elif ((${#CANDIDATE_SOURCE_FILES[@]} > 1)); then
  print -u2 "Warning: Multiple source files found for '${UTIL_NAME}'. Using \"${CANDIDATE_SOURCE_FILES[1]:t}\"."
fi

readonly SOURCE_FILE="${CANDIDATE_SOURCE_FILES[1]}"
readonly SOURCE_FILE_EXTENSION="${SOURCE_FILE:e}"

resolve_bin_path "${SOURCE_FILE}"

readonly BIN_PATH="${REPLY}"

if ! resolve_build_shared_sources "${SOURCE_FILE}"; then
  exit 1
fi

readonly -a SHARED_SOURCE_FILES=("${reply[@]}")

# ======================================================================================================================
# Build and run
# ======================================================================================================================

if needs_build "${BIN_PATH}" "${SOURCE_FILE}" "${SHARED_SOURCE_FILES[@]}"; then
  if ! build_util "${UTIL_NAME}" "${SOURCE_FILE}" "${SOURCE_FILE_EXTENSION}" "${BIN_PATH}" "${SHARED_SOURCE_FILES[@]}"; then
    exit 1
  fi
fi

if ((${#flag_build_only} > 0)); then
  exit 0
fi

if [[ "${SOURCE_FILE_EXTENSION}" == "swift" && -x "${BIN_PATH}" ]]; then
  run_and_exit "${#flag_background}" "${#flag_normal_priority}" "${#flag_efficiency}" "${DETACH_AFTER_SECONDS}" "${BIN_PATH}" "$@"

elif [[ "${SOURCE_FILE_EXTENSION}" == "applescript" && -e "${BIN_PATH}" ]]; then
  run_and_exit "${#flag_background}" "${#flag_normal_priority}" "${#flag_efficiency}" "${DETACH_AFTER_SECONDS}" osascript "${BIN_PATH}" "$@"

else
  exit_with_error "Failed to locate executable."
fi
