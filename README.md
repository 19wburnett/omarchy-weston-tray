# System Tray (Dropdown Flyout) — `weston.tray`

A Windows-style system tray for the [Omarchy](https://github.com/omacom/omarchy) bar. Instead of the stock tray expanding inline in the bar, hidden tray icons and tray-section widgets collect behind a single chevron and open in a drop-down card **below** the bar.

![The tray flyout open below the bar: hidden app icons in a grid, tray-section widgets in a row beneath them](preview-flyout.png)

## What it does

- The bar shows one chevron. Pinned tray icons stay on the bar as usual.
- Hovering (or clicking) the chevron opens a flyout card directly under the bar with:
  - every hidden StatusNotifier icon in a grid — click to activate, right-click for the app's menu;
  - the widgets you dragged into the bar's **tray section** (hardware monitor, Tailscale, Superwhisper, …) in a row underneath.
- Panels and menus opened from inside the flyout appear **below the flyout card**, centred under the widget/icon you used — never covering the card.
- Right-clicking the chevron opens the tray manager (pin / unpin / hide icons).
- Hovering away from both the chevron and the card closes the flyout (with a short grace period so you can cross the gap); clicking the chevron toggles it and keeps it closed until the pointer leaves and returns.

![A hardware-monitor panel opened from the flyout, hanging below the flyout card instead of covering it](preview-panel.png)

## Install

With the Omarchy plugin helper:

```sh
omarchy plugin add https://github.com/19wburnett/omarchy-weston-tray
```

Then swap the stock tray for this one in `~/.config/omarchy/shell.json`: change the tray entry's `"id"` from `"omarchy.tray"` to `"weston.tray"`, keeping its `pinned`/`hidden` settings:

```json
{
  "id": "weston.tray",
  "pinned": [],
  "hidden": ["chrome_status_icon_1"]
}
```

Widgets in `bar.layout.tray` stay exactly as they are — they now live in the flyout instead of expanding on the bar. Restart the shell to apply:

```sh
omarchy restart shell
```

Manual install works too: clone this repo into `~/.config/omarchy/plugins/weston.tray` and do the same `shell.json` swap.

Update later with `omarchy plugin update weston.tray`. To uninstall, swap the id back to `"omarchy.tray"`, run `omarchy plugin remove weston.tray`, and restart the shell.

## Notes

- This is a fork of Omarchy's built-in `omarchy.tray` widget; all changes are in `Tray.qml` (`TrayModel.js` is unchanged upstream code).
- Dependencies: none beyond Omarchy itself — only the shell's built-in Quickshell bar-widget APIs, the same ones the stock tray uses.
- The flyout is a full-screen layer window with everything but the card click-through, so tray-section widgets keep working as ordinary bar widgets. Their panels normally anchor to the bar's edge; hosted in the flyout, they receive a small forwarding `bar` shim whose `barSizeFor()` reports the flyout card's far edge — that's what makes their panels hang below the card. Tray icon menus get the same treatment via a synthetic anchor on the card's bottom edge.
- Developed and tested with a top bar. The positioning math covers the other bar edges, but panels-below-the-card is exercised on top.
- One known degradation: while dragging a widget toward the tray section, the inline drop outline isn't drawn (the flyout lives in its own window and has no rectangle in the bar). Dragging itself works as before.

## Credits & license

Based on `omarchy.tray` from [Omarchy](https://github.com/omacom/omarchy). MIT licensed — see [LICENSE](LICENSE).
