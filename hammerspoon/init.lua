local modules = {}

local utils = require("utils")
local settings = {
  numberOfSpaces = 3,
  screenTopOffset = 0, -- -8,
  windowPadding = 0,   -- 8,
  splitRatios = { 0.5, 0.3, 0.7 },
  hyperKey = { "control", "option", "shift", "command" }
}

hs.autoLaunch(true)
hs.hotkey.setLogLevel("error")
hs.logger.setGlobalLogLevel("error")
hs.window.animationDuration = 0

-- hs.window.filter can call watcher:start() after the target process has exited; element() is then nil and
-- uielement.lua throws "attempt to index a nil value". Must be patched before any window filter is created.
local uielementWatcherMetatable = hs.getObjectMetatable("hs.uielement.watcher")
local originalUIElementWatcherStart = uielementWatcherMetatable.start

uielementWatcherMetatable.start = function(self, events)
  if not self:element() then
    return self
  end

  return originalUIElementWatcherStart(self, events)
end

utils.createSpaces(settings.numberOfSpaces)

hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --efficiency AutoLaunchCoreEQ")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --efficiency BatteryWarning")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --normal-priority ClickSoundEffects")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --normal-priority FloatingMenuBar")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --normal-priority FocusFollowsMouse")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background HideMenuBarItems")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --normal-priority LineDeleteShim")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --normal-priority RightCommandHotkeys")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --normal-priority ScrollToZoom")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background SpaceIndicator")
hs.execute("${HOME}/.dotfiles/utils/run_util.sh --background --normal-priority SwitchToSpace")

modules.unlockSound = require("modules/unlock_sound").init()
-- modules.restartDockOnWake = require("modules/restart_dock_on_wake").init()
modules.systemHotkeys = require("modules/system_hotkeys").init({
  focusDock = { modifiers = settings.hyperKey, key = "/" },
  toggleLaunchpad = { modifiers = settings.hyperKey, key = "l" },
  toggleMissionControl = { modifiers = settings.hyperKey, key = "space" },
  toggleAppExpose = { modifiers = settings.hyperKey, key = "down" },
  toggleShowDesktop = { modifiers = settings.hyperKey, key = "up" },
  toggleNotificationCenter = { modifiers = settings.hyperKey, key = "n" },
  toggleControlCenter = { modifiers = settings.hyperKey, key = "i" }
})
modules.switchToSpace = require("modules/switch_to_space").init({
  left = { modifiers = settings.hyperKey, key = "o" },
  right = { modifiers = settings.hyperKey, key = "p" },
  index = {
    modifiers = settings.hyperKey,
    maximumSpaces = 9 -- Handle full screen spaces in addition to `settings.numberOfSpaces`.
  }
})
-- modules.adjustNewWindowPosition = require("modules/adjust_new_window_position").init({
--   topOffset = settings.screenTopOffset,
--   padding = settings.windowPadding
-- })
modules.positionWindow = require("modules/position_window").init({
  topOffset = settings.screenTopOffset,
  padding = settings.windowPadding,
  splitRatios = settings.splitRatios,
  hotkeys = {
    center = { modifiers = { "option", "command" }, key = "space" },
    centerSmall = { modifiers = { "option", "command" }, key = "u" },
    centerMedium = { modifiers = { "option", "command" }, key = "i" },
    centerLarge = { modifiers = { "option", "command" }, key = "o" },
    left = { modifiers = { "option", "command" }, key = "l" },
    right = { modifiers = { "option", "command" }, key = "'" }
  }
})
modules.tileWindow = require("modules/tile_window").init({
  topOffset = settings.screenTopOffset,
  padding = settings.windowPadding,
  splitRatios = settings.splitRatios,
  initialNumberOfStackedWindows = 1,
  hotkeys = {
    tileLeft = { modifiers = { "option", "shift", "command" }, key = "l" },
    tileRight = { modifiers = { "option", "shift", "command" }, key = "'" },
    increaseStackSize = { modifiers = { "option", "shift", "command" }, key = "=" },
    decreaseStackSize = { modifiers = { "option", "shift", "command" }, key = "-" },
    promoteWindowToMain = { modifiers = { "option", "shift", "command" }, key = "return" },
    promoteWindow = { modifiers = { "option", "shift", "command" }, key = "p" },
    demoteWindow = { modifiers = { "option", "shift", "command" }, key = ";" },
    floatWindow = { modifiers = { "option", "shift", "command" }, key = "f" },
    stopTiling = { modifiers = { "option", "shift", "command" }, key = "space" }
  },
  excludeApps = { "Activity Monitor", "CleanShot X", "Console", "Device Hub", "Ghostty", "Hammerspoon", "System Settings" }
})
modules.moveAndResizeWindow = require("modules/move_and_resize_window").init({
  topOffset = settings.screenTopOffset,
  padding = settings.windowPadding,
  moveModifiers = { "alt", "cmd" },
  resizeModifiers = { "alt", "shift", "cmd" },
  excludeApps = { "Figma" }
})
modules.moveWindowToSpace = require("modules/move_window_to_space").init({
  left = { modifiers = { "option", "command" }, key = "left" },
  right = { modifiers = { "option", "command" }, key = "right" },
  index = { modifiers = { "option", "command" }, maximumSpaces = settings.numberOfSpaces }
})
modules.moveWindowToScreen = require("modules/move_window_to_screen").init({
  topOffset = settings.screenTopOffset,
  padding = settings.windowPadding,
  hotkeys = {
    moveOneScreenNorth = { modifiers = { "option", "command" }, key = "up" },
    moveOneScreenSouth = { modifiers = { "option", "command" }, key = "down" },
    moveOneScreenEast = { modifiers = { "option", "shift", "command" }, key = "right" },
    moveOneScreenWest = { modifiers = { "option", "shift", "command" }, key = "left" }
  }
})
modules.focusWindow = require("modules/focus_window").init({
  hotkeys = {
    frontmost = { modifiers = { "shift", "command" }, key = "return" },
    left = { modifiers = settings.hyperKey, key = "[" },
    right = { modifiers = settings.hyperKey, key = "]" }
  },
  excludeWindowTitles = { "Picture-in-picture" }
})
modules.killHelpersOnQuit = require("modules/kill_helpers_on_quit").init({
  { appName = "Figma", processToKill = "figma_agent" }
})

hs.shutdownCallback = function()
  for _, module in pairs(modules) do
    if type(module.cleanup) == "function" then
      module.cleanup()
    end
  end
end

utils.playAlert(1, "Blow")
