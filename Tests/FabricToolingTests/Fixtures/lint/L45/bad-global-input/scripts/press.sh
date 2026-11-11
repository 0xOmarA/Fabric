#!/usr/bin/env bash
# osascript -e 'tell application "System Events" to key code 36' in a comment presses nothing.
osascript -e 'tell application "System Events" to key code 36'
osascript -e 'tell application "System Events" to click at {10, 10}'
osascript -e 'tell application "System Events" to keystroke return'
osascript -e 'tell application "System Events" to key down shift'
osascript -e 'tell application "System Events" to keystroke (ASCII character 13)'
/opt/homebrew/bin/cliclick c:10,10
