import Foundation

/// macOS virtual key codes (Carbon kVK_* values), so the phone can name keys without Carbon.
enum MacKey {
    static let a: UInt16 = 0x00, s: UInt16 = 0x01, d: UInt16 = 0x02, f: UInt16 = 0x03
    static let h: UInt16 = 0x04, g: UInt16 = 0x05, z: UInt16 = 0x06, x: UInt16 = 0x07
    static let c: UInt16 = 0x08, v: UInt16 = 0x09, b: UInt16 = 0x0B, q: UInt16 = 0x0C
    static let w: UInt16 = 0x0D, e: UInt16 = 0x0E, r: UInt16 = 0x0F, y: UInt16 = 0x10
    static let t: UInt16 = 0x11, o: UInt16 = 0x1F, u: UInt16 = 0x20, i: UInt16 = 0x22
    static let p: UInt16 = 0x23, l: UInt16 = 0x25, j: UInt16 = 0x26, k: UInt16 = 0x28
    static let n: UInt16 = 0x2D, m: UInt16 = 0x2E

    static let one: UInt16 = 0x12, two: UInt16 = 0x13, three: UInt16 = 0x14, four: UInt16 = 0x15
    static let six: UInt16 = 0x16, five: UInt16 = 0x17, nine: UInt16 = 0x19, seven: UInt16 = 0x1A
    static let eight: UInt16 = 0x1C, zero: UInt16 = 0x1D

    static let equal: UInt16 = 0x18, minus: UInt16 = 0x1B, rightBracket: UInt16 = 0x1E
    static let leftBracket: UInt16 = 0x21, quote: UInt16 = 0x27, semicolon: UInt16 = 0x29
    static let backslash: UInt16 = 0x2A, comma: UInt16 = 0x2B, slash: UInt16 = 0x2C
    static let period: UInt16 = 0x2F, grave: UInt16 = 0x32

    static let returnKey: UInt16 = 0x24, tab: UInt16 = 0x30, space: UInt16 = 0x31
    static let delete: UInt16 = 0x33, escape: UInt16 = 0x35, forwardDelete: UInt16 = 0x75
    static let home: UInt16 = 0x73, end: UInt16 = 0x77, pageUp: UInt16 = 0x74, pageDown: UInt16 = 0x79
    static let left: UInt16 = 0x7B, right: UInt16 = 0x7C, down: UInt16 = 0x7D, up: UInt16 = 0x7E

    static let command: UInt16 = 0x37, shift: UInt16 = 0x38, capsLock: UInt16 = 0x39
    static let option: UInt16 = 0x3A, control: UInt16 = 0x3B, rightCommand: UInt16 = 0x36
    static let rightShift: UInt16 = 0x3C, rightOption: UInt16 = 0x3D, rightControl: UInt16 = 0x3E
    static let function: UInt16 = 0x3F

    static let f1: UInt16 = 0x7A, f2: UInt16 = 0x78, f3: UInt16 = 0x63, f4: UInt16 = 0x76
    static let f5: UInt16 = 0x60, f6: UInt16 = 0x61, f7: UInt16 = 0x62, f8: UInt16 = 0x64
    static let f9: UInt16 = 0x65, f10: UInt16 = 0x6D, f11: UInt16 = 0x67, f12: UInt16 = 0x6F

    /// Which modifier a modifier key code represents, if any.
    static func modifier(for code: UInt16) -> Modifiers? {
        switch code {
        case command, rightCommand: return .command
        case shift, rightShift: return .shift
        case option, rightOption: return .option
        case control, rightControl: return .control
        case function: return .function
        default: return nil
        }
    }

    static func code(for modifier: Modifiers) -> UInt16 {
        switch modifier {
        case .command: return command
        case .shift: return shift
        case .option: return option
        case .control: return control
        default: return function
        }
    }

    /// US-layout key code for a printable ASCII character, plus whether Shift is needed.
    /// Used where Unicode-string events are not accepted (e.g. the lock-screen password field).
    static func usKeystroke(for ch: Character) -> (code: UInt16, shift: Bool)? {
        if let entry = usLayout[ch] { return entry }
        if ch.isLetter, ch.isUppercase, let lower = ch.lowercased().first, let entry = usLayout[lower] {
            return (entry.code, true)
        }
        return nil
    }

