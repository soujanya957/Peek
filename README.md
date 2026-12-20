# Peek

A macOS menu-bar app for a Vial-flashed Corne keyboard. Hold a key and Peek shows your current layer as an on-screen overlay. Keys light up as you press them.

![Peek showing the base layer](docs/base.png)

| Symbols | Media |
|---|---|
| ![Symbols layer](docs/symbols.png) | ![Media layer](docs/media.png) |
| **Fun** (launcher actions) | **Go** (AeroSpace workspaces) |
| ![Fun layer](docs/fun.png) | ![Go layer](docs/go.png) |

## Build and install

Requires macOS 14+ on Apple silicon and the Xcode command-line tools (`xcode-select --install`).

```sh
./build.sh
```

This builds `Peek.app`, copies it to `/Applications` and launches it. Look for the keyboard icon in the menu bar. If keys don't register, allow Peek in System Settings → Privacy & Security → Input Monitoring. Peek pauses itself while Vial is open.

## Edit the layout

**Keymap (what each key types):** edit it in [Vial](https://get.vial.today). Peek reads the keymap from the keyboard, so it picks up your changes on its own.

You can also back up and restore the keymap from the command line. Quit Peek and Vial first:

```sh
swiftc tools/keymap.swift -o build/keymap
build/keymap dump  keymaps/my-layout.json   # save every layer
build/keymap write keymaps/my-layout.json   # write back only the changed keys
```

**Layer names and launcher keys:** edit `~/.config/peek/launcher.json`. Launcher keys are left empty on the keyboard, and Peek runs an action when you press one:

```json
{
  "layer": 5,
  "names": { "0": "Base", "1": "Symbols", "5": "Launcher" },
  "keys": [
    { "key": "g", "label": "Ghostty", "app": "Ghostty" },
    { "key": "h", "label": "GitHub", "url": "https://github.com" },
    { "key": "x", "label": "Snip", "shell": "screencapture -ic" }
  ]
}
```

`key` is the letter that position types on the base layer. The full set of options is documented at the top of `Sources/Launcher.swift`. Restart Peek after editing.
