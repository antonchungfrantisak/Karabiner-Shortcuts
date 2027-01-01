#!/bin/zsh

current=$(/usr/bin/defaults read com.apple.HIToolbox AppleCapsLockPressAndHoldToggleOff 2>/dev/null)

if [[ "$current" != "1" ]]; then
    /usr/bin/defaults write com.apple.HIToolbox AppleCapsLockPressAndHoldToggleOff -int 1
fi
