#!/usr/bin/osascript

# @raycast.title Copy File Path
# @raycast.packageName Finder
# @raycast.icon icons/finder.png
# @raycast.mode silent
# @raycast.schemaVersion 1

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

set the clipboard to itemPath

return "Copied to clipboard"
