// HideGlass: hides menu bar icons behind one arrow.
// Build: ./build.sh --install   (Xcode 26+ SDK; uses swiftc, no Xcode project)
// (Named HidGlass at first: the bundle ID, defaults, item autosave names and log file keep
//  that name, so macOS keeps ‹'s place and the settings.)
//
// Menu bar:   [hidden icons] │ ‹ [shown icons]      (│ shows only while icons show)
//   ⌘-drag icons across │ to choose. Click ‹ to show / hide. Right-click ‹ for settings
//   (same glass panel as PomoGlass).
//
// How hiding works on macOS 26+ (measured on macOS 27; why Hidden Bar stopped working):
// • The menu bar is drawn by MenuBarAgent. An item wider than about half the screen is
//   refused outright and its neighbours come back, so the old "10 000 pt separator" no
//   longer pushes anything off screen.
// • Items that don't fit move, from the left, into overflow: macOS lines them up left of
//   its own « button. An overflowing item whose left side would land near the screen's
//   left edge (x < ~130) is dropped instead. If every overflowing item is dropped, macOS
//   draws no « at all. That is the clean hide.
// • So the boundary is an item of ours, │ (the "edge"). To hide, it becomes just under half
//   the screen wide: it no longer fits and overflows with every icon left of it. If what is
//   right of it is short, │ would still land right of x 130 and « would appear, so a blank
//   "pad" right after it grows until │ lands past it. That room is where the hidden icons
//   were, so it just looks like empty menu bar.
// • While icons show, │ and the pad (length 0) stay on screen: macOS keeps the order of
//   what is on screen when icons are dragged, but renumbered ‹ past helpers that were
//   invisible (M15). No probing for positions any more, and │ is never moved by the app.
// • The pad is a separate blank, disabled item, so ‹ keeps its size and its click area. A
//   mode change sets every length at once (measured: fewer « frames than ordered steps).
// • Displays of different widths each lay the items out on their own, with the same
//   lengths. A third blank helper, the "gap", right next to │, lets one set of lengths fit
//   both (M13). Its place is only trusted when the frames show it next to │; icons dropped
//   between them (M17) make the app fit the active display only (« may show on the other,
//   L5) until it re-places the gap alone, never │ or ‹.
// • The app reads the pad's own window (frame and occlusionState) right after a change and
//   every 1.5 s, since it moves whenever icons right of it change, and re-fits it. If the
//   pad vanishes right after growing, it crowded the app's menus: how far left it may start
//   is learned per app (this session only). While icons show, the frames also tell whether
//   │ is still left of the pad and ‹.
// • A full-screen app hides the whole bar; then nothing is corrected. NSMenu.menuBarVisible()
//   can't tell; the window server's own layer-24 window being on screen can.
// • Known limit: with an app whose menus are long (Firefox), the icons coming back may not
//   fit for an instant and macOS can flash « for about one frame.
// • Hiding/showing an item (isVisible) loses its place in macOS 27, so the items are never
//   hidden; they only change width.

import SwiftUI
import AppKit
import Combine
import ServiceManagement

// MARK: - Settings

