#!/usr/bin/osascript

# @raycast.title Copy File Path
# @raycast.packageName Finder
# @raycast.icon icons/finder.png
# @raycast.argument1 { "type": "dropdown", "placeholder": "Path Format", "data": [{"title": "Relative to Home", "value": "relative"}, {"title": "Absolute", "value": "absolute"}] }
# @raycast.mode silent
# @raycast.schemaVersion 1

on run argv
  set pathFormat to item 1 of argv

  tell application "Finder"
    if not frontmost or not (exists front window) or ¬
      class of front window is not Finder window or collapsed of front window then
      return "No focused Finder window"
    end if

    set selectedItems to selection as list

    if selectedItems is {} then
      set itemPath to POSIX path of (target of front window as alias)
    else
      set itemPath to POSIX path of (first item of selectedItems as alias)
    end if
  end tell

  if pathFormat is "relative" then
    set homePath to POSIX path of (path to home folder)

    if itemPath starts with homePath then
      set itemPath to "~" & text (length of homePath) thru -1 of itemPath
    end if
  end if

  set the clipboard to itemPath

  return "Copied to clipboard"
end run
