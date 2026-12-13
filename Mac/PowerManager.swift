import Foundation
import IOKit.pwr_mgt

/// Keep-awake, display sleep, wake, lock and unlock.
final class PowerManager {
    private var keepAwakeAssertion: IOPMAssertionID = 0

    func setKeepAwake(_ on: Bool) {
        if on, keepAwakeAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Deskport is sharing this Mac" as CFString,
                                        &keepAwakeAssertion)
        } else if !on, keepAwakeAssertion != 0 {
            IOPMAssertionRelease(keepAwakeAssertion)
            keepAwakeAssertion = 0
        }
    }

    /// Turns the display on, as if someone touched the keyboard.
    func wake() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Deskport remote wake" as CFString, kIOPMUserActiveLocal, &id)
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { IOPMAssertionRelease(id) }
    }

    func sleepDisplay() {
        run("/usr/bin/pmset", ["displaysleepnow"])
    }

    /// ⌃⌘Q: the system Lock Screen shortcut.
    func lock(using injector: InputInjector) {
        injector.keyPress(MacKey.q, modifiers: [.control, .command])
    }

    /// Wakes the Mac and types the login password at the lock screen, then Return.
    /// Works only for a user who is already logged in (a locked session), not after a restart.
    func unlock(password: String, using injector: InputInjector, on queue: DispatchQueue) {
        wake()
        queue.asyncAfter(deadline: .now() + 1.0) {
            injector.keyPress(MacKey.escape, modifiers: [])   // dismiss screensaver / focus the field
            queue.asyncAfter(deadline: .now() + 0.6) {
                injector.typeWithKeyCodes(password)
                injector.keyPress(MacKey.returnKey, modifiers: [])
            }
        }
    }

    private func run(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
    }
}
