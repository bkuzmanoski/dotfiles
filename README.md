# macOS dotfiles

Scripts to automate the setup of a new macOS installation with my preferred settings and apps.

## Installation

1. **Set up Git and Xcode Command Line Tools**

   ```zsh
   git config --global user.name "Brian Kuzmanoski"
   git config --global user.email "<email address>"

   # Generate a new SSH key and add it to ssh-agent
   ssh-keygen -t ed25519 -C "<email address>"
   ssh-add ~/.ssh/id_ed25519

   # Copy the key to the clipboard
   pbcopy < ~/.ssh/id_ed25519.pub
   ```

   Associate the SSH key on your clipboard with your Github account in [Github Settings](https://github.com/settings/keys).

   You will be prompted to install Xcode Command Line Tools when you first run `git`.

2. **Clone this repository**

   ```zsh
   git clone https://github.com/bkuzmanoski/dotfiles ~/.dotfiles
   ```

3. **Run the setup script**

   Grant Terminal.app "Full Disk Access" permission (required to write to some plist files).

   ```zsh
   cd ~/.dotfiles
   ./setup.sh
   ```

   The setup script can be re-run if there are any errors.

## Manual steps

- **macOS**

  - Set up Menu Bar, Control Center, and Notification Center layouts (see reference screenshots)
  - Set up Finder favorites (see reference screenshot)

- **Apps**

  - 1Password
    - Settings
      - General → Set "Save new items in" to "Personal"
      - Security
        - Set "App unlock preset" to "Convenient"
        - Turn on "Use Universal Clipboard to copy to other devices"
        - Turn on "Hold Option to toggle revealed fields"
      - Autofill → Turn on "macOS AutoFill"
      - Developer → Turn on "Integrate with 1Password CLI"

  - Affinity
    - Set up studios: "Pixel", "Vector", "Retouching", "Colour Grading", "Compositing"
    - Settings
      - General → Document → Turn off "Reopen document(s) on startup"
      - Machine Learning Models -> Segmentation -> Install
      - Home Screen → Turn off all options

  - AltTab
    - Settings
      - Controls
        - Shortcut 1 → Trigger → Set "Hold" to "⌘"
        - Shortcut 2 → Trigger → Set "Hold" to "⌘"

  - Claude
    - Settings
      - Cowork → Turn on "Dispatch"
      - Extensions → Install Figma connector

  - CoreEQ
    - Create custom preset

  - Figma
    - Settings
      - Turn off "Rename duplicated layers"
      - Turn off "Flip objects while resizing"
      - Turn on "Invert Zoom Direction"
      - Nudge Amount… → Set "Big nudge" to 8px

  - Ghostty
    - Grant "Full Disk Access" permission

  - Google Chrome
    - Settings
      - Privacy and security → Site settings
        - Additional permissions → Web app installations → Select "Don't allow sites to install web apps on your device"
        - Additional content settings → Third-party sign-in → Select "Block sign-in prompts from identity services"
      - Search engine → Manage search engines and site search → Set "Google Web" as default search engine
      - Downloads → Turn off "Show downloads when they're complete"
    - Grant "Screen & System Audio Recording" permission

  - Hammerspoon
    - Grant "Screen & System Audio Recording" and "Full Disk Access" permissions

  - Homerow
    - Settings → Turn on "Launch on login"

  - Mail
    - Set up sidebar favorites (see reference screenshot)
    - Settings
      - Junk Mail
        - Turn on "Enable junk mail filtering"
        - Set "When junk mail arrives" to "Perform custom actions (Click Advanced to configure)"
        - Advanced → Perform the following actions → Add "Mark as Read"

  - Raycast
    - Enable Cloud Sync
    - Position window in the lower third of the screen
    - Settings
      - Review enabled extensions and commands
      - AI → API Keys → Add API keys
      - Script Commands → Add `~/.dotfiles/raycast` to "Script Folders"

  - Raycast Agents
    - Set up MCP connectors: Cloudflare, GitHub, Notion, Raycast, Sentry
    - Connect to Google Chrome
    - Settings → Remote Access → Pair iPhone

  - VS Code
    - Enable Settings Sync
    - Position Command Center in the center of the window

  - Xcode
    - Install [Additional Tools for Xcode](https://developer.apple.com/download/all/?q=additional%20tools)
