# How HideGlass hides icons on macOS 27: the model

Everything here was measured on macOS 27.2 (MacBook Air, 1440 × 900 pt; also a 1920 × 1080
external screen). Each rule says how it was checked. Code may only rely on rules marked
**verified**; anything else must be measured before it is used.

## The menu bar

- **M1 (verified).** All status items are drawn by one system process, MenuBarAgent. An app
  can only set its own item's width (`length`), content, and whether it is enabled. There is
  no API to move or hide another app's item.
- **M2 (verified).** Items are laid out right to left by their stored order. The order is
  stored by the system (not in the app's defaults) and survives relaunches. A new item's
  first place comes from `NSStatusItem Preferred Position <autosaveName>` (distance from the
  screen's right edge); after that the user's ⌘-drags win.
- **M3 (verified).** Hiding an item with `isVisible = false` and showing it again puts it
  at the far left: it loses its place. *(t9: ZP hide/show → leftmost.)*
- **M4 (verified).** An item wider than about half the screen is **refused**: not drawn,
  takes no space, neighbours lay out as if it weren't there. Set back to a normal width, it
  returns to its old place. *(1440 pt screen: refused from ~705 pt; rej test: ZB 10000 →
  gone, ZA/ZC close up; ZB back to 40 → same place, also after length 0.)*
- **M5 (verified).** When items don't fit next to the frontmost app's menus, they overflow,
  starting from the leftmost one, in strict order: once one overflows, everything to its
  left does too. *(t5 runs.)*
- **M6 (verified, threshold approximate).** Overflowing items are lined up left of macOS's
  own « button ("Show Hidden Menu Bar Items"). One whose left side would land left of about
  x = 130 is dropped: not drawn, not in the accessibility tree. **If every overflowing item
  is dropped, there is no «.** *(8 data points, threshold 130 ± 10.)*
- **M7 (verified).** Clicking « shows the overflowing items in place of the app's menus.
  That is Apple's behaviour, not ours.
- **M8 (verified).** Every width change and every overflow in/out is animated by the
  system. Items coming back from overflow slide in from the left. An app can't change that.
- **M9 (verified).** Each item gets about 8 pt of system padding on each side; a length-0
  item still takes ~16 pt (+2).
- **M10 (verified).** A new item's preferred position is a number on the same scale as every
  item's order (bigger = further left). The user's drags change an item's number, but the
  new number isn't stored anywhere an app can read. It can be found by bisection with tiny
  probe items (each with a fresh autosave name, or the system reuses the old place): the
  smallest number that lands left of ‹ is right next to it. *(16 probes, ~2.5 s.)*
- **M11 (verified).** With two displays (Mac + Sidecar) every menu bar shows all items,
  each laid out on its own with the same lengths; an app's item windows live on the active
  display and move with it. Each display shows the menus of the app frontmost on it (they
  can differ: Firefox on the Mac, Claude on Sidecar). ‹ is the same distance from the right
  edge on both (990 on 1440, 685 on 1135: 450 each).
- **M12 (verified).** When the icons that are shown don't all fit beside the frontmost
  app's menus, macOS puts the extra ones into « (VS Code, 9 icons shown). Not fixable.
- **M13 (verified).** M4 is decided **per display**, by that display's own width. *(perdisp
  test, 2026-12-09: an item right of ‹ at 600 pt was drawn on the 1440 Mac, refused on the
  1135 Sidecar; at 500 pt drawn on both.)* So an item between ½ narrow and ½ wide exists on
  the wide display only.
- **M14 (verified).** The stored order (M2) belongs to the app copy, not the bundle ID:
  after renaming HidGlass.app → HideGlass.app (same bundle ID, same defaults) every item was
  placed fresh from its preferred position. ‹'s number (450) was stale, so ‹ landed left of
  the edge and was hidden. Fix: when the app's path changes, ‹ gets a fresh autosave name
  with the pad's number − 0.0001 (verified: back at x 990, right next to the pad).
- **M15 (verified; the fix is a hypothesis).** ⌘-dragging another icon from the hidden side to right of ‹ (while
  shown) renumbers ‹ but not the invisible (refused) helpers: on the next hide ‹ was left
  of the helpers and overflowed with the icons, the pad still showed. *(2026-12-09, timer
  icon dragged; log: ‹ hidden, pad shown at 785–985.)* Pad shown + ‹ hidden while hidden
  can only mean this (the pad is right of ‹ in a correct order, M5). Hypothesis H, used by
  the │ layout: items that are on screen keep their order on drags. Unverified (needs a
  real ⌘-drag).
- **M17 (verified).** Icons ⌘-dropped just right of │ land between │ and whatever blank
  helper follows it. A helper that must stay right next to │ (M13's gap) can't survive
  normal use, so the two-display fit was dropped.
- **M16 (verified).** A new item's frame and occlusion are not ready right away: for up to
  ~150 ms it reads (0, 0, w, 0) or (0, −30, …) and hidden, which looks like overflow.
  It also first shows at the far right of the bar and then slides to its place. Probes
  must wait until the frame holds still at the bar's height for 3 reads (50 ms apart,
  ≤ 1.5 s); reading earlier put helpers on the wrong side several times.

## Signals an app can read about its own items

- **S1 (verified).** The item's window `frame` equals its real place while it is shown and
  settled. Right after a width change it can still report the old origin for a while.
  It is safe to use only when `frame.width == length + 16` (what was asked for).
- **S2 (verified, not reliable).** An overflowing item's window frame (its place in the
  overflow) can stay stale for seconds. **Not used.**
