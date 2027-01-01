# Karabiner Shortcuts

Keyboard rules and two small tools for Mac users of [Karabiner-Elements](https://karabiner-elements.pqrs.org), a free macOS app that changes what keys and key combinations do. The rules make Caps Lock switch the input language, make Command+V paste plain text, and turn the top row into F1 to F12 while Globe is held.

## What It Does

- `complex_modifications/caps-lock-next-input-source.json`: Caps Lock switches to the next input source in every app, with or without other modifier keys. It does this by sending Control+Option+Space, the macOS shortcut "Select next source in Input menu".
- `complex_modifications/plain-paste-by-default.json`: Command+V pastes without formatting, and Command+Shift+V pastes with formatting. Because apps use different shortcuts for a plain paste, the rule sends each app its own shortcut when you press Command+V. Notes, TextEdit, Mail, Pages, Numbers, Keynote, Stickies, Freeform and Codex get Apple's "Paste and Match Style" shortcut (Command+Option+Shift+V). All other apps get Command+Shift+V, the plain-paste shortcut of Chrome and most Electron apps. The exceptions are ChatGPT, VS Code, Positron and Terminal, where Command+V stays a normal paste, and T3 Code, where the rule changes neither Command+V nor Command+Shift+V.
- `complex_modifications/parsec-paste.json`: in the remote desktop app Parsec, Command+V and Control+V both send one Control+V. Pasting then works on a Windows computer at the other end.
- `complex_modifications/globe-function-key-layer.json`: while Globe (Fn) is held, the brightness, Mission Control, Spotlight, dictation, keyboard light, Do Not Disturb, media and volume keys send F1 to F12. A tap on Globe alone does nothing.
- `plain-text-paste/plain-text-paste.swift`: a command-line program that pastes the clipboard without its formatting in any app with an Edit > Paste menu, also in apps without a plain-paste shortcut of their own. It replaces the clipboard with its plain text for a moment, chooses Edit > Paste in the front app and then puts the original clipboard back after 1.25 seconds. None of the four rules starts it. The section Use below says how to start it from a rule of your own.
- `caps-lock-setting-keeper/`: a launch agent for the Caps Lock rule. macOS has a setting of its own for switching the input language with Caps Lock, which gets in the way of the rule, and macOS sometimes turns it back on. At login, every five minutes and whenever the keyboard settings file changes, the agent turns it off again by setting `AppleCapsLockPressAndHoldToggleOff` to 1.

## What You Need

- macOS with Karabiner-Elements. The rules were checked with Karabiner-Elements 17.0.0.
- For the Caps Lock rule: System Settings > Keyboard > Keyboard Shortcuts > Input Sources, with "Select next source in Input menu" turned on and set to Control+Option+Space.
- For the paste helper: the Swift compiler from Xcode or the Command Line Tools (`xcode-select --install`), and Accessibility permission in System Settings > Privacy & Security > Accessibility. The helper needs it to read the menu bar of the front app and to press keys.

## Installation

Rules:

```sh
git clone https://github.com/antonchungfrantisak/Karabiner-Shortcuts.git
cd Karabiner-Shortcuts
mkdir -p ~/.config/karabiner/assets/complex_modifications
cp complex_modifications/*.json ~/.config/karabiner/assets/complex_modifications/
```

Then open Karabiner-Elements > Complex Modifications > Add predefined rule, and enable the rules you want.

Paste helper:

```sh
swiftc -O plain-text-paste/plain-text-paste.swift -o plain-text-paste/plain-text-paste
./plain-text-paste/plain-text-paste --self-test
```

The self-test prints `self-test ok`.

Caps Lock setting keeper:

1. Copy the script and make it executable:
   ```sh
   mkdir -p ~/bin
   cp caps-lock-setting-keeper/ensure-native-caps-switch-disabled.sh ~/bin/
   chmod +x ~/bin/ensure-native-caps-switch-disabled.sh
   ```
2. In `caps-lock-setting-keeper/disable-native-caps-input-switch.plist`, replace both `YOUR_USER_NAME` with your macOS user name (the output of `whoami`).
3. Load the launch agent:
   ```sh
   cp caps-lock-setting-keeper/disable-native-caps-input-switch.plist ~/Library/LaunchAgents/
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/disable-native-caps-input-switch.plist
   ```

## Use

None of the four rules starts the paste helper. To use it, add a rule of your own with a `shell_command` that runs the built program, such as `"shell_command": "/path/to/plain-text-paste"`. If Edit > Paste cannot be found, the helper presses Command+V itself and sets the Karabiner variable `plain_text_paste_bypass` to 1 for that moment. Give your rule the condition `{ "type": "variable_unless", "name": "plain_text_paste_bypass", "value": 1 }`, so that Karabiner does not catch that Command+V again.

## Limits

- The app lists of the paste rule are written into `plain-paste-by-default.json`. To change them, edit the bundle identifiers there.
- The rule has no exception for Finder, so Command+V in Finder is sent as Command+Shift+V. To keep a normal Command+V there, add `^com\\.apple\\.finder$` to both lists that hold `^com\\.openai\\.chat$`.
- The Globe layer passes two Globe shortcuts on to macOS: Globe+Control+F (fill the window) and Globe+Control+C (center it). Any other Globe shortcut you use needs its own rule in the layer.
- The paste helper looks for menus named "Edit" and "Paste". In a Mac set to another language, it falls back to Command+V.