    private static let usLayout: [Character: (code: UInt16, shift: Bool)] = {
        let map: [Character: (UInt16, Bool)] = [
            "a": (a, false), "b": (b, false), "c": (c, false), "d": (d, false), "e": (e, false),
            "f": (f, false), "g": (g, false), "h": (h, false), "i": (i, false), "j": (j, false),
            "k": (k, false), "l": (l, false), "m": (m, false), "n": (n, false), "o": (o, false),
            "p": (p, false), "q": (q, false), "r": (r, false), "s": (s, false), "t": (t, false),
            "u": (u, false), "v": (v, false), "w": (w, false), "x": (x, false), "y": (y, false),
            "z": (z, false),
            "1": (one, false), "2": (two, false), "3": (three, false), "4": (four, false),
            "5": (five, false), "6": (six, false), "7": (seven, false), "8": (eight, false),
            "9": (nine, false), "0": (zero, false),
            "!": (one, true), "@": (two, true), "#": (three, true), "$": (four, true),
            "%": (five, true), "^": (six, true), "&": (seven, true), "*": (eight, true),
            "(": (nine, true), ")": (zero, true),
            "-": (minus, false), "_": (minus, true), "=": (equal, false), "+": (equal, true),
            "[": (leftBracket, false), "{": (leftBracket, true),
            "]": (rightBracket, false), "}": (rightBracket, true),
            "\\": (backslash, false), "|": (backslash, true),
            ";": (semicolon, false), ":": (semicolon, true),
            "'": (quote, false), "\"": (quote, true),
            ",": (comma, false), "<": (comma, true), ".": (period, false), ">": (period, true),
            "/": (slash, false), "?": (slash, true), "`": (grave, false), "~": (grave, true),
            " ": (space, false),
        ]
        return map.mapValues { (code: $0.0, shift: $0.1) }
    }()
}

/// USB HID keyboard usage IDs (what UIKit reports for hardware keys) -> macOS virtual key codes.
enum HIDKeyMap {
    static func macKeyCode(forHID usage: Int) -> UInt16? { table[usage] }

    private static let table: [Int: UInt16] = {
        var t: [Int: UInt16] = [:]
        let letters: [UInt16] = [MacKey.a, MacKey.b, MacKey.c, MacKey.d, MacKey.e, MacKey.f, MacKey.g,
                                 MacKey.h, MacKey.i, MacKey.j, MacKey.k, MacKey.l, MacKey.m, MacKey.n,
                                 MacKey.o, MacKey.p, MacKey.q, MacKey.r, MacKey.s, MacKey.t, MacKey.u,
                                 MacKey.v, MacKey.w, MacKey.x, MacKey.y, MacKey.z]
        for (i, code) in letters.enumerated() { t[0x04 + i] = code }
        let digits: [UInt16] = [MacKey.one, MacKey.two, MacKey.three, MacKey.four, MacKey.five,
                                MacKey.six, MacKey.seven, MacKey.eight, MacKey.nine, MacKey.zero]
        for (i, code) in digits.enumerated() { t[0x1E + i] = code }
        let fkeys: [UInt16] = [MacKey.f1, MacKey.f2, MacKey.f3, MacKey.f4, MacKey.f5, MacKey.f6,
                               MacKey.f7, MacKey.f8, MacKey.f9, MacKey.f10, MacKey.f11, MacKey.f12]
        for (i, code) in fkeys.enumerated() { t[0x3A + i] = code }
        t[0x28] = MacKey.returnKey; t[0x29] = MacKey.escape; t[0x2A] = MacKey.delete
        t[0x2B] = MacKey.tab; t[0x2C] = MacKey.space; t[0x2D] = MacKey.minus
        t[0x2E] = MacKey.equal; t[0x2F] = MacKey.leftBracket; t[0x30] = MacKey.rightBracket
        t[0x31] = MacKey.backslash; t[0x33] = MacKey.semicolon; t[0x34] = MacKey.quote
        t[0x35] = MacKey.grave; t[0x36] = MacKey.comma; t[0x37] = MacKey.period
        t[0x38] = MacKey.slash; t[0x39] = MacKey.capsLock
        t[0x4A] = MacKey.home; t[0x4B] = MacKey.pageUp; t[0x4C] = MacKey.forwardDelete
        t[0x4D] = MacKey.end; t[0x4E] = MacKey.pageDown
        t[0x4F] = MacKey.right; t[0x50] = MacKey.left; t[0x51] = MacKey.down; t[0x52] = MacKey.up
        t[0xE0] = MacKey.control; t[0xE1] = MacKey.shift; t[0xE2] = MacKey.option; t[0xE3] = MacKey.command
        t[0xE4] = MacKey.rightControl; t[0xE5] = MacKey.rightShift; t[0xE6] = MacKey.rightOption
        t[0xE7] = MacKey.rightCommand
        return t
    }()
}

