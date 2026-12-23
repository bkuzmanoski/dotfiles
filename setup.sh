#!/bin/zsh

readonly SCRIPT_DIR="${0:A:h}"

# ======================================================================================================================
# Utility functions
# ======================================================================================================================

function log() {
  case "$1" in
  "--info") print "[INFO]    $2" ;;
  "--warning") print -u2 "[WARNING] $2" ;;
  "--error") print -u2 "[ERROR]   $2" ;;
  *) print "[MESSAGE] $*" ;;
  esac
}

function backup_if_needed() {
  local target_path="$1"
  local backup_path="${target_path}.backup"

  if [[ -e "${target_path}" && ! -L "${target_path}" ]]; then
    mv -f "${target_path}" "${backup_path}"
    log --info "Backed up existing configuration: ${backup_path}"
  fi
}

function is_app_running() {
  [[ "$(osascript -e "application id \"$1\" is running" 2>/dev/null)" == "true" ]]
}

function quit_app() {
  local bundle_id="$1"
  local timeout=30

  if ! is_app_running "${bundle_id}"; then
    return
  fi

  log --info "Quitting app: ${bundle_id}"
  osascript -e "quit app id \"${bundle_id}\"" >/dev/null 2>&1

  local elapsed=0

  while is_app_running "${bundle_id}"; do
    if ((elapsed >= timeout)); then
      log --error "Timed out waiting for app to quit: ${bundle_id}"
      return 1
    fi

    sleep 1
    ((elapsed++))
  done
}

function initialize_app() {
  local bundle_id="$1"
  local wait_path="$2"
  local timeout=30

  if [[ ! -e "${wait_path}" ]]; then
    log --info "Launching app to initialize: ${bundle_id}"

    if ! open --background --hide -b "${bundle_id}"; then
      log --error "Failed to launch app: ${bundle_id}"
      return 1
    fi

    local elapsed=0

    while [[ ! -e "${wait_path}" ]]; do
      if ((elapsed >= timeout)); then
        log --error "Timed out waiting for app to initialize: ${bundle_id}"
        quit_app "${bundle_id}"

        return 1
      fi

      sleep 1
      ((elapsed++))
    done

    sleep 3
  fi

  quit_app "${bundle_id}"
}

function defaults_write() {
  local -a use_sudo
  local -a use_currentHost

  zparseopts -D -E -sudo=use_sudo -currentHost=use_currentHost

  local -a write_command=(${use_sudo:+"sudo"} "defaults" ${use_currentHost:+"-currentHost"} "write" "$@")

  log --info "Executing: ${write_command[*]}"
  "${write_command[@]}"
}

function defaults_write_json_data() {
  local domain="$1"
  local key="$2"
  local json="$3"

  defaults_write "${domain}" "${key}" -data "$(print -rn -- "${json}" | xxd -p | tr -d '\n')"
}

function defaults_replace() {
  local -a use_sudo
  local -a use_currentHost

  zparseopts -D -sudo=use_sudo -currentHost=use_currentHost

  local domain="$1"
  local keypath="$2"
  shift 2

  local -a sudo_command=(${use_sudo:+"sudo"})
  local -a defaults_command=("${sudo_command[@]}" "defaults" ${use_currentHost:+"-currentHost"})

  log --info "Executing: ${defaults_command[*]} replace ${domain} ${keypath} $*"

  local temp_file
  temp_file="$(mktemp)" || return

  (
    trap '"${sudo_command[@]}" rm -f -- "${temp_file}"' EXIT
    # Export to a file rather than stdout: file exports are binary plists, which (unlike XML) can contain strings with
    # embedded null characters (e.g. com.apple.finder)
    "${defaults_command[@]}" export "${domain}" "${temp_file}" \
      && "${sudo_command[@]}" plutil -replace "${keypath}" "$@" "${temp_file}" \
      && "${defaults_command[@]}" import "${domain}" "${temp_file}"
  )
}

function apply_json_values() {
  local target_file="$1"
  local json_content

  if [[ -n "$2" ]]; then
    json_content="$2"
  else
    json_content="$(cat)"
  fi

  if [[ -s "${target_file}" ]]; then
    log --info "Applying JSON settings: ${target_file}"

    if jq --argjson desired "${json_content}" '. * $desired' "${target_file}" >"${target_file}.tmp" 2>/dev/null; then
      mv -f "${target_file}.tmp" "${target_file}"
    else
      log --error "Failed to apply JSON, skipping: ${target_file}"
      rm -f "${target_file}.tmp"
    fi
  else
    log --info "Writing JSON settings: ${target_file}"
    mkdir -p "$(dirname "${target_file}")"
    print -r -- "${json_content}" >"${target_file}"
  fi
}

function set_toml_value() {
  local target_file="$1"
  local section="$2"
  local key="$3"
  local value="$4"

  log --info "Setting TOML value: ${target_file} [${section}] ${key} = ${value}"
  mkdir -p "$(dirname "${target_file}")"
  touch "${target_file}"

  if awk -v section="${section}" -v key="${key}" -v value="${value}" '
    function flush_blanks() {
      for (; blank_count > 0; blank_count--) {
        print ""
      }
    }

    BEGIN { line = key " = " value }

    {
      stripped = $0

      gsub(/[[:space:]]/, "", stripped)

      if (stripped ~ /^\[/) {
        if (in_section && !done) {
          print line
          done = 1
        }

        flush_blanks()

        in_section = (stripped == "[" section "]")

        if (in_section) {
          found = 1
        }

        print

        next
      }

      if (in_section && !done) {
        if (stripped == "") {
          blank_count++
          next
        }

        current_key = $0

        sub(/=.*/, "", current_key)
        gsub(/[[:space:]]/, "", current_key)

        if (current_key == key) {
          flush_blanks()
          print line

          done = 1

          next
        }
      }

      flush_blanks()
      print
    }

    END {
      if (in_section && !done) {
        print line
      }

      flush_blanks()

      if (!found) {
        if (NR > 0) {
          print ""
        }

        print "[" section "]"
        print line
      }
    }
  ' "${target_file}" >"${target_file}.tmp"; then
    cat "${target_file}.tmp" >"${target_file}"
    rm -f "${target_file}.tmp"
  else
    log --error "Failed to set TOML value, skipping: ${target_file}"
    rm -f "${target_file}.tmp"
  fi
}

function write_file() {
  local target_file="$1"
  local content

  if [[ -n "$2" ]]; then
    content="$2"
  else
    content="$(cat)"
  fi

  log --info "Writing file: ${target_file}"
  mkdir -p "$(dirname "${target_file}")"
  print -r -- "${content}" >"${target_file}"
}

function install_sudoers_rule() {
  local name="$1"
  local rule="$2"
  local target_path="/etc/sudoers.d/${name}"

  if [[ -f "${target_path}" ]]; then
    log --info "Sudoers rule already exists: ${target_path}"
    return
  fi

  log --info "Installing sudoers rule: ${target_path}"

  local temp_file

  if ! temp_file="$(mktemp)"; then
    log --error "Failed to install sudoers rule: ${target_path}"
    return 1
  fi

  if ! (
    trap 'rm -f -- "${temp_file}"' EXIT
    print -r -- "${rule}" >"${temp_file}" \
      && sudo visudo -cf "${temp_file}" >/dev/null \
      && sudo install -m 440 -o root -g wheel "${temp_file}" "${target_path}"
  ); then
    log --error "Failed to install sudoers rule: ${target_path}"
    return 1
  fi
}

# ======================================================================================================================
# macOS configuration helpers
# ======================================================================================================================

function disable_true_tone() {
  local console_user
  console_user="$(print "show State:/Users/ConsoleUser" | scutil | awk '/Name :/ { print $3 }')"

  if [[ -z "${console_user}" || "${console_user}" == "loginwindow" ]]; then
    log --warning "Console user not found, skipping disabling True Tone"
    return
  fi

  local user_guid
  user_guid="$(dscl . -read "/Users/${console_user}/" GeneratedUID 2>/dev/null | awk -F': ' '{ print $2 }')"

  if [[ -z "${user_guid}" ]]; then
    log --warning "GeneratedUID not found for user ${console_user}, skipping disabling True Tone"
    return
  fi

  defaults_write --sudo com.apple.CoreBrightness "CBUser-${user_guid}" -dict-add CBColorAdaptationEnabled -bool false
}

function disable_builtin_display_auto_brightness() {
  local -a profiles=(/Library/ColorSync/Profiles/Displays/Color\ LCD-*.icc(N.om))

  if ((! $#profiles)); then
    log --warning "Built-in display not found, skipping disabling \"Automatically adjust brightness\""
    return
  fi

  local uuid="${${profiles[1]:t:r}#Color LCD-}"
  local key="DisplayPreferences.${uuid}"

  local plist

  if ! plist="$(sudo defaults export com.apple.CoreBrightness -)"; then
    log --error "Failed to disable \"Automatically adjust brightness\" for built-in display"
    return 1
  fi

  if ! plutil -extract "${key}" raw -o /dev/null - <<<"${plist}" 2>/dev/null; then
    log --warning "No CoreBrightness preferences found for built-in display, skipping disabling \"Automatically adjust brightness\""
    return
  fi

  if [[ "$(plutil -extract "${key}.AutoBrightnessEnable" raw - <<<"${plist}" 2>/dev/null)" == false ]]; then
    log --info "\"Automatically adjust brightness\" is already disabled for built-in display"
    return
  fi

  log --info "Disabling \"Automatically adjust brightness\" for built-in display: ${uuid}"

  if ! defaults_replace --sudo com.apple.CoreBrightness "${key}.AutoBrightnessEnable" -bool false; then
    log --error "Failed to disable \"Automatically adjust brightness\" for built-in display"
    return 1
  fi
}

function add_spotlight_exclusions() {
  local plist="/System/Volumes/Data/.Spotlight-V100/VolumeConfiguration.plist"

  if ! sudo plutil -lint -s "${plist}" 2>/dev/null; then
    log --warning "Spotlight volume configuration not found or not readable, skipping adding Spotlight exclusions"
    return
  fi

  local exclusions_json
  exclusions_json="$(sudo plutil -extract Exclusions json -o - "${plist}" 2>/dev/null)" || exclusions_json="[]"

  local exclusion
  local -i changed=0

  for exclusion in "$@"; do
    mkdir -p "${exclusion}"

    if jq -e --arg path "${exclusion}" 'index($path)' <<<"${exclusions_json}" >/dev/null; then
      log --info "Spotlight exclusion already exists: ${exclusion}"
      continue
    fi

    log --info "Adding Spotlight exclusion: ${exclusion}"
    exclusions_json="$(jq -c --arg path "${exclusion}" '. + [$path]' <<<"${exclusions_json}")"
    changed=1
  done

  if ((! changed)); then
    return
  fi

  if ! sudo plutil -replace Exclusions -json "${exclusions_json}" "${plist}"; then
    log --error "Failed to write Spotlight exclusions"
    return 1
  fi

  sudo killall mds 2>/dev/null || true
}

function set_system_hotkey() {
  local key="$1"
  local enabled="$2"
  local parameter1="$3"
  local parameter2="$4"
  local parameter3="$5"

  local dict_value
  dict_value=$(
    command cat <<-EOF
			<dict>
				<key>enabled</key>
				<${enabled}/>
				<key>value</key>
				<dict>
					<key>type</key>
					<string>standard</string>
					<key>parameters</key>
					<array>
						<integer>${parameter1}</integer>
						<integer>${parameter2}</integer>
						<integer>${parameter3}</integer>
					</array>
				</dict>
			</dict>
		EOF
  )

  defaults_write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "${key}" "${dict_value}"
}

function add_app_to_dock() {
  local app_path="$1"
  defaults_write com.apple.dock persistent-apps -array-add "<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>${app_path}</string><key>_CFURLStringType</key><integer>0</integer></dict></dict></dict>"
}

function set_wallpaper() {
  if [[ -f "$1" ]]; then
    local escaped_path
    escaped_path="$(print "$1" | sed 's/"/\\"/g')"

    log --info "Setting wallpaper: $1"

    if ! osascript -e "tell application \"System Events\" to tell every desktop to set picture to \"${escaped_path}\""; then
      log --warning "Failed to set wallpaper"
    fi
  else
    log --warning "Wallpaper file not found"
  fi
}

function install_runcat_runners() {
  local source_path="$1"
  local target_path="${HOME}/Library/Containers/com.kyome.Neo.RunCat/Data/Library/Application Support/RunCatNeo"
  local manifest="${target_path}/CUSTOM_RUNNERS.json"

  local runners_json

  if ! runners_json="$(jq -c '.' "${source_path}/CUSTOM_RUNNERS.json")"; then
    log --error "Failed to read RunCat runners: ${source_path}/CUSTOM_RUNNERS.json"
    return 1
  fi

  mkdir -p "${target_path}"

  local runner_id

  for runner_id in $(jq -r '.[].id' <<<"${runners_json}"); do
    log --info "Installing RunCat runner: ${runner_id}"
    rm -rf "${target_path:?}/${runner_id:?}"
    cp -R "${source_path}/${runner_id}" "${target_path}/${runner_id}"
  done

  if [[ -s "${manifest}" ]]; then
    if jq -c --argjson runners "${runners_json}" \
      '($runners | map(.id)) as $ids | map(select(.id as $id | $ids | index($id) | not)) + $runners' \
      "${manifest}" >"${manifest}.tmp" 2>/dev/null; then
      mv -f "${manifest}.tmp" "${manifest}"
    else
      log --error "Failed to update RunCat runners manifest: ${manifest}"
      rm -f "${manifest}.tmp"

      return 1
    fi
  else
    print -r -- "${runners_json}" >"${manifest}"
  fi
}

# ======================================================================================================================
# Install apps and packages
# ======================================================================================================================

if ! command -v brew >/dev/null; then
  log --info "Installing Homebrew..."

  if ! (
    exec 2>&1
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  ); then
    log --error "Homebrew installation failed, exiting"
    exit 1
  fi

  eval "$(/opt/homebrew/bin/brew shellenv)"
fi

log --info "Installing Homebrew bundle..."

if ! (
  exec 2>&1
  brew bundle --file "${SCRIPT_DIR}/Brewfile"
); then
  log --error "Homebrew bundle installation failed, exiting"
  exit 1
fi

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  if [[ "$(xcode-select -p 2>/dev/null)" != "/Applications/Xcode.app/Contents/Developer" ]]; then
    log --info "Selecting Xcode developer directory..."

    if ! sudo xcode-select -s "/Applications/Xcode.app/Contents/Developer"; then
      log --error "Failed to select Xcode developer directory"
    fi
  fi

  if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
    log --info "Completing Xcode first-launch setup..."

    if ! sudo xcodebuild -license accept || ! sudo xcodebuild -runFirstLaunch; then
      log --error "Xcode first-launch setup failed"
    fi
  fi
else
  log --warning "Xcode is not installed, skipping Xcode developer directory setup"
fi

log --info "Setting up Node.js..."

if command -v fnm >/dev/null; then
  typeset fnm_env

  if fnm_env="$(fnm env --shell zsh)"; then
    eval "${fnm_env}"

    if ! command -v node >/dev/null; then
      log --info "Installing Node LTS..."

      if fnm install --lts --use; then
        typeset node_version
        node_version="$(fnm current)"

        if [[ -z "${node_version}" || "${node_version}" == "none" ]] || ! fnm default "${node_version}"; then
          log --error "Failed to set Node ${node_version:-LTS} as default"
        fi

        rehash
      else
        log --error "Node LTS installation failed"
      fi
    fi
  else
    log --error "Failed to initialize fnm environment"
  fi
else
  log --error "fnm is not installed, skipping Node.js setup"
fi

log --info "Installing Cargo packages..."

export PATH="/opt/homebrew/opt/rustup/bin:${HOME}/.cargo/bin:${PATH}"

source "${SCRIPT_DIR}/zsh/utils/up.zsh"

if ! cargoup; then
  log --error "Cargo package installation failed"
fi

log --info "Building packages from source..."

if ! buildup; then
  log --error "Package build failed"
fi

log --info "Installing agent skills..."

if ! skillsup; then
  log --error "Agent skills installation failed"
fi

# ======================================================================================================================
# Link dotfiles
# ======================================================================================================================

readonly -A settings_paths=(
  ["bat"]="${HOME}/.config/bat"
  ["eza"]="${HOME}/.config/eza"
  ["fd"]="${HOME}/.config/fd"
  ["ghostty"]="${HOME}/.config/ghostty"
  ["hammerspoon"]="${HOME}/.hammerspoon"
  ["http-prompt"]="${HOME}/.config/http-prompt"
  ["ripgrep"]="${HOME}/.config/ripgrep"
  ["zsh"]="${HOME}/.zsh"
  [".zprofile"]="${HOME}/.zprofile"
  [".zshrc"]="${HOME}/.zshrc"
)

for settings_path in ${(@k)settings_paths}; do
  log --info "Linking settings: ${settings_path}"

  typeset source_path="${SCRIPT_DIR}/${settings_path}"
  typeset target_path="${settings_paths[$settings_path]}"

  if [[ -e "${source_path}" ]]; then
    backup_if_needed "${target_path}"
    mkdir -p "$(dirname "${target_path}")"

    if ! ln -sfh "${source_path}" "${target_path}" 2>/dev/null; then
      log --error "Failed to link settings: ${settings_path}"
    fi
  else
    log --warning "Settings path not found, skipping: ${settings_path}"
  fi
done

# ======================================================================================================================
# Set up shell environment and CLI tools
# ======================================================================================================================

# Hide "Last login" message in terminal
log --info "Creating ~/.hushlogin"
touch "${HOME}/.hushlogin"

# Enable Touch ID for sudo
if [[ ! -f /etc/pam.d/sudo_local ]]; then
  log --info "Enabling Touch ID for sudo"
  print "auth       sufficient     pam_tid.so" | sudo tee /etc/pam.d/sudo_local >/dev/null
else
  log --info "Touch ID for sudo already enabled"
fi

# Allow `wdutil info` to run without a password (used by the Wi-Fi Diagnostics Raycast script)
install_sudoers_rule "wdutil" "${USER} ALL=(root) NOPASSWD: /usr/bin/wdutil info"

# Enable bat to use themes in config directory
log --info "Rebuilding bat cache"

if ! bat cache --build >/dev/null; then
  log --error "Failed to build bat cache"
fi

# ======================================================================================================================
# Write system defaults
# ======================================================================================================================

log --info "Setting macOS defaults..."

defaults_write --sudo /Library/Preferences/com.apple.commerce AutoUpdate -bool true # Enable automatic App Store updates

defaults_write --sudo /Library/Preferences/com.apple.PowerManagement "Battery Power" -dict-add "ReduceBrightness" -int 0

defaults_write --sudo /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool true

disable_true_tone
disable_builtin_display_auto_brightness
sudo killall corebrightnessd 2>/dev/null || true

add_spotlight_exclusions \
  "${HOME}/.cache" \
  "${HOME}/.cargo" \
  "${HOME}/.claude" \
  "${HOME}/.codex" \
  "${HOME}/.colima" \
  "${HOME}/.gemini" \
  "${HOME}/.lmstudio" \
  "${HOME}/.local" \
  "${HOME}/.npm" \
  "${HOME}/.rustup" \
  "${HOME}/.vscode" \
  "${HOME}/Developer" \
  "${HOME}/Library/Application Support/antigravity" \
  "${HOME}/Library/Application Support/Claude" \
  "${HOME}/Library/Application Support/Code" \
  "${HOME}/Library/Application Support/Codex" \
  "${HOME}/Library/Application Support/Google" \
  "${HOME}/Library/Caches" \
  "${HOME}/Library/Developer" \
  "${HOME}/Pictures"

defaults_write "${HOME}/Library/Group Containers/group.com.apple.notes/Library/Preferences/group.com.apple.notes.plist" kICSettingsNoteDateHeadersTypeKey -integer 1 # Disable group notes by date

defaults_write com.apple.ActivityMonitor NSUserKeyEquivalents -dict-add "Filter Processes" "@f" # Map "Filter Processes" keyboard shortcut to ⌘F
defaults_write com.apple.ActivityMonitor NSUserKeyEquivalents -dict-add "Find…" "\U0000"        # Remove keyboard shortcut for "Find…" (conflicts with ⌘F)

defaults_write com.apple.AppleMultitouchTrackpad ActuateDetents -int 0                       # Turn off "Force Click and haptic feedback"
defaults_write com.apple.AppleMultitouchTrackpad FirstClickThreshold -int 2                  # Set "Click" to "Firm"
defaults_write com.apple.AppleMultitouchTrackpad ForceSuppressed -bool true                  # Turn off "Force Click and haptic feedback"
defaults_write com.apple.AppleMultitouchTrackpad SecondClickThreshold -int 2                 # Set "Click" to "Firm"
defaults_write com.apple.AppleMultitouchTrackpad TrackpadThreeFingerTapGesture -int 2        # Set "Look up & data detectors" to "Tap with three fingers" (replaces Force Click when it's off)
defaults_write com.apple.AppleMultitouchTrackpad TrackpadThreeFingerHorizSwipeGesture -int 0 # Disable three-finger swipe gesture for switching between full-screen applications
defaults_write com.apple.AppleMultitouchTrackpad TrackpadThreeFingerVertSwipeGesture -int 0  # Disable three-finger swipe gesture for Mission Control and App Exposé

defaults_write com.apple.assistant.support "Search Queries Data Sharing Status" -int 2 # Turn off "Help Apple Improve Search"

defaults_write com.apple.bird com.apple.clouddocs.unshared.moveOut.suppress -bool true # Suppress warnings when moving files out of iCloud Drive

defaults_write --currentHost com.apple.controlcenter WiFi -int 24              # Hide Wi-Fi in Menu Bar
defaults_write com.apple.controlcenter RemoteLiveActivitiesEnabled -bool false # Turn off "Allow Live Activities from iPhone"

defaults_write com.apple.dock autohide-time-modifier -float 0.15 # Increase Dock show/hide animation speed
defaults_write com.apple.dock mineffect -string "scale"          # Set minimize/maximize window effect to "scale"
defaults_write com.apple.dock mru-spaces -bool false             # Disable automatic rearranging of Spaces based on most recent use
defaults_write com.apple.dock persistent-apps -array             # Clear default Dock items
defaults_write com.apple.dock show-recents -bool false
defaults_write com.apple.dock showAppExposeGestureEnabled -bool true # Enable app exposé with multi-finger swipe down
defaults_write com.apple.dock size-immutable -bool true              # Prevent changes to Dock icon size
defaults_write com.apple.dock tilesize -int 48                       # Set Dock icon size to 48 pixels
defaults_write com.apple.dock wvous-br-corner -int 1                 # Disable bottom-right hot corner (default is Quick Note)
add_app_to_dock "/System/Applications/Mail.app"
add_app_to_dock "/Applications/Google Chrome.app"
add_app_to_dock "/Applications/Figma.app"
add_app_to_dock "/Applications/Visual Studio Code.app"
add_app_to_dock "/Applications/Ghostty.app"

defaults_write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerTapGesture -int 2 # Set "Look up & data detectors" to "Tap with three fingers"

defaults_write com.apple.finder _FXShowPosixPathInTitle -bool true
defaults_write com.apple.finder _FXSortFoldersFirst -bool true
defaults_write com.apple.finder FK_AppCentricShowSidebar -bool false # Hide sidebar in open/save dialogs
defaults_write com.apple.finder FXDefaultSearchScope -string "SCcf"  # Set default search scope to current folder
defaults_write com.apple.finder FXEnableExtensionChangeWarning -bool false
defaults_write com.apple.finder FXPreferredViewStyle -string "Nlsv"                                          # Set default view to list view
defaults_write com.apple.finder NewWindowTarget -string "PfHm"                                               # Open new windows in Home folder
defaults_write com.apple.finder "NSToolbar Configuration Browser" -dict-add "TB Item Identifiers" "<array/>" # Clear default toolbar items
defaults_write com.apple.finder NSUserKeyEquivalents -dict-add "Close All" "@q"
defaults_write com.apple.finder NSUserKeyEquivalents -dict-add "Desktop" "\U0000" # Remove keyboard shortcut for "Desktop" (conflicts with ⇧⌘D)
defaults_write com.apple.finder NSUserKeyEquivalents -dict-add "Downloads" "\$@d" # Map "Downloads" keyboard shortcut to ⇧⌘D
defaults_write com.apple.finder ShowHardDrivesOnDesktop -bool false
defaults_write com.apple.finder ShowMountedServersOnDesktop -bool false
defaults_write com.apple.finder ShowRecentTags -bool false
defaults_write com.apple.finder ShowRemovableMediaOnDesktop -bool false
defaults_write com.apple.finder ShowSidebar -bool false
defaults_write com.apple.finder ShowStatusBar -bool true
defaults_write com.apple.finder WarnOnEmptyTrash -bool false
defaults_replace com.apple.finder DesktopViewSettings.IconViewSettings.arrangeBy -string "grid"

defaults_write com.apple.HIToolbox AppleFnUsageType -int 0 # Disable showing Emoji & Symbols when pressing 🌐︎ key

defaults_write com.apple.mail NSUserKeyEquivalents -dict-add "Mailbox Search" "@f" # Map "Mailbox Search" keyboard shortcut to ⌘F
defaults_write com.apple.mail NSUserKeyEquivalents -dict-add "Find…" "\U0000"      # Remove keyboard shortcut for "Find…" (conflicts with ⌘F)

defaults_write com.apple.mail AutoReplyFormat -bool true             # Use the same message format as the original message when responding
defaults_write com.apple.mail CategoriesEnabledByDefault -bool false # Turn off "Show Mail Categories"
defaults_write com.apple.mail SendFormat -string "Plain"
defaults_write "${HOME}/Library/Group Containers/group.com.apple.mail/Library/Preferences/group.com.apple.mail.plist" UndoSendDelayTime -int 0
defaults_write "${HOME}/Library/Group Containers/group.com.apple.mail/Library/Preferences/group.com.apple.mail.plist" MarkAsReadBehavior -int 3 # Mark all messages as read when entering a conversation

defaults_write com.apple.Safari IncludeDevelopMenu -bool true

defaults_write com.apple.Siri StatusMenuVisible -bool false # Hide Siri in Menu Bar

defaults_write com.apple.Spotlight EnabledPreferenceRules -array "System.iphoneApps" # Hide iPhone apps in Spotlight

defaults_write com.apple.TextEdit NSFixedPitchFont -string "JetBrainsMono-Regular"
defaults_write com.apple.TextEdit NSFixedPitchFontSize -int 13
defaults_write com.apple.TextEdit NSShowAppCentricOpenPanelInsteadOfUntitledFile -bool false # Open a blank document on launch
defaults_write com.apple.TextEdit RichText -bool false

defaults_write com.apple.TextInputMenu visible -bool false

defaults_write com.apple.universalaccess closeViewPanningMode -int 1                   # Set zoomed image to move when the pointer reaches edge
defaults_write com.apple.universalaccess closeViewScrollWheelToggle -bool true         # Enable zoom with scroll wheel modifier (⌃)
defaults_write com.apple.universalaccess closeViewSmoothImages -bool false             # Disable smooth images when zooming
defaults_write com.apple.universalaccess closeViewZoomScreenShareEnabledKey -bool true # Show zoomed image while screen sharing

defaults_write com.apple.usernotificationsd RemoteNotifications.isEnabled -bool false # Disable notifications from iPhone

defaults_write com.apple.WindowManager EnableStandardClickToShowDesktop -bool false
defaults_write com.apple.WindowManager EnableTilingByEdgeDrag -bool false    # Disable window tiling when dragging to screen edge (can still hold ⌥ to tile)
defaults_write com.apple.WindowManager EnableTopTilingByEdgeDrag -bool false # Disable window tiling when dragging to top edge (can still hold ⌥ to tile)

defaults_write NSGlobalDomain _HIHideMenuBar -bool false
defaults_write NSGlobalDomain AppleActionOnDoubleClick -string "Fill" # Set title bar double-click action to maximize window
defaults_write NSGlobalDomain AppleEnableSwipeNavigateWithScrolls -bool false
defaults_write NSGlobalDomain AppleKeyboardUIMode -int 2 # Enable keyboard navigation
defaults_write NSGlobalDomain AppleMenuBarVisibleInFullscreen -bool true
defaults_write NSGlobalDomain ApplePressAndHoldEnabled -bool false # Disable press-and-hold for keys in favor of key repeat
defaults_write NSGlobalDomain AppleReduceDesktopTinting -bool true # Don't tint window background with wallpaper color
defaults_write NSGlobalDomain AppleShowAllExtensions -bool true
defaults_write NSGlobalDomain AppleShowAllFiles -bool true
defaults_write NSGlobalDomain AppleShowScrollBars -string "WhenScrolling"
defaults_write NSGlobalDomain com.apple.trackpad.forceClick -bool false                     # Don't use Force Click for "Look up & data detectors"
defaults_write --currentHost NSGlobalDomain com.apple.trackpad.threeFingerTapGesture -int 2 # Set "Look up & data detectors" to "Tap with three fingers"
defaults_write NSGlobalDomain InitialKeyRepeat -int 15                                      # Decrease delay before key starts repeating
defaults_write NSGlobalDomain KeyRepeat -int 2                                              # Increase key repeat rate
defaults_write NSGlobalDomain NSAppleMenuAllowedItems -array \
  -int 0 \
  -int 1936680564 \
  -int 1634760558 \
  -int 1702390132 \
  -int 1819239265 \
  -int 1819239275 \
  -int 1819240303 \
  -int 1919706991 \
  -int 1919118964 \
  -int 1920103284 \
  -int 1919251316 \
  -int 1920164974 \
  -int 1936225652 \
  -int 1936483696 \
  -int 1936749167 \
  -int 1937339251 # Hide "Ask Siri" from context menus
defaults_write NSGlobalDomain NSAutomaticCapitalizationEnabled -bool false
defaults_write NSGlobalDomain NSAutomaticPeriodSubstitutionEnabled -bool false # Don't add full stop with double space
defaults_write NSGlobalDomain NSAutomaticSpellingCorrectionEnabled -bool false
defaults_write NSGlobalDomain NSAutomaticWindowAnimationsEnabled -bool false
defaults_write NSGlobalDomain NSGlassTintAmount -float 1
defaults_write NSGlobalDomain NSNavPanelExpandedStateForSaveMode -bool true # Expand save panel by default
defaults_write NSGlobalDomain NavPanelFileListModeForOpenMode -int 2        # Set open panel view to list view
defaults_write NSGlobalDomain NSNavPanelFileListModeForOpenMode2 -int 2
defaults_write NSGlobalDomain NSNavPanelFileLastListModeForOpenModeKey -int 2
defaults_write NSGlobalDomain NavPanelFileListModeForSaveMode -int 2 # Set save panel view to list view
defaults_write NSGlobalDomain NSNavPanelFileListModeForSaveMode2 -int 2
defaults_write NSGlobalDomain NSNavPanelFileLastListModeForSaveModeKey -int 2
defaults_write NSGlobalDomain NSInitialToolTipDelay -int 300
set_system_hotkey 79 "true" 65535 123 8650752   # Enable Move left a space (⌃←)
set_system_hotkey 81 "true" 65535 124 8650752   # Enable Move right a space (⌃→)
set_system_hotkey 118 "true" 65535 18 262144    # Enable Switch to Desktop 1 (⌃1)
set_system_hotkey 119 "true" 65535 19 262144    # Enable Switch to Desktop 2 (⌃2)
set_system_hotkey 120 "true" 65535 20 262144    # Enable Switch to Desktop 3 (⌃3)
set_system_hotkey 28 "false" 51 20 1179648      # Disable Save picture of screen as a file
set_system_hotkey 29 "false" 51 20 1441792      # Disable Copy picture of screen to the clipboard
set_system_hotkey 30 "false" 52 21 1179648      # Disable Save picture of selected area as a file
set_system_hotkey 31 "false" 52 21 1441792      # Disable Copy picture of selected area to the clipboard
set_system_hotkey 184 "false" 53 23 1179648     # Disable Screenshot and recording options
set_system_hotkey 261 "false" 54 22 1179648     # Disable Ask Siri about selected area
set_system_hotkey 263 "false" 65535 80 10354688 # Disable Ask Siri about active window (and re-map the hotkey to ⌃⌥⇧⌘F19 because macOS likes to re-enable it without asking; default hotkey: `32 49 1179648`)
set_system_hotkey 64 "false" 32 49 1048576      # Disable Show Spotlight search
set_system_hotkey 65 "false" 32 49 1572864      # Disable Show Finder search window

defaults_write pbs NSServicesStatus -dict-add "com.apple.Terminal - Search man Page Index in Terminal - searchManPages" "<dict><key>key_equivalent</key><string></string></dict>" # Remove keyboard shortcut for "Search man Page Index in Terminal" service

write_file "${HOME}/Library/DefaultKeyBinding.dict" <<-"EOF"
	{
	  "@\U007F" = (
	    "moveToBeginningOfLineAndModifySelection:",
	    "deleteBackward:"
	  );
	}
EOF

set_wallpaper "${SCRIPT_DIR}/wallpapers/Solid Gray Dynamic.heic"

# ======================================================================================================================
# Write app defaults
# ======================================================================================================================

log --info "Setting app defaults..."

quit_app ai.elementlabs.lmstudio
apply_json_values "${HOME}/.lmstudio/settings.json" <<-"EOF"
	{
	  "chat": {
	    "useShiftEnterToSendMessage": true,
	    "doubleClickMessageToEdit": true,
	    "showTokenCountInChatListings": true
	  },
	  "developer": {
	    "showResourceConsumptionWidget": true,
	    "attemptedInstallLmsCliOnStartup": true
	  },
	  "developerMode": true,
	  "dismissedModals": [
	    "LM Link Sidebar Button Popover",
	    "Trash Deletion Onboarding"
	  ],
	  "defaultContextLength": {
	    "type": "max"
	  }
	}
EOF

if initialize_app com.1password.1password "${HOME}/Library/Group Containers/2BUA8C4S2C.com.1password"; then
  apply_json_values "${HOME}/Library/Group Containers/2BUA8C4S2C.com.1password/Library/Application Support/1Password/Data/settings/settings.json" <<-"EOF"
		{
		  "appearance.interfaceDensity": "compact",
		  "developers.experience.activityLog.enabled": true,
		  "developers.experience.enabled": true,
		  "keybinds.autoFill": "",
		  "keybinds.quickAccess": "Control+Shift+Space",
		  "sidebar.showCategories": false,
		  "sidebar.showTags": false
		}
	EOF
fi

quit_app com.anthropic.claudefordesktop
apply_json_values "${HOME}/.claude/settings.json" '{"idleCompaction": false, "outputStyle": "Concise"}'
apply_json_values "${HOME}/Library/Application Support/Claude/claude_desktop_config.json" <<-"EOF"
	{
	  "preferences": {
	    "chicagoEnabled": true,
	    "chromeExtensionEnabled": true,
	    "menuBarEnabled": false,
	    "quickEntryShortcut": "off"
	  }
	}
EOF

defaults_write com.apple.dt.DeviceKit alwaysSimulateHardwareKeyboard -bool true # Turn on "Simulate hardware keyboard by default" in Device Hub

defaults_write com.apple.dt.Xcode IDEBuildLocationStyle -string "Custom"
defaults_write com.apple.dt.Xcode IDECustomBuildIntermediatesPath -string "Build/Intermediates.noindex"
defaults_write com.apple.dt.Xcode IDECustomBuildLocationType -string "RelativeToDerivedData"
defaults_write com.apple.dt.Xcode IDECustomBuildProductsPath -string "Build/Products"
defaults_write com.apple.dt.Xcode IDECustomDerivedDataLocation -string "DerivedData"

defaults_write com.apple.Safari NSUserKeyEquivalents -dict-add "Close Web Inspector" "\$@i" # Map "Close Web Inspector" keyboard shortcut to ⇧⌘I
defaults_write com.apple.Safari NSUserKeyEquivalents -dict-add "Show Web Inspector" "\$@i"  # Map "Show Web Inspector" keyboard shortcut to ⇧⌘I
defaults_write com.apple.Safari UserStyleSheetLocationURLString -string "${SCRIPT_DIR}/safari/user-styles.css"

defaults_write com.canva.affinity com.canva.affinity.scheme.uimode -int 2 # Set UI mode to "Default OS"
defaults_write com.canva.affinity com.canva.affinity.HomeScreenShowOnStartUp -bool false

defaults_write com.colliderli.iina actionAfterLaunch -int 2
defaults_write com.colliderli.iina controlBarToolbarButtons -array 6 0
defaults_write com.colliderli.iina enableOSD -bool false
defaults_write com.colliderli.iina oscPosition -int 2
defaults_write com.colliderli.iina pauseWhenOpen -bool true
defaults_write com.colliderli.iina quitWhenNoOpenedWindow -bool true
defaults_write com.colliderli.iina screenShotFolder -string "~/Downloads"
defaults_write com.colliderli.iina SUAutomaticallyUpdate -bool true
defaults_write com.colliderli.iina SUEnableAutomaticChecks -bool true
defaults_write com.colliderli.iina themeMaterial -int 4

readonly -a iina_types=(
  com.adobe.flash.video
  com.apple.coreaudio-format
  com.apple.m4a-audio
  com.apple.m4v-video
  com.apple.protected-mpeg-4-audio-b
  com.apple.quicktime-movie
  com.microsoft.advanced-systems-format
  com.microsoft.waveform-audio
  com.microsoft.windows-media-wma
  com.microsoft.windows-media-wmv
  com.real.realaudio
  com.real.realmedia
  com.real.realmedia-vbr
  io.iina.ape
  io.iina.divx
  io.iina.mka
  io.iina.mkv
  io.iina.vob
  io.iina.wv
  org.smpte.mxf
  org.webmproject.webm
  org.xiph.flac
  org.xiph.ogg-audio
  org.xiph.ogv
  public.3gpp
  public.3gpp2
  public.aac-audio
  public.ac3-audio
  public.aiff-audio
  public.avchd-mpeg-2-transport-stream
  public.avi
  public.dv-movie
  public.m3u-playlist
  public.mp3
  public.mpeg
  public.mpeg-4
  public.pls-playlist
)

for iina_type in "${iina_types[@]}"; do
  utiluti type set "${iina_type}" com.colliderli.iina
done

quit_app com.figma.Desktop
apply_json_values "${HOME}/Library/Application Support/Figma/settings.json" '{"showFigmaInMenuBar": false}'

defaults_write com.google.Chrome GenAILocalFoundationalModelSettings -int 1 # Turn off "On-device AI"
defaults_write com.google.Chrome LensOverlaySettings -int 1
defaults_write com.google.Chrome NSUserKeyEquivalents -dict-add "Always Show Bookmarks Bar" "\U0000" # Remove keyboard shortcut for "Always Show Bookmarks Bar"
defaults_write com.google.Chrome NSUserKeyEquivalents -dict-add "Developer Tools" "\$@i"             # Map "Developer Tools" keyboard shortcut to ⇧⌘I
defaults_write com.google.Chrome NSUserKeyEquivalents -dict-add "Email Link" "\U0000"                # Remove keyboard shortcut for "Email Link" (conflicts with ⇧⌘I)
defaults_write com.google.Chrome NSUserKeyEquivalents -dict-add "New Tab to the Right" "@t"          # Map "New Tab to the Right" keyboard shortcut to ⌘T
defaults_write com.google.Chrome NSUserKeyEquivalents -dict-add "New tab" "\U0000"                   # Remove keyboard shortcut for "New tab" (conflicts with ⌘T)
defaults_write com.google.Chrome NSUserKeyEquivalents -dict-add "Search Tabs…" "\$@f"                # Map "Search Tabs…" keyboard shortcut to ⇧⌘F
defaults_write com.google.Chrome PrivacySandboxAdMeasurementEnabled -bool false                      # Turn off "Ads measurement"
defaults_write com.google.Chrome PrivacySandboxAdTopicsEnabled -bool false                           # Turn off "Ad topics"
defaults_write com.google.Chrome PrivacySandboxSiteEnabledAdsEnabled -bool false                     # Turn off "Site-suggested ads"
defaults_write com.google.Chrome SearchContentSharingSettings -int 1
defaults_write com.google.Chrome UrlKeyedAnonymizedDataCollectionEnabled -bool false # Turn off "Make searches and browsing better"

if initialize_app com.google.Chrome "${HOME}/Library/Application Support/Google/Chrome/Default/Preferences"; then
  apply_json_values "${HOME}/Library/Application Support/Google/Chrome/Local State" '{"glic": {"launcher_enabled": false, "launcher_hotkey": "Alt+G"}}' # Turn off "Show Gemini in Mac menu bar" and set Gemini "Keyboard shortcut" to ⌥G
  apply_json_values "${HOME}/Library/Application Support/Google/Chrome/Default/Preferences" '{"glic": {"pinned_to_tabstrip": false}}'                   # Turn off "Show Gemini at the top of the browser"
fi

quit_app com.google.GeminiMacOS
defaults_write com.google.GeminiMacOS dockPinningPromptPermanentlyDismissed -bool true
defaults_write com.google.GeminiMacOS.shareddata com.google.Gemini.appshotShortcutMode -string "none"
defaults_write com.google.GeminiMacOS.shareddata com.google.Gemini.fullChatShortcutMode -string "none"
defaults_write com.google.GeminiMacOS.shareddata com.google.Gemini.miniChatShortcutMode -string "none"
defaults_write com.google.GeminiMacOS.shareddata com.google.Gemini.screenshotFullChatShortcutMode -string "none"
defaults_write com.google.GeminiMacOS.shareddata com.google.Gemini.streamToCursorHoldShortcutMode -string "none"
defaults_write com.google.GeminiMacOS.shareddata com.google.Gemini.streamToCursorStartStopShortcutMode -string "none"
defaults_write com.google.GeminiMacOS.shareddata loginItemEnabled -bool false
defaults_write com.google.GeminiMacOS.shareddata statusBar_showInMenuBar -bool false
defaults_write com.google.GeminiMacOS.shareddata updater.autoUpdateEnabled -bool false

defaults_write com.kamranahmed.tinyhand interactKey -string "off"
defaults_write com.kamranahmed.tinyhand loginItemSetUp -bool true
defaults_write com.kamranahmed.tinyhand shortcut.toggle -dict display -string "⌃⌥⇧⌘H" keyCode -int 4 modifiers -int 6912
defaults_write com.kamranahmed.tinyhand showToolbar -bool false

if initialize_app com.kyome.Neo.RunCat "${HOME}/Library/Containers/com.kyome.Neo.RunCat"; then
  install_runcat_runners "${SCRIPT_DIR}/runcat"
  defaults_write com.kyome.Neo.RunCat HAS_SHOWN_ONBOARDING -bool true
  defaults_write com.kyome.Neo.RunCat NOTIFIES_NEW_RUNNERS -bool false
  defaults_write com.kyome.Neo.RunCat RUNNER_ID -string "EC7ED224-A337-428E-8A41-E130FE40DAFD" # Sisyphus (custom runner)
  defaults_write_json_data com.kyome.Neo.RunCat SYSTEM_METRICS_CONFIGURATION '{"monitorsBattery":false,"monitorsMemory":true,"monitorsNetwork":true,"monitorsStorage":false}'
fi

defaults_write com.lwouis.alt-tab-macos "NSStatusItem VisibleCC Item-0" -int 0
defaults_write com.lwouis.alt-tab-macos appearanceStyle -int 2      # Set appearance to "Titles"
defaults_write com.lwouis.alt-tab-macos appearanceVisibility -int 1 # Set appearance visibility to "High"
defaults_write com.lwouis.alt-tab-macos hideAppBadges -bool true
defaults_write com.lwouis.alt-tab-macos hideSpaceNumberLabels -bool true
defaults_write com.lwouis.alt-tab-macos hideStatusIcons -bool true
defaults_write com.lwouis.alt-tab-macos windowDisplayDelay -int 0

utiluti type set com.microsoft.typescript com.microsoft.VSCode
utiluti type set dyn.ah62d4rv4ge8043d2 com.microsoft.VSCode # .mdx (no app declares a UTI for it)
utiluti type set net.daringfireball.markdown com.microsoft.VSCode
utiluti type set public.css com.microsoft.VSCode
utiluti type set public.json com.microsoft.VSCode
utiluti type set public.mpeg-2-transport-stream com.microsoft.VSCode
utiluti type set public.svg-image com.google.Chrome
utiluti type set public.yaml com.microsoft.VSCode

quit_app com.openai.codex
set_toml_value "${HOME}/.codex/config.toml" desktop mac-menu-bar-enabled false

defaults_write com.peetzweg.opensidecar.mac lowlatency -bool false

defaults_write com.superultra.Homerow auto-activate-mission-control -bool false
defaults_write com.superultra.Homerow chain-clicks -bool true
defaults_write com.superultra.Homerow non-search-shortcut -string "⌥⇧Space"
defaults_write com.superultra.Homerow scroll-shortcut -string ""
defaults_write com.superultra.Homerow show-menubar-icon -bool false

if initialize_app me.damir.dropover-mac "${HOME}/Library/Containers/me.damir.dropover-mac"; then
  defaults_write me.damir.dropover-mac NotchDragEnabled -bool false
  defaults_write me.damir.dropover-mac OnlineFeaturesDisabled -bool true
  defaults_write me.damir.dropover-mac PrefersHiddenStatusItem -bool true
  defaults_write me.damir.dropover-mac RegisteredKeyboardActionIdentifiers -array
  defaults_write me.damir.dropover-mac ShakeGestureDisabled -bool true
  defaults_write me.damir.dropover-mac ShelfTriggerModifierKey -string "command"
fi

defaults_write org.hammerspoon.Hammerspoon HSUploadCrashData -bool false
defaults_write org.hammerspoon.Hammerspoon MJShowMenuIconKey -bool false
defaults_write org.hammerspoon.Hammerspoon SUAutomaticallyUpdate -bool true
defaults_write org.hammerspoon.Hammerspoon SUEnableAutomaticChecks -bool true

defaults_write org.mozilla.firefox NSUserKeyEquivalents -dict-add "Eyedropper" "\$@c"          # Map "Eyedropper" keyboard shortcut to ⇧⌘C
defaults_write org.mozilla.firefox NSUserKeyEquivalents -dict-add "Web Developer Tools" "\$@i" # Map "Web Developer Tools" keyboard shortcut to ⇧⌘I

defaults_write pl.maketheweb.cleanshotx afterScreenshotActions -array -int 1   # Copy file to clipboard (no Quick Access Overlay)
defaults_write pl.maketheweb.cleanshotx afterVideoActions -array -int 1 -int 2 # Copy file to clipboard and save (no Quick Access Overlay)
defaults_write pl.maketheweb.cleanshotx annotateAlwaysOnTop -bool true
defaults_write pl.maketheweb.cleanshotx dimScreenWhileRecording -bool false
defaults_write pl.maketheweb.cleanshotx doNotDisturbWhileRecording -bool true
defaults_write pl.maketheweb.cleanshotx exportPath -string "${HOME}/Downloads"
defaults_write pl.maketheweb.cleanshotx freezeScreen -bool true
defaults_write pl.maketheweb.cleanshotx keyboardOverlaySize -int 27
defaults_write pl.maketheweb.cleanshotx LAVAannotateSave -bool true # Clear "Save" shortcut
defaults_write pl.maketheweb.cleanshotx LAVAtakeAllInOne -bool true # Clear "All-In-One" shortcut
defaults_write pl.maketheweb.cleanshotx rememberRecordingArea -bool false
defaults_write pl.maketheweb.cleanshotx screenshotSound -int 3
defaults_write pl.maketheweb.cleanshotx showMenubarIcon -bool false
defaults_write pl.maketheweb.cleanshotx SUAutomaticallyUpdate -bool true
defaults_write pl.maketheweb.cleanshotx SUEnableAutomaticChecks -bool true
defaults_write pl.maketheweb.cleanshotx videoFPS -int 30
defaults_write_json_data pl.maketheweb.cleanshotx LAVAannotateLastTaken '{"carbonKey":20,"carbonModifiers":768}' # Set "Annotate Last Screenshot" shortcut to ⇧⌘3
defaults_write_json_data pl.maketheweb.cleanshotx LAVAannotateSaveAs '{"carbonKey":1,"carbonModifiers":256}'     # Set "Save as" shortcut to ⌘S
defaults_write_json_data pl.maketheweb.cleanshotx LAVAqaoRestore '{"carbonKey":22,"carbonModifiers":768}'        # Set "Open Capture History" shortcut to ⇧⌘6
defaults_write_json_data pl.maketheweb.cleanshotx LAVArecordVideo '{"carbonKey":23,"carbonModifiers":768}'       # Set "Record Screen / Stop Recording" shortcut to ⇧⌘5
defaults_write_json_data pl.maketheweb.cleanshotx LAVAtakeArea '{"carbonKey":19,"carbonModifiers":768}'          # Set "Capture Area" shortcut to ⇧⌘2
defaults_write_json_data pl.maketheweb.cleanshotx LAVAtakeFullscreen '{"carbonKey":18,"carbonModifiers":768}'    # Set "Capture Fullscreen" shortcut to ⇧⌘1
defaults_write_json_data pl.maketheweb.cleanshotx LAVAtakeOCR '{"carbonKey":21,"carbonModifiers":768}'           # Set "Capture Text" shortcut to ⇧⌘4

# ======================================================================================================================
# Finalization
# ======================================================================================================================

log --info "Setup completed"
print "\nRestart your computer for all changes to take effect."