@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var autoHide: Bool { didSet { d.set(autoHide, forKey: "autoHide") } }
    @Published var autoHideSeconds: Int { didSet { d.set(autoHideSeconds, forKey: "autoHideSeconds") } }
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("HideGlass: login item: %@", error.localizedDescription)
                DispatchQueue.main.async { self.launchAtLogin = SMAppService.mainApp.status == .enabled }
            }
        }
    }

    static let secondsRange = 3...60

    private init() {
        d.register(defaults: ["autoHide": true, "autoHideSeconds": 10])
        autoHide = d.bool(forKey: "autoHide")
        autoHideSeconds = d.integer(forKey: "autoHideSeconds")
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Debug log (defaults write io.github.keeper24.hidglass debugLog -bool true):
/// ~/Library/Logs/HidGlass.log
func debugLog(_ text: @autoclosure () -> String) {
    guard UserDefaults.standard.bool(forKey: "debugLog") else { return }
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/HidGlass.log")
    let line = "\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(text())\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? Data(line.utf8).write(to: url) }
}

// MARK: - Bars
// Implements MODEL.md. Rule numbers (M4, S1, …) refer to it.

@MainActor
final class BarController: ObservableObject {
    enum Mode { case collapsed, expanded }

    @Published private(set) var mode: Mode = .collapsed
    /// Set when our items are out of order (a drag put ‹ left of │): shown in the panel.
    @Published private(set) var problem: String?
    /// Asks the app to open the panel (to show `problem`).
    var showPanel: () -> Void = {}

    /// ‹: fixed size, only its glyph changes.
    let arrow: NSStatusItem
    /// │: the boundary. Icons left of it hide. A thin line while icons show; while hidden it
    /// is just under half the screen wide, so it overflows and every icon left of it goes
    /// with it (M5).
    private var edge: NSStatusItem
    /// Blank, disabled, right of │ (anywhere right of it). Room so │ lands left of x ≈ 130
    /// while hidden (M6).
    private var pad: NSStatusItem
    /// Blank, disabled, meant to sit right next to │. Only with displays of different widths:
    /// too wide for the narrow one, so it exists on the wide one only (M13) and does │'s job
    /// there, and one set of lengths hides cleanly on both. Icons dropped right of │ can land
    /// between │ and it (M17): then it is not used (the active display is fitted, L5) until
    /// it is next to │ again. The app never moves it; it only looks.
    private var gap: NSStatusItem
    /// Whether the gap was right next to │ the last time icons showed.
    private var gapGlued: Bool {
        didSet { UserDefaults.standard.set(gapGlued, forKey: "gapGlued") }
    }
    private var severalWidths: Bool { Set(NSScreen.screens.map { Int($0.frame.width) }).count > 1 }

    private let settings = Settings.shared
    private var autoHideTimer: Timer?
    private var watchdog: Timer?
    private var checkWork: DispatchWorkItem?
    private var cancellables: Set<AnyCancellable> = []
    var isPanelOpen: () -> Bool = { false }

    /// Refused width (M4): not drawn, no room taken, place kept.
    private static let refused: CGFloat = 10_000
    /// macOS's padding around every item (M9).
    private static let itemPadding: CGFloat = 16
    /// │ while icons show.
    private static let dividerLength: CGFloat = 2

    /// Our items never leave the menu bar while icons show (pad and gap at length 0, │ as a
    /// line): only then does macOS keep their order when icons are dragged around them. While
    /// they were refused (invisible), a drag renumbered ‹ past them (M15).
    private var screen: NSScreen? { pad.button?.window?.screen ?? arrow.button?.window?.screen ?? NSScreen.screens.first }
    private var screenWidth: CGFloat { screen?.frame.width ?? 1440 }
    private func local(_ x: CGFloat) -> CGFloat { x - (screen?.frame.minX ?? 0) }
    private var fittedScreenWidth: CGFloat = 0
    /// Just under half a screen, so it overflows there but isn't refused (M4, M5).
    private static func spread(_ width: CGFloat) -> CGFloat { (width / 2 - 36).rounded(.down) }

    /// The pad's right side (what is right of it decides it; the pad's own length doesn't
    /// move it). Measured from its frame (S1), remembered per screen width.
    private var padRight: CGFloat? {
        didSet { UserDefaults.standard.set(padRight.map(Double.init), forKey: "padRight-\(Int(screenWidth))") }
    }
    /// The pad's length while hidden.
    private var padLength: CGFloat = 1
    /// How far left the pad may start beside each app's menus (learned when it didn't fit;
    /// this session only).
    private var minPadLefts: [String: CGFloat] = [:]
    private var quietUntil = Date.distantPast    // app / Space switch: items may read hidden
    private let launched = Date()

    init() {
        let d = UserDefaults.standard
        func key(_ name: String) -> String { "NSStatusItem Preferred Position \(name)" }
        // First launch: everything left of every icon, │ furthest left (bigger = further
        // left, M10), then the pad, ‹.
        if d.object(forKey: key("HidGlassPad")) == nil {
            let arrowPos = d.object(forKey: key("HidGlassArrow")) as? Double ?? 5000
            d.set(arrowPos + 0.5, forKey: key("HidGlassPad"))
        }
        for (name, pos) in [("HidGlassArrow", 5000.0), ("HidGlassBar", 5001.0)] where d.object(forKey: key(name)) == nil {
            d.set(pos, forKey: key(name))
        }
        let names = Self.helperNames(d.integer(forKey: "helperGeneration"))
        // macOS keeps the item order per app copy (M14): a renamed or moved app starts over
        // from the preferred positions, and ‹'s is stale. ‹ then gets a fresh name right of
        // the pad, where it was.
        let identity = Bundle.main.bundleURL.path
        var arrowName = d.string(forKey: "arrowName") ?? "HidGlassArrow"
        if d.string(forKey: "appIdentity") != identity, d.integer(forKey: "helperGeneration") > 0,
           let padPos = d.object(forKey: key(names.pad)) as? Double {
            d.removeObject(forKey: key(arrowName))
            arrowName = "HidGlassArrow-\(Int(Date().timeIntervalSince1970))"
            d.set(padPos - 0.0001, forKey: key(arrowName))
            d.set(arrowName, forKey: "arrowName")
        }
        d.set(identity, forKey: "appIdentity")
        arrow = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        arrow.autosaveName = arrowName
        arrow.behavior = []
        if d.object(forKey: key(names.gap)) == nil, let edgePos = d.object(forKey: key(names.edge)) as? Double {
            d.set(edgePos - 0.001, forKey: key(names.gap))             // right after │
        }
        gapGlued = d.bool(forKey: "gapGlued")
        pad = Self.makeHelper(names.pad)
        gap = Self.makeHelper(d.string(forKey: "gapName") ?? names.gap)
        edge = Self.makeHelper(names.edge, divider: true)

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let w = note.object as? NSWindow,
                      w === self.arrow.button?.window || w === self.pad.button?.window else { return }
                self.scheduleCheck()
            }
        }
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.padRight = Self.recallPadRight(self.screenWidth)
                self.apply()
            }
        }
        let wc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            wc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.quietUntil = Date().addingTimeInterval(1.5)
                    if self.mode == .collapsed { self.refit() }      // another app's menus
                }
            }
        }
        watchdog = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.checkWork == nil else { return }
                self.check()
            }
        }
        settings.$autoHide.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.restartAutoHide() }
        }.store(in: &cancellables)

        padRight = Self.recallPadRight(screenWidth)
        updateArrowGlyph()
        apply()
    }

    private static func helperNames(_ generation: Int) -> (pad: String, gap: String, edge: String) {
        generation == 0 ? ("HidGlassPad", "HidGlassGap", "HidGlassBar")
            : ("HidGlassPad-\(generation)", "HidGlassGap-\(generation)", "HidGlassBar-\(generation)")
    }

    private static func makeHelper(_ name: String, divider: Bool = false) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: Self.refused)
        item.autosaveName = name
        item.behavior = []
        item.button?.isEnabled = false
        if divider {
            item.button?.image = Self.dividerImage
            item.button?.imagePosition = .imageOnly
            item.button?.setAccessibilityLabel("Menu bar icons left of this line hide")
        } else {
            item.button?.setAccessibilityElement(false)
        }
        return item
    }

    private static let dividerImage: NSImage = {
        let image = NSImage(size: NSSize(width: 2, height: 16), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 0.5, y: 1, width: 1.2, height: 14), xRadius: 0.6, yRadius: 0.6).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()

    private static func recallPadRight(_ width: CGFloat) -> CGFloat? {
        let d = UserDefaults.standard
        let v = d.object(forKey: "padRight-\(Int(width))") ?? d.object(forKey: "arrowLeft-\(Int(width))")
        return (v as? Double).map { CGFloat($0) }
    }

    // MARK: Modes

    func toggle() { set(mode == .collapsed ? .expanded : .collapsed) }

    func set(_ new: Mode) {
        guard new != mode else { return }
        if new == .collapsed, mode == .expanded { checkOrder() }     // latest drags
        if new == .collapsed, problem != nil {
            showPanel()         // hiding now would take ‹ along: show what to fix instead
            return
        }
        mode = new
        updateArrowGlyph()
        apply()
        restartAutoHide()
    }

    /// Puts │ and the pad in place for the current mode.
    private func apply() {
        let f = fit()
        switch mode {
        case .collapsed:
            guard padRight != nil else {
                // Never measured on this screen: stay shown, measure (next check), then hide.
                // Hiding blind could bring up « (M6).
                setShownLengths(f)
                scheduleCheck(after: 0.4)
                return
            }
            padLength = wantedPadLength(f)
            fittedPadRight = padRight ?? -1
            // All changes in one go: measured, this flashes « less often than ordering
            // them (2 vs 8 frames in 20 transitions next to VS Code's menus), see L1.
            pad.length = padLength
            gap.length = f.gap
            edge.length = f.edge
            debugLog("apply hidden: padLeft=\(f.padLeft) pad=\(padLength) gap=\(f.gap) edge=\(f.edge)")
            scheduleCheck(after: 0.5)
        case .expanded:
            setShownLengths(f)
            scheduleCheck(after: 0.5)
        }
    }

    private func setShownLengths(_ f: Fit) {
        edge.length = Self.dividerLength
        gap.length = severalWidths ? 0 : Self.refused
        pad.length = 0
    }

    // MARK: Fitting the pad

    private var appKey: String {
        let app = NSWorkspace.shared.menuBarOwningApplication ?? NSWorkspace.shared.frontmostApplication
        return "\(Int(screenWidth))-\(app?.bundleIdentifier ?? "?")"
    }

    /// Where the pad starts on this display and how wide the gap and │ are while hidden.
    private struct Fit { var padLeft: CGFloat; var gap: CGFloat; var edge: CGFloat }

    /// One display: │ is just under half the screen and the pad starts at W + 74, so │ lands
    /// left of x ≈ 130 (M6; the margin the tests passed with).
    /// Displays of different widths, gap next to │ (M13): the same lengths go to every
    /// display and the pad is the same distance from the right edge on each, so it starts
    /// ΔW further right on the wide one. │ is sized for the narrowest display, the gap for
    /// the widest (refused on the narrow one), so each display has exactly one item
    /// overflowing left of x ≈ 130. If this app's menus need more room, or the gap isn't next
    /// to │, this display alone is fitted (the other may show «, L5).
    private func fit() -> Fit {
        let w = screenWidth
        let minLeft = minPadLefts[appKey] ?? 0                                   // L2
        let single = Fit(padLeft: max(Self.spread(w) + 74, minLeft), gap: Self.refused, edge: Self.spread(w))
        let widths = NSScreen.screens.map(\.frame.width)
        guard gapGlued, let narrow = widths.min(), let wide = widths.max(), wide - narrow >= 1 else { return single }
        let narrowPadLeft = min(Self.spread(narrow), Self.spread(wide) - (wide - narrow)) + 74
        let padLeft = narrowPadLeft + (w - narrow)
        guard narrowPadLeft >= 200, minLeft <= padLeft else { return single }
        return Fit(padLeft: padLeft, gap: Self.spread(wide), edge: Self.spread(narrow))
    }

    /// Pad length so it starts at the fitted place. At least 1 pt, so it always shows while
    /// hidden and its frame can be read.
    private func wantedPadLength(_ f: Fit? = nil) -> CGFloat {
        guard let right = padRight else { return 1 }
        let length = right - Self.itemPadding - (f ?? fit()).padLeft
        return max(1, length.rounded(.up))
    }

    /// The pad's right side the current length was computed for.
    private var fittedPadRight: CGFloat = -1

    /// Re-fits the pad (something right of it changed, another app's menus).
    private func refit(force: Bool = false) {
        guard mode == .collapsed else { return }
        fittedPadRight = padRight ?? -1
        let new = wantedPadLength()
        guard force || abs(new - padLength) >= 2 else { return }
        padLength = new
        pad.length = padLength
        scheduleCheck(after: 0.5)
    }

    private func isOnScreen(_ item: NSStatusItem) -> Bool {
        item.button?.window?.occlusionState.contains(.visible) ?? false
    }

    /// The item's frame if it is shown and settled (S1: width is what was asked for).
    private func settledFrame(_ item: NSStatusItem, length: CGFloat) -> CGRect? {
        guard isOnScreen(item), let f = item.button?.window?.frame, f.height > 0,
              abs(f.width - (length + Self.itemPadding)) < 3 else { return nil }
        return f
    }

    private func scheduleCheck(after delay: Double = 0.3) {
        checkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.checkWork = nil
            self?.check()
        }
        checkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private var lostArrowChecks = 0
    /// The pad length that was just shrunk to 1 pt to tell "too long" from "out of order".
    private var triedPadLength: CGFloat?

    /// Reads where the pad really is and corrects it. While icons show, also checks that
    /// our items are still in order (everything is on screen then, so frames tell).
    private func check() {
        guard Self.menuBarOnScreen() else { return }                     // S4
        let padLen = mode == .collapsed ? padLength : 0
        let padFrame = settledFrame(pad, length: padLen)
        debugLog("check \(mode) screen=\(Int(screenWidth)) pad=\(padLength) padFrame=\(padFrame.map { "\($0)" } ?? "-") arrowShown=\(isOnScreen(arrow)) padRight=\(padRight ?? -1) problem=\(problem ?? "-")")
        if let padFrame {
            watchPadMoves()
            let right = local(padFrame.maxX)
            if screenWidth != fittedScreenWidth {              // other display became active
                fittedScreenWidth = screenWidth
                padRight = right
                apply()
                return
            }
            let first = padRight == nil
            if abs((padRight ?? -1) - right) > 1 { padRight = right }
            if first, mode == .collapsed { apply(); return }               // measured: hide now
        }
        switch mode {
        case .expanded: checkOrder()
        case .collapsed: checkHidden(padFrame: padFrame)
        }
    }

    /// While icons show, every item of ours is on screen: ‹ and the pad must be right of │.
    /// Nothing is moved automatically (moving │ would undo the user's arrangement); a note
    /// in the panel says what to drag.
    private func checkOrder() {
        guard let e = settledFrame(edge, length: Self.dividerLength),
              let p = settledFrame(pad, length: 0),
              let a = arrow.button?.window?.frame, isOnScreen(arrow) else { return }
        var found: String?
        if a.minX < e.minX {
            found = "‹ is left of │. Hold ⌘ and drag ‹ to the right of │."
        } else if p.minX < e.minX {
            found = "There is a blank space left of │. Hold ⌘ and drag │ left of it."
        }
        if found != problem {
            debugLog("order problem: \(found ?? "none") (edge \(e), pad \(p), arrow \(a))")
            problem = found
            restartAutoHide()       // auto-hide waits while there is a problem, resumes after
        }
        if severalWidths, let g = settledFrame(gap, length: 0) {
            let glued = g.minX >= e.maxX - 1 && g.minX - e.maxX <= 3
            if glued != gapGlued {
                debugLog("gap \(glued ? "next to" : "not next to") │ (edge \(e), gap \(g))")
                gapGlued = glued
            }
            if !glued, problem == nil, !gluing, Date().timeIntervalSince(lastGlue) > 600 { glueGap(edgeFrame: e) }
        }
    }

    // MARK: Putting the gap next to │

    private var gluing = false
    private var lastGlue = Date.distantPast

    /// Puts a fresh gap right after │. Where a new item lands is set by its preferred position,
    /// a number on the same scale as every item's order (M10). │'s number changes when icons
    /// are dragged (M15) and isn't readable, so it is found by bisection with 1 pt probes:
    /// the biggest number that lands right of │ is right next to it. Only the gap is ever
    /// placed this way, only while icons show; whether it worked is read from the frames
    /// afterwards (checkOrder), and if it didn't, the active display is fitted as before.
    private func glueGap(edgeFrame: CGRect) {
        gluing = true
        lastGlue = Date()
        Task { @MainActor in
            defer { self.gluing = false }
            var lo = 0.0, hi = 6000.0                   // lo lands right of │, hi left of it
            for i in 0..<16 where hi - lo > 0.01 {
                guard self.mode == .expanded else { debugLog("glue: hidden meanwhile, stopped"); return }
                let mid = (lo + hi) / 2
                if await self.probeLandsLeftOfEdge(mid, index: i) { hi = mid } else { lo = mid }
            }
            let d = UserDefaults.standard
            let name = "HidGlassGap-\(Int(Date().timeIntervalSince1970))"
            d.set(lo, forKey: "NSStatusItem Preferred Position \(name)")
            if let oldName = self.gap.autosaveName { d.removeObject(forKey: "NSStatusItem Preferred Position \(oldName)") }
            let old = self.gap
            self.gap = Self.makeHelper(name)
            self.gap.length = self.severalWidths && self.mode == .expanded ? 0 : Self.refused
            NSStatusBar.system.removeStatusItem(old)
            d.set(name, forKey: "gapName")
            debugLog("glue: new gap at \(lo)")
            self.scheduleCheck(after: 0.6)
        }
    }

    /// Adds a 1 pt probe item at `value`, reads which side of │ it landed on, removes it.
    private func probeLandsLeftOfEdge(_ value: Double, index: Int) async -> Bool {
        // A fresh name each time: the system remembers a name's place (M2).
        let name = "HidGlassProbe-\(Int(Date().timeIntervalSince1970))-\(index)"
        let key = "NSStatusItem Preferred Position \(name)"
        UserDefaults.standard.set(value, forKey: key)
        let probe = NSStatusBar.system.statusItem(withLength: 1)
        probe.autosaveName = name
        probe.button?.isEnabled = false
        // Wait until placed (M16): a new item first shows at the far right and then slides
        // to its place, so its frame must hold still at the bar's height for 3 reads (150 ms).
        // Never settled within 1.5 s and not shown: it overflows, so it is leftmost.
        let barY = edge.button?.window?.frame.minY ?? 0
        var f = CGRect.zero, shown = false, last = CGRect.null, still = 0
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            f = probe.button?.window?.frame ?? .zero
            shown = probe.button?.window?.occlusionState.contains(.visible) ?? false
            still = (shown && f == last && abs(f.minY - barY) < 1) ? still + 1 : 0
            last = f
            if still >= 3 { break }
        }
        if shown, still < 3 { debugLog("probe \(value) never settled") }
        let edgeNow = edge.button?.window?.frame ?? .zero    // │ shifts when the probe lands right of it
        NSStatusBar.system.removeStatusItem(probe)
        UserDefaults.standard.removeObject(forKey: key)
        let left = !shown || f.maxX <= edgeNow.minX + 1
        debugLog("probe \(value) → \(f) shown=\(shown) edge=\(edgeNow.minX) left=\(left)")
        return left
    }

    private func checkHidden(padFrame: CGRect?) {
        let arrowShown = isOnScreen(arrow)
        if padFrame != nil {
            hiddenPadChecks = 0
            if let tried = triedPadLength, let padRight {
                // Visible again at 1 pt: the longer pad didn't fit beside this app's menus.
                // It must start further right here (learned for this session).
                let padLeft = padRight - Self.itemPadding - tried
                minPadLefts[appKey] = padLeft + 40
                triedPadLength = nil
                debugLog("pad \(tried) didn't fit for \(appKey): min left \(padLeft + 40)")
                refit(force: true)
                return
            }
            if !arrowShown, Date() > quietUntil, Date().timeIntervalSince(launched) > 5 {
                // The pad shows but ‹ doesn't: ‹ is left of │ and hides with the icons.
                lostArrowChecks += 1
                if lostArrowChecks >= 2 {
                    lostArrowChecks = 0
                    debugLog("‹ hidden while the pad shows: showing everything")
                    problem = "‹ is left of │. Hold ⌘ and drag ‹ to the right of │."
                    showForCheck()
                    showPanel()
                }
                return
            }
            lostArrowChecks = 0
            if abs((padRight ?? -1) - fittedPadRight) > 1 { refit(force: true); return }
            refit()
        } else if !isOnScreen(pad), Date() > quietUntil {
            // The pad doesn't show. Both ‹ and the pad gone for one read can be the whole bar
            // out of sight for a moment (seen in the log: both vanished at once, the 1 pt test
            // ran 0.2 s later and showed the icons for nothing), so wait for a second read.
            hiddenPadChecks += 1
            if !arrowShown, hiddenPadChecks < 2 { return }
            // It may not fit beside this app's menus: a 1 pt pad always does, so try that.
            if padLength > 1 {
                triedPadLength = padLength
                padLength = 1
                pad.length = 1
                scheduleCheck(after: 0.5)
                return
            }
            triedPadLength = nil
            // Even at 1 pt: the pad is left of │. Show everything; the order check says
            // what to drag.
            debugLog("pad hidden even at 1 pt: showing everything to check the order")
            hiddenPadChecks = 0
            showForCheck()
        } else {
            hiddenPadChecks = 0
        }
    }

    private var hiddenPadChecks = 0

    /// Shows the icons because something is out of order (not asked by the user). Goes
    /// through the same steps as a click, so auto-hide starts too: if the order turns out
    /// fine (or once it is fixed), the icons hide again by themselves.
    private func showForCheck() {
        mode = .expanded
        updateArrowGlyph()
        apply()
        restartAutoHide()
    }

    /// Follows the pad's window as it moves (icons right of it changed), once it is placed.
    private weak var watchedPadWindow: NSWindow?
    private var moveObserver: NSObjectProtocol?

    private func watchPadMoves() {
        guard let w = pad.button?.window, w !== watchedPadWindow else { return }
        if let o = moveObserver { NotificationCenter.default.removeObserver(o) }
        watchedPadWindow = w
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleCheck(after: 0.1) }
        }
    }

    /// S4: the window server's own layer-24 window is on screen only while the bar shows.
    private static func menuBarOnScreen() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return true }
        return list.contains {
            ($0[kCGWindowOwnerName as String] as? String) == "Window Server"
                && ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.mainMenuWindow))
        }
    }

    // MARK: Arrow

    private func updateArrowGlyph() {
        guard let b = arrow.button else { return }
        let collapsed = mode == .collapsed
        b.image = collapsed ? Self.leftGlyph : Self.rightGlyph
        b.setAccessibilityLabel(collapsed ? "Show hidden menu bar icons" : "Hide menu bar icons")
        b.toolTip = collapsed ? "Click: show icons · Right-click: settings" : "Click: hide icons · Right-click: settings"
    }

    private static let leftGlyph = chevron("chevron.left")
    private static let rightGlyph = chevron("chevron.right")

    private static func chevron(_ symbol: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        glyph?.isTemplate = true
        return glyph
    }

    // MARK: Auto-hide

    func restartAutoHide() {
        autoHideTimer?.invalidate()
        autoHideTimer = nil
        guard mode == .expanded, settings.autoHide, problem == nil else { return }
        autoHideTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(settings.autoHideSeconds), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isPanelOpen() || self.gluing { self.restartAutoHide() } else { self.set(.collapsed) }
            }
        }
    }
}

