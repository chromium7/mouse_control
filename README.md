# Mouse Control

A tiny menu-bar replacement for Logi Options, for the MX Master 2S over Bluetooth.
It talks to the mouse directly with Logitech's HID++ 2.0 protocol.

- Remap wheel click, back, forward, thumb button and the button below the wheel
- Thumb-button gestures (hold + move up/down/left/right)
- Pointer speed (DPI 200–4000)
- Scroll wheel direction independent of the trackpad (done in the mouse firmware), optional smooth scrolling
- SmartShift on/off and sensitivity
- Thumb wheel direction and speed
- Battery level in the menu

## Install

    ./install.sh      # builds, copies to ~/Applications, starts it

On first launch it adds a LaunchAgent (`~/Library/LaunchAgents/local.mousecontrol.plist`)
so it starts at login and restarts if it crashes. It stays in the menu bar and re-applies
the settings whenever the mouse connects or wakes up.

Grant **Accessibility** to Mouse Control (System Settings → Privacy & Security) — needed for
button actions and the thumb-wheel settings. The build is ad-hoc signed, so after every
rebuild macOS forgets that permission: remove Mouse Control from the list and add it again.

Settings live in `~/Library/Application Support/MouseControl/config.json`.

## Uninstall

    osascript -e 'quit app id "local.mousecontrol"'
    rm -rf ~/Applications/MouseControl.app ~/Library/LaunchAgents/local.mousecontrol.plist \
           ~/Library/Application\ Support/MouseControl
