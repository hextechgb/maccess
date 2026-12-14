import CoreGraphics

/// Opt-in from the phone ("Fit the computer's screen to this phone"): while it's connected, the streamed display
/// switches to a lower resolution so text is readable on the phone. Same shape as now (no stretching), never higher.
///
/// Changes are made for this login session only: macOS undoes them by itself if Deskport quits or crashes,
/// and `restore()` undoes them as soon as the phone disconnects or turns the option off.
enum DisplayFitter {
    /// Logical width (points) a phone shows legibly: about 1.4× its long side, kept within 1024…1600.
    static func targetWidth(phoneLongSide: Int) -> Int {
        min(max(Int(Double(phoneLongSide) * 1.4), 1024), 1600)
    }

    /// Returns the new size in points, or nil if nothing changed (already small enough, no fitting mode, or refused).
    static func fit(displayID: CGDirectDisplayID, phoneLongSide: Int) -> (width: Int, height: Int)? {
        guard let current = CGDisplayCopyDisplayMode(displayID) else { return nil }
        let target = targetWidth(phoneLongSide: phoneLongSide)
        guard Double(current.width) > Double(target) * 1.1 else { return nil }
        let aspect = Double(current.width) / Double(current.height)
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else { return nil }

        func score(_ m: CGDisplayMode) -> Double {
            var s = Double(abs(m.width - target))
            if m.pixelWidth > m.width { s -= 40 }                                       // HiDPI: sharper text
            if abs(m.refreshRate - current.refreshRate) < 0.5 { s -= 10 }
            return s
        }
        let best = modes
            .filter { m in
                m.isUsableForDesktopGUI() && m.width < current.width && m.width >= 800 &&
                    abs(Double(m.width) / Double(m.height) - aspect) < 0.03
            }
            .min { score($0) < score($1) }
        guard let best else { return nil }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return nil }
        guard CGConfigureDisplayWithDisplayMode(config, displayID, best, nil) == .success,
              CGCompleteDisplayConfiguration(config, .forSession) == .success else {
            CGCancelDisplayConfiguration(config)
            return nil
        }
        return (best.width, best.height)
    }

    /// Back to the resolutions set in System Settings, for every display.
    static func restore() {
        CGRestorePermanentDisplayConfiguration()
    }
}