// MARK: - Glass look (from PomoGlass)

enum Density {
    static let off = 0.16
    static let on = 1.0
}

let onGlyph = Color.black.opacity(0.85)

/// Blurs what's behind the window: the fixed frost under the panel's clear glass.
struct BackdropFrost: NSViewRepresentable {
    var radius: CGFloat
    var amount: Double

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.mask(radius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.alphaValue = amount }

    private static func mask(_ r: CGFloat) -> NSImage {
        let edge = 2 * r + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }
}

struct Platter<S: Shape>: ViewModifier {
    let shape: S
    let density: Double
    @Environment(\.accessibilityShowBorders) private var showBorders
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let strong = showBorders || contrast == .increased
        content
            .background(shape.fill(Color.white.opacity(density)))
            .overlay {
                shape.stroke(
                    strong
                        ? AnyShapeStyle(Color.white.opacity(0.75))
                        : AnyShapeStyle(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.12), .white.opacity(0.32)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing)),
                    lineWidth: 1)
            }
            .contentShape(shape)
    }
}

extension View {
    func platter<S: Shape>(_ shape: S, _ density: Double) -> some View {
        modifier(Platter(shape: shape, density: density))
    }
}

struct FrostedDrop<S: Shape>: ViewModifier {
    let shape: S
    var white: Double = 0
    var interactive = true
    @Environment(\.accessibilityShowBorders) private var showBorders
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background { if white > 0 { shape.fill(Color.white.opacity(white)) } }
            .overlay {
                if showBorders || contrast == .increased { shape.stroke(Color.white.opacity(0.75), lineWidth: 1) }
            }
            .contentShape(shape)
            .glassEffect(interactive ? Glass.regular.interactive() : .regular, in: shape)
    }
}