/// USB HID keyboard usage ids (page 7): the platform-neutral key codes sent on the wire (protocol v2).
/// The Mac maps them with `HIDKeyMap`; Windows maps them to virtual-key codes.
enum HIDKey {
    static func letter(_ c: Character) -> UInt16 {
        UInt16(0x04) + UInt16(c.lowercased().unicodeScalars.first!.value - Character("a").unicodeScalars.first!.value)
    }
    static let a: UInt16 = 0x04, c: UInt16 = 0x06, d: UInt16 = 0x07, f: UInt16 = 0x09, l: UInt16 = 0x0F
    static let q: UInt16 = 0x14, s: UInt16 = 0x16, t: UInt16 = 0x17, v: UInt16 = 0x19, w: UInt16 = 0x1A
    static let x: UInt16 = 0x1B, y: UInt16 = 0x1C, z: UInt16 = 0x1D
    static let returnKey: UInt16 = 0x28, escape: UInt16 = 0x29, delete: UInt16 = 0x2A, tab: UInt16 = 0x2B
    static let space: UInt16 = 0x2C, forwardDelete: UInt16 = 0x4C
    static let f1: UInt16 = 0x3A, printScreen: UInt16 = 0x46, insert: UInt16 = 0x49
    static let home: UInt16 = 0x4A, pageUp: UInt16 = 0x4B, end: UInt16 = 0x4D, pageDown: UInt16 = 0x4E
    static let three: UInt16 = 0x20, four: UInt16 = 0x21
    static let right: UInt16 = 0x4F, left: UInt16 = 0x50, down: UInt16 = 0x51, up: UInt16 = 0x52
    static let leftControl: UInt16 = 0xE0, leftShift: UInt16 = 0xE1, leftAlt: UInt16 = 0xE2, leftGUI: UInt16 = 0xE3

    /// HID usage and whether Shift is needed, for a printable ASCII character on a US layout.
    static func usKeystroke(for ch: Character) -> (hid: UInt16, shift: Bool)? {
        if let entry = table[ch] { return entry }
        if ch.isASCII, ch.isLetter {
            return (letter(ch), ch.isUppercase)
        }
        return nil
    }

    private static let table: [Character: (hid: UInt16, shift: Bool)] = {
        var t: [Character: (hid: UInt16, shift: Bool)] = [:]
        let digits: [Character] = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        let shifted: [Character] = ["!", "@", "#", "$", "%", "^", "&", "*", "(", ")"]
        for i in 0..<10 {
            t[digits[i]] = (UInt16(0x1E + i), false)
            t[shifted[i]] = (UInt16(0x1E + i), true)
        }
        let pairs: [(Character, Character, UInt16)] = [
            ("-", "_", 0x2D), ("=", "+", 0x2E), ("[", "{", 0x2F), ("]", "}", 0x30), ("\\", "|", 0x31),
            (";", ":", 0x33), ("'", "\"", 0x34), ("`", "~", 0x35), (",", "<", 0x36), (".", ">", 0x37), ("/", "?", 0x38),
        ]
        for (plain, shift, hid) in pairs {
            t[plain] = (hid, false)
            t[shift] = (hid, true)
        }
        t[" "] = (space, false)
        return t
    }()
}
