on isPanelOpen()
  tell application "System Events"
    tell process "NotificationCenter"
      try
        return exists (first UI element of scroll area 1 of group 1 of group 1 of window "Notification Center" whose role is "AXOpaqueProviderGroup")
      on error
        return false
      end try
    end tell
  end tell
end isPanelOpen

on isPanelStillOpenAfterSettling()
  repeat 5 times
    if not isPanelOpen() then
      return false
    end if

    delay 0.05
  end repeat

  return true
end isPanelStillOpenAfterSettling

on openNotificationCenter()
  tell application "System Events"
    try
      key down 63
      key down "n"
      key up "n"
      key up 63
    on error errorMessage number errorNumber
      key up "n"
      key up 63

      error errorMessage number errorNumber
    end try
  end tell
end openNotificationCenter

on isPanelOpenAfterWaiting()
  repeat 20 times
    if isPanelOpen() then
      return true
    end if

    delay 0.05
  end repeat

  return false
end isPanelOpenAfterWaiting

on dismissNotificationCenter()
  try
    if isPanelOpen() then
      tell application "System Events" to key code 53
    end if
  end try
end dismissNotificationCenter

on firstClearableUnseenNotificationIndex(notificationContainer)
  tell application "System Events"
    try
      set elementRoles to role of UI elements of notificationContainer
      set actionDescriptionsByElement to description of actions of UI elements of notificationContainer
    on error
      return 0
    end try
  end tell

  repeat with elementIndex from 1 to count of elementRoles
    if item elementIndex of elementRoles is "AXHeading" then
      return 0
    end if

    repeat with actionDescription in item elementIndex of actionDescriptionsByElement
      if contents of actionDescription is in {"Close", "Clear All"} then
        return elementIndex
      end if
    end repeat
  end repeat

  return 0
end firstClearableUnseenNotificationIndex

on clearUnseenNotifications(notificationContainer)
  set maximumPasses to 20

  repeat maximumPasses times
    set elementIndex to firstClearableUnseenNotificationIndex(notificationContainer)

    if elementIndex = 0 then
      exit repeat
    end if

    tell application "System Events"
      try
        perform (first action of UI element elementIndex of notificationContainer whose description is "Close" or description is "Clear All")
      end try
    end tell
  end repeat
end clearUnseenNotifications

on clearBanners()
  tell application "System Events"
    try
      set bannerScrollArea to scroll area 1 of group 1 of group 1 of window "Notification Center" of process "NotificationCenter"
    on error
      return
    end try
  end tell

  clearUnseenNotifications(bannerScrollArea)
end clearBanners

on didClearWithMenu(notificationScrollArea)
  tell application "System Events"
    try
      set clearMenuButton to first menu button of notificationScrollArea whose value of attribute "AXIdentifier" is "xmark"
      perform action "AXShowMenu" of clearMenuButton
    on error
      return false
    end try

    repeat 10 times
      if exists menu item "Clear All Notifications" of menu 1 of clearMenuButton then
        click menu item "Clear All Notifications" of menu 1 of clearMenuButton

        repeat 10 times
          try
            if (count of menus of clearMenuButton) = 0 then
              exit repeat
            end if
          on error
            exit repeat
          end try

          delay 0.05
        end repeat

        return true
      end if

      delay 0.05
    end repeat

    key code 53
  end tell

  return false
end didClearWithMenu

on clearSeenSection(notificationList)
  tell application "System Events"
    try
      set elementRoles to role of UI elements of notificationList
    on error
      return
    end try

    repeat with elementIndex from 1 to (count of elementRoles) - 1
      if item elementIndex of elementRoles is "AXHeading" and item (elementIndex + 1) of elementRoles is "AXButton" then
        try
          perform action "AXPress" of UI element (elementIndex + 1) of notificationList
        end try

        return
      end if
    end repeat
  end tell
end clearSeenSection

on clearAllNotifications()
  tell application "System Events"
    set notificationScrollArea to scroll area 1 of group 1 of group 1 of window "Notification Center" of process "NotificationCenter"
    set notificationList to group 1 of notificationScrollArea
  end tell

  if didClearWithMenu(notificationScrollArea) then
    return
  end if

  clearUnseenNotifications(notificationList)
  clearSeenSection(notificationList)
end clearAllNotifications

on run
  set failureMessage to missing value

  try
    if not isPanelStillOpenAfterSettling() then
      clearBanners()
      openNotificationCenter()

      if not isPanelOpenAfterWaiting() then
        error "Notification Center did not open."
      end if
    end if

    clearAllNotifications()
  on error errorMessage
    set failureMessage to "Failed to clear notifications: " & errorMessage
  end try

  dismissNotificationCenter()

  if failureMessage is not missing value then
    return failureMessage
  end if
end run
