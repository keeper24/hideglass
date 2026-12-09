# HideGlass

Hides menu bar icons behind one arrow, for macOS 26 and 27.

<p align="center">
  <img src="docs/menubar-shown.png" alt="Menu bar with icons showing: several app icons, a thin │ line, then the arrow › and the system icons" width="800">
  <br>
  <img src="docs/menubar-hidden.png" alt="The same menu bar with icons hidden: only the arrow ‹ and the system icons are left" width="800">
</p>

<p align="center">
  <img src="docs/settings.png" alt="The HideGlass settings panel in frosted glass: show and hide buttons, a short guide to arranging icons, auto-hide and open-at-login switches, and a Quit button" width="318">
</p>

Older menu bar hiders stopped working in macOS 26: the menu bar now refuses an item wider
than about half the screen, so the old trick of one very wide separator does nothing.
HideGlass works with the new rules instead. Icons left of its │ line move into the menu
bar's overflow in a way that leaves no « button behind, so the menu bar just looks empty
there.

## Use

- **Click ‹** to show or hide the icons.
- **Hold ⌘ and drag icons across │** to choose which ones hide. Icons left of │ hide. The │
  line only shows while the icons show.
- **Right-click ‹** for settings: hide again automatically (after 3–60 s), open at login, quit.

The settings panel is the same Liquid Glass panel as
[PomoGlass](https://github.com/keeper24/pomoglass).

## Requirements

- macOS 26 (Tahoe) or later. Tested on macOS 27.
- Xcode 26 or later to build. No Xcode project is needed: the build uses `swiftc` directly.

## Build

```sh
./build.sh            # builds build/HideGlass.app
./build.sh --install  # also copies it to ~/Applications and opens it
```

## Known limits

- **Too many icons for the screen.** While the icons show, macOS puts the ones that don't
  fit behind its own « button. HideGlass can't change that.
- **Two displays of different widths** (for example a Mac with Sidecar). One set of item
  lengths has to fit both. HideGlass uses a blank helper item right next to │ for this. If
  an icon is dropped between │ and that helper, the display you are not using may show «
  until HideGlass puts the helper back in place (it checks while the icons show, at most
  every 10 minutes).
- **Apps with very long menus** (Firefox, for example) can make macOS flash « for one frame
  when the icons come back.

[MODEL.md](MODEL.md) records how the macOS 27 menu bar was measured to behave and why
HideGlass is built the way it is.

## License

MIT