extension View {
    func frostedDrop<S: Shape>(_ shape: S, white: Double = 0, interactive: Bool = true) -> some View {
        modifier(FrostedDrop(shape: shape, white: white, interactive: interactive))
    }
}

/// Round Control Center button inside a glass tile: white fill, solid white when on.
struct RoundButtonStyle: ButtonStyle {
    var size: CGFloat
    var isOn = false
    func makeBody(configuration: Configuration) -> some View {
        RoundButtonBody(configuration: configuration, size: size, isOn: isOn)
    }
}

private struct RoundButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: CGFloat
    let isOn: Bool
    @State private var hover = false

    var body: some View {
        let shift = (hover ? 0.05 : 0) + (configuration.isPressed ? 0.10 : 0)
        configuration.label
            .font(.system(size: size * 0.38, weight: .semibold))
            .foregroundStyle(isOn ? onGlyph : Color.primary)
            .frame(width: size, height: size)
            .platter(Circle(), isOn ? Density.on - shift : Density.off + shift)
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Capsule tile button (Quit).
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .bold, design: .rounded))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 40)
            .frostedDrop(Capsule(), white: configuration.isPressed ? 0.1 : 0)
    }
}

private extension View {
    func settingsTile() -> some View {
        self
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(Color(white: 0.75))
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frostedDrop(ConcentricRectangle(corners: .concentric(minimum: 18), isUniform: true), interactive: false)
    }
}

