on getActiveTabs()
  tell application "Google Chrome"
    if (count windows) > 0 then
      set activeTab to active tab of front window
      set tabURL to URL of activeTab

      if tabURL is not "chrome://newtab/" then
        return {tabsData:{{tabTitle:title of activeTab, tabURL:tabURL}}, tabRefs:{activeTab}}
      end if
    end if
  end tell

  return {tabsData:{}, tabRefs:{}}
end getActiveTabs

on getAllTabs()
  set tabsData to {}
  set tabRefs to {}

  tell application "Google Chrome"
    repeat with chromeWindow in windows
      repeat with tabRef in tabs of chromeWindow
        set currentTab to contents of tabRef
        set tabURL to URL of currentTab

        if tabURL is not "chrome://newtab/" then
          set end of tabsData to {tabTitle:title of currentTab, tabURL:tabURL}
          set end of tabRefs to currentTab
        end if
      end repeat
    end repeat
  end tell

  return {tabsData:tabsData, tabRefs:tabRefs}
end getAllTabs

on closeTabs(tabRefs)
  tell application "Google Chrome"
    repeat with tabRef in tabRefs
      try
        close (contents of tabRef)
      end try
    end repeat
  end tell
end closeTabs

on formatMessageContent(tabsData)
  set messageContent to ""

  repeat with index from 1 to count of tabsData
    if index > 1 then
      set messageContent to messageContent & return & return
    end if

    set tabRecord to item index of tabsData
    set messageContent to messageContent & tabTitle of tabRecord & return & tabURL of tabRecord
  end repeat

  return messageContent
end formatMessageContent

-- When Mail is launched by the first Apple Event, it rejects scripting commands until it has finished launching (~2 s),
-- so retry only the message creation (retrying `send` could deliver twice).
on makeOutgoingMessage(messageSubject, messageContent)
  set maximumAttempts to 20

  repeat with attempt from 1 to maximumAttempts
    try
      tell application "Mail"
        return make new outgoing message with properties {subject:messageSubject, content:messageContent}
      end tell
    on error errorMessage number errorNumber
      if attempt = maximumAttempts then
        error errorMessage number errorNumber
      end if

      delay 0.5
    end try
  end repeat
end makeOutgoingMessage

on scheduleMailQuit()
  do shell script "nohup zsh -c 'sleep 10 && osascript -e \"tell application \\\"System Events\\\" to if exists process \\\"Mail\\\" then if visible of process \\\"Mail\\\" is false then tell application \\\"Mail\\\" to quit\"' >/dev/null 2>&1 &"
end scheduleMailQuit

on sendEmail(recipientAddress, messageSubject, messageContent)
  tell application "System Events"
    set mailWasRunning to exists processes where name is "Mail"
  end tell

  try
    set newMessage to makeOutgoingMessage(messageSubject, messageContent)

    tell application "Mail"
      tell newMessage
        make new to recipient with properties {address:recipientAddress}
        send
      end tell
    end tell
  on error errorMessage number errorNumber
    if not mailWasRunning then
      scheduleMailQuit()
    end if

    error errorMessage number errorNumber
  end try

  if not mailWasRunning then
    scheduleMailQuit()
  end if
end sendEmail

on run argv
  tell application "System Events"
    if not exists processes where name is "Google Chrome" then
      return
    end if
  end tell

  if count of argv < 1 then
    return "Recipient email address was not provided."
  end if

  set recipientEmail to item 1 of argv
  set activeOnly to false
  set closeSent to false

  repeat with arg in argv
    if contents of arg is "--active-only" then
      set activeOnly to true
    else if contents of arg is "--close-sent" then
      set closeSent to true
    end if
  end repeat

  if activeOnly then
    set messageSubject to "Link from Mac"
    set selectedTabs to getActiveTabs()
  else
    set messageSubject to "Links from Mac"
    set selectedTabs to getAllTabs()
  end if

  set tabCount to count of tabsData of selectedTabs

  if tabCount = 0 then
    return
  end if

  try
    sendEmail(recipientEmail, messageSubject, formatMessageContent(tabsData of selectedTabs))
  on error errorMessage
    return "Failed to send: " & errorMessage
  end try

  if closeSent then
    closeTabs(tabRefs of selectedTabs)
  end if

  if tabCount = 1 then
    return "Sent tab"
  else
    return "Sent " & tabCount & " tabs"
  end if
end run
