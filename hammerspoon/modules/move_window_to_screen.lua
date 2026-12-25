local module = {}

local utils = require("utils")
local screenGetters = {
  moveOneScreenNorth = "toNorth",
  moveOneScreenSouth = "toSouth",
  moveOneScreenEast = "toEast",
  moveOneScreenWest = "toWest"
}
local fillTolerance = 2

local bindings = {}
local topOffset, padding

local function isWithinTolerance(a, b)
  return math.abs(a - b) <= fillTolerance
end

local function fillsFrame(windowFrame, targetFrame)
  return
      isWithinTolerance(windowFrame.x, targetFrame.x) and
      isWithinTolerance(windowFrame.y, targetFrame.y) and
      isWithinTolerance(windowFrame.w, targetFrame.w) and
      isWithinTolerance(windowFrame.h, targetFrame.h)
end

local function moveWindow(getterName)
  local window = hs.window.frontmostWindow()

  if not window or window:isFullscreen() then
    return
  end

  local sourceScreen = window:screen()
  local targetScreen = sourceScreen and sourceScreen[getterName](sourceScreen, nil, true)

  if not targetScreen then
    return
  end

  local sourceScreenFrame = utils.getAdjustedScreenFrame(sourceScreen, topOffset, padding)

  if fillsFrame(window:frame(), sourceScreenFrame) then
    window:setFrame(utils.getAdjustedScreenFrame(targetScreen, topOffset, padding))
  else
    window:moveToScreen(targetScreen)
    utils.adjustWindowFrame(window, topOffset, padding)
  end
end

function module.init(config)
  if next(bindings) then
    module.cleanup()
  end

  if not config or not config.hotkeys then
    return module
  end

  for action, hotkey in pairs(config.hotkeys) do
    local getterName = screenGetters[action]

    if getterName and hotkey.modifiers and hotkey.key then
      bindings[action] = hs.hotkey.bind(hotkey.modifiers, hotkey.key, function()
        moveWindow(getterName)
      end)
    end
  end

  if next(bindings) then
    topOffset = config.topOffset or 0
    padding = config.padding or 0
  end

  return module
end

function module.cleanup()
  for _, binding in pairs(bindings) do
    binding:delete()
  end

  bindings = {}
end

return module