// MARK: - Panel

struct PanelView: View {
    @ObservedObject var bars: BarController
    @ObservedObject var settings = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    static let width: CGFloat = 290
    static let radius: CGFloat = 30
    static let padding: CGFloat = 12
    static let gap: CGFloat = 10
    static let modeSize: CGFloat = 32
    static let tileInset: CGFloat = 9
    static let frost = 0.59
    private var frostAmount: Double { reduceTransparency ? 0.85 : Self.frost }
    private var dim: Double { reduceTransparency || contrast == .increased ? 0.45 : 0 }

    private var motion: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.2)
    }

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            VStack(spacing: Self.gap) {
                modeTile
                guideTile
                settingsTile
                Button("Quit HideGlass") { NSApp.terminate(nil) }
                    .buttonStyle(TileButtonStyle())
            }
        }
        .background {
            Button("") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .padding(Self.padding)
        .frame(width: Self.width)
        .containerShape(.rect(cornerRadius: Self.radius))
        .glassEffect(.clear, in: .rect(cornerRadius: Self.radius))
        .background {
            ZStack {
                if frostAmount > 0 { BackdropFrost(radius: Self.radius, amount: frostAmount) }
                if dim > 0 { RoundedRectangle(cornerRadius: Self.radius, style: .continuous).fill(Color.black.opacity(dim)) }
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(motion, value: bars.mode)
    }

    // MARK: Mode tile: hide · show, and the current state's name

    private var modeTitle: String {
        switch bars.mode {
        case .collapsed: "Icons hidden"
        case .expanded: "Icons shown"
        }
    }

    private var modeHint: String {
        switch bars.mode {
        case .collapsed: "Click ‹ to show them"
        case .expanded: settings.autoHide ? "Hide again after \(settings.autoHideSeconds) s" : "Click › to hide them"
        }
    }

    private func modeButton(_ m: BarController.Mode, _ symbol: String, _ label: String) -> some View {
        let selected = bars.mode == m
        return Button { bars.set(m) } label: { Image(systemName: symbol) }
            .buttonStyle(RoundButtonStyle(size: Self.modeSize, isOn: selected))
            .help(label)
            .accessibilityLabel(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var modeTile: some View {
        HStack(spacing: 8) {
            modeButton(.collapsed, "eye.slash.fill", "Hide icons")
            modeButton(.expanded, "eye.fill", "Show icons")
            VStack(alignment: .leading, spacing: 0) {
                Text(modeTitle)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                Text(modeHint)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.leading, 4)
            Spacer(minLength: 0)
        }
        .padding(Self.tileInset)
        .frostedDrop(Capsule(), interactive: false)
    }

    // MARK: How to arrange: the menu bar order, drawn

    private func guideRow(_ glyph: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(glyph)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .frame(width: 16)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var guideTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Arrange")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .padding(.bottom, 2)
            guideRow("│", "Icons left of │ hide. Hold ⌘ and drag icons across it to choose. │ shows while icons show.")
            if let problem = bars.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .settingsTile()
    }

    // MARK: Settings

    private func settingsRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1).accessibilityHidden(true)
            Spacer(minLength: 8)
            control().accessibilityLabel(title)
        }
        .frame(minHeight: 24)
    }

    private func stepArrow(_ symbol: String, _ delta: Int) -> some View {
        let range = Settings.secondsRange
        let value = $settings.autoHideSeconds
        return Button {
            let new = value.wrappedValue + delta
            if range.contains(new) { value.wrappedValue = new }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 7, weight: .heavy))
                .frame(width: 14, height: 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .disabled(!range.contains(value.wrappedValue + delta))
    }

    private var secondsControl: some View {
        HStack(spacing: 3) {
            Text("\(settings.autoHideSeconds) s").monospacedDigit()
            VStack(spacing: 0) {
                stepArrow("chevron.up", +1)
                stepArrow("chevron.down", -1)
            }
            .frame(height: 16)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue("\(settings.autoHideSeconds) seconds")
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 1 : -1
            if Settings.secondsRange.contains(settings.autoHideSeconds + delta) { settings.autoHideSeconds += delta }
        }
    }

    private var settingsTile: some View {
        VStack(spacing: 6) {
            Text("Settings")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 2)
            settingsRow("Hide again automatically") { Toggle("", isOn: $settings.autoHide).labelsHidden() }
            settingsRow("After") { secondsControl }
                .opacity(settings.autoHide ? 1 : 0.4)
                .disabled(!settings.autoHide)
            settingsRow("Open at login") { Toggle("", isOn: $settings.launchAtLogin).labelsHidden() }
        }
        .settingsTile()
    }
}