- **S3 (verified).** `occlusionState.visible` is false while an item overflows; it updates
  ~30 ms after a change. It also reads false during app/Space switches and while a
  full-screen app hides the bar.
- **S4 (verified).** Whether the menu bar is on screen: the window server lists its own
  layer-24 window in `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` only while the bar
  shows. `NSMenu.menuBarVisible()` says true even when a full-screen app hides it. *(Checked
  once in each state.)*
- **S5 (unknown).** Mouse coordinates of a click inside a status item button. A filter
  based on `locationInWindow` rejected every click. **Not used.**
- **S6 (unknown).** Whether a disabled item shows the press highlight. Needs a real click.

## Layout

```
[hidden icons] [│ edge] [gap] [pad] [‹] [shown icons]      (gap: two display widths only)
```

- **│ (edge):** the boundary the user sees and drags icons across. Shown: a 5 pt line.
  Hidden: just under half the screen, so it overflows and takes every icon left of it (M5).
- **gap:** blank, disabled, must be right next to │ (two display widths only, M13). Shown:
  length 0, so the frames tell whether it is still next to │ (M17: icons dropped right of
  │ can land in between). Next to │ → both displays are fitted; not → the active one only.
  If it isn't next to │ while icons show, a fresh gap is placed by bisection with probes
  relative to │ (only the gap, never │ or ‹; result checked by frames; at most every 10
  min). Verified 2026-12-09: placed in ~3 s, both displays clean.
- **pad:** blank, disabled. Shown: length 0 (on screen, so its order is kept, M15). Hidden:
  room so │ lands left of x 130. It only has to be right of │; its right side (measured)
  decides its length.
- **‹ (arrow):** fixed size, only its glyph changes. Anywhere right of │.

Order check while shown (everything on screen, frames valid): ‹ and the pad must be right
of │. Out of order → a note in the panel saying what to drag, no hiding. The app never
moves │ (re-creating it at its stored number undid the user's arrangement and put ‹ left
of it, 2026-12-09). No probes (M16).

Hidden: `edge = W` (overflows, M5), `pad = P` (shown, blank). Every overflowing item must
be dropped (M6), so the edge's left side must land left of x ≈ 130:

    edgeLeft ≈ padLeft − 14 − (W + 16) < 130      ⇒ choose P so that padLeft ≤ W + 60

Two display widths N < X (ΔW = X − N), one set of lengths (M11, M13). Pad left on the
narrow display `s`, on the wide one `s + ΔW`. Edge = spread(N) (exists on both), gap =
spread(X) (refused on N if > N/2). On N the edge overflows left of 130, on X the gap does:

    s = min(spread(N), spread(X) − ΔW) + 74

Mac 1440 + Sidecar 1135: s = 453 (Sidecar), 758 (Mac), pad 216 on both. Costs room beside
the menus on the narrow display (453 instead of 605). If the active app needs more room
(learned, L2) or s < 200, fall back to fitting the active display only.
*(d1 test: 5 hide/show cycles recorded on both displays: hidden state clean on both.)*

(Before 2026-12-09 evening: shown = all helpers refused, invisible. That let drags
renumber ‹ past them, M15.) Shown: │ is a 2 pt line, the pad length 0: on screen, ~36 pt from the line to ‹.

## Known limits (from the rules, not fixable by the app)

- L1. A mode change is two width changes (edge, pad). The system applies them separately;
  for a moment one is applied and the other isn't. If that moment violates M6, « flashes.
- L2. The pad needs free room beside the app's menus. With very long menus (Firefox) there
  may be no room for it (or for the icons coming back): then « can show.
- L3. The slide animation (M8) stays.
- L4. The helpers are invisible while icons show, so dragging ‹ leaves them behind. Detected
  while hidden (the pad has at least 1 pt, so it always shows: a gap between pad and ‹, or
  the pad hidden even at 1 pt) and fixed by re-seating fresh helpers next to ‹ (M10).
  Also when ‹ ends up left of them (M15): while hidden, ‹ hidden but pad shown for two
  checks → everything is shown for a moment so ‹ can be found, then re-seated (~3–6 s,
  icons flash once).
- L5. Several displays: one set of lengths fits both while the gap is next to │ (M13).
  While an icon sits between │ and the gap (M17), only the active display is fitted and the
  other may show «. The pad needs room beside the menus of the app in front on each display.
- L6. Too many shown icons for the room beside an app's menus: « (M12).