/// Transparent margin around the panel so the glass's shadow isn't clipped.
final class PanelPresence: ObservableObject {
    @Published var shown = false
}

struct PanelRoot: View {
    @ObservedObject var bars: BarController
    @ObservedObject var presence: PanelPresence
    var onSize: (CGSize) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let margin: CGFloat = 14

    var body: some View {
        PanelView(bars: bars)
            .scaleEffect(presence.shown || reduceMotion ? 1 : 0.94, anchor: .top)
            .padding(Self.margin)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - App

final class GlassPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var bars: BarController!
    private var panel: GlassPanel!
    private var outsideClickMonitor: Any?
    private var lastHide = Date.distantPast
    private let presence = PanelPresence()
    private var isHiding = false
    private var showCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        bars = BarController()
        bars.isPanelOpen = { [weak self] in self?.panel?.isVisible ?? false }
        bars.showPanel = { [weak self] in
            guard let self, !(self.panel?.isVisible ?? false) else { return }
            self.showPanel()
        }
        if let button = bars.arrow.button {
            button.target = self
            button.action = #selector(arrowClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        panel = GlassPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.onEscape = { [weak self] in self?.hidePanel() }

        let hosting = NSHostingView(rootView: PanelRoot(bars: bars, presence: presence) { [weak self] size in
            self?.resizePanel(to: size)
        })
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)

        // Scriptable (Terminal, Shortcuts): a distributed notification picks the mode, e.g.
        //   swift -e 'import Foundation; DistributedNotificationCenter.default().post(name: .init("io.github.keeper24.hidglass.show"), object: nil)'
        let commands: [(String, () -> Void)] = [
            ("hide", { [weak self] in self?.bars.set(.collapsed) }),
            ("show", { [weak self] in self?.bars.set(.expanded) }),
            ("toggle", { [weak self] in self?.bars.toggle() }),
            ("settings", { [weak self] in self?.showPanel() }),
        ]
        for (name, run) in commands {
            DistributedNotificationCenter.default().addObserver(forName: .init("io.github.keeper24.hidglass.\(name)"), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { run() }
            }
        }

        if CommandLine.arguments.contains("--show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.showPanel() }
        }
    }

    /// Opening the app again (Finder, Spotlight, `open`) shows the settings panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    @objc private func arrowClicked() {
        let event = NSApp.currentEvent
        let right = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if right {
            if panel.isVisible && !isHiding { hidePanel(); return }
            if Date().timeIntervalSince(lastHide) < 0.4 { return }
            showPanel()
        } else {
            bars.toggle()
        }
    }

    private var arrowScreenRect: NSRect? {
        guard let button = bars.arrow.button, let window = button.window, window.frame.height > 0 else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func showPanel() {
        let size = panel.frame.size
        let margin = PanelRoot.margin
        let buttonWindow = bars.arrow.button?.window
        let anchor = buttonWindow?.frame ?? .zero
        let screen = buttonWindow?.screen ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x: CGFloat
        let top: CGFloat
        if anchor.height > 0 {
            x = min(max(anchor.midX - size.width / 2, vf.minX), vf.maxX - size.width)
            top = anchor.minY - 6 + margin
        } else {
            x = vf.maxX - size.width + margin - 10
            top = vf.maxY - 6 + margin
        }
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
        let alreadyOpen = panel.isVisible && !isHiding
        showCount += 1
        isHiding = false
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.makeKeyAndOrderFront(nil)
        if !alreadyOpen {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
            withAnimation(.spring(duration: 0.32, bounce: 0.12)) { presence.shown = true }
        }
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let r = self.arrowScreenRect, r.contains(NSEvent.mouseLocation) { return }
                    self.hidePanel()
                }
            }
        }
    }

    private func hidePanel() {
        guard panel.isVisible, !isHiding else { return }
        isHiding = true
        lastHide = Date()
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
        let count = showCount
        withAnimation(.easeIn(duration: 0.16)) { presence.shown = false }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.showCount == count else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.isHiding = false
                self.bars.restartAutoHide()
            }
        })
    }

    private func resizePanel(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        var f = panel.frame
        guard abs(f.height - size.height) > 0.5 || abs(f.width - size.width) > 0.5 else { return }
        let top = f.maxY
        f.size = size
        f.origin.y = top - size.height
        panel.setFrame(f, display: true)
    }
}

@main
struct AppMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
