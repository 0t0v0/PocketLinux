import Foundation
import SwiftUI

struct TerminalStyle: Equatable {
    var foreground: Int? = nil // 0..15 ANSI index
    var bold: Bool = false
    var dim: Bool = false
}

struct TerminalSpan: Equatable {
    var text: String
    var style: TerminalStyle
}

struct TerminalLine: Identifiable, Equatable {
    let id: Int
    var text: String
    var styles: [TerminalStyle]

    init(id: Int, text: String = "", styles: [TerminalStyle] = []) {
        self.id = id
        self.text = text
        self.styles = styles
    }
}

/// Lightweight ANSI/VT100 terminal buffer optimized for smooth SwiftUI rendering.
final class TerminalBuffer {
    private enum ParseState {
        case normal
        case escape
        case csi
        case osc
        case oscEscape
    }

    private(set) var lines: [TerminalLine] = []
    private(set) var cursorRow: Int = 0
    private(set) var cursorCol: Int = 0
    private(set) var revision: Int = 0

    private var nextLineID: Int = 1
    private var maxScrollbackLines: Int = 2500
    private var state: ParseState = .normal
    private var csiParams: String = ""
    private var oscBuffer: String = ""
    private var currentStyle = TerminalStyle()
    private var pendingUTF8: [UInt8] = []

    init() {
        lines.append(makeLine())
    }

    private func makeLine() -> TerminalLine {
        defer { nextLineID += 1 }
        return TerminalLine(id: nextLineID)
    }

    func clear() {
        lines = [makeLine()]
        cursorRow = 0
        cursorCol = 0
        state = .normal
        csiParams = ""
        oscBuffer = ""
        currentStyle = TerminalStyle()
        pendingUTF8.removeAll(keepingCapacity: true)
        revision &+= 1
    }

    func append(bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        pendingUTF8.append(contentsOf: bytes)

        var idx = 0
        while idx < pendingUTF8.count {
            let b = pendingUTF8[idx]

            switch state {
            case .normal:
                if b == 0x1B {
                    state = .escape
                    idx += 1
                } else if b < 0x80 {
                    processScalar(UnicodeScalar(b))
                    idx += 1
                } else {
                    let expectedLen: Int
                    if (b & 0xE0) == 0xC0 { expectedLen = 2 }
                    else if (b & 0xF0) == 0xE0 { expectedLen = 3 }
                    else if (b & 0xF8) == 0xF0 { expectedLen = 4 }
                    else { expectedLen = 1 }

                    if idx + expectedLen > pendingUTF8.count {
                        // Incomplete multi-byte UTF-8 sequence; wait for next chunk
                        pendingUTF8.removeFirst(idx)
                        revision &+= 1
                        return
                    }
                    let slice = pendingUTF8[idx..<(idx + expectedLen)]
                    let str = String(decoding: slice, as: UTF8.self)
                    for scalar in str.unicodeScalars {
                        processScalar(scalar)
                    }
                    idx += expectedLen
                }

            case .escape:
                idx += 1
                if b == UInt8(ascii: "[") {
                    csiParams.removeAll(keepingCapacity: true)
                    state = .csi
                } else if b == UInt8(ascii: "]") {
                    oscBuffer.removeAll(keepingCapacity: true)
                    state = .osc
                } else if b == UInt8(ascii: "c") {
                    clear()
                    state = .normal
                } else {
                    state = .normal
                }

            case .csi:
                idx += 1
                if b >= 0x40 && b <= 0x7E {
                    handleCSI(params: csiParams, final: Character(UnicodeScalar(b)))
                    state = .normal
                } else {
                    csiParams.append(Character(UnicodeScalar(b)))
                }

            case .osc:
                idx += 1
                if b == 0x07 {
                    state = .normal
                } else if b == 0x1B {
                    state = .oscEscape
                } else {
                    oscBuffer.append(Character(UnicodeScalar(b)))
                }

            case .oscEscape:
                idx += 1
                state = (b == UInt8(ascii: "\\")) ? .normal : .osc
            }
        }

        pendingUTF8.removeAll(keepingCapacity: true)
        trimScrollbackIfNeeded()
        revision &+= 1
    }

    func plainText() -> String {
        lines.map(\.text).joined(separator: "\n")
    }

    private func ensureRow(_ row: Int) {
        while lines.count <= row {
            lines.append(makeLine())
        }
    }

    private func trimScrollbackIfNeeded() {
        if lines.count > maxScrollbackLines {
            let overflow = lines.count - maxScrollbackLines
            lines.removeFirst(overflow)
            cursorRow = max(0, cursorRow - overflow)
        }
    }

    private func processScalar(_ scalar: UnicodeScalar) {
        switch scalar.value {
        case 0x07: // BEL
            break
        case 0x08: // BS
            if cursorCol > 0 { cursorCol -= 1 }
        case 0x09: // TAB
            let nextTab = ((cursorCol / 8) + 1) * 8
            while cursorCol < nextTab {
                putChar(" ")
            }
        case 0x0A, 0x0B, 0x0C: // LF / VT / FF
            cursorRow += 1
            ensureRow(cursorRow)
        case 0x0D: // CR
            cursorCol = 0
        default:
            if scalar.value >= 0x20 {
                putChar(Character(scalar))
            }
        }
    }

    private func putChar(_ ch: Character) {
        ensureRow(cursorRow)
        var chars = Array(lines[cursorRow].text)
        var styles = lines[cursorRow].styles

        if styles.count != chars.count {
            styles = Array(repeating: TerminalStyle(), count: chars.count)
        }

        while chars.count < cursorCol {
            chars.append(" ")
            styles.append(TerminalStyle())
        }

        if cursorCol < chars.count {
            chars[cursorCol] = ch
            styles[cursorCol] = currentStyle
        } else {
            chars.append(ch)
            styles.append(currentStyle)
        }

        lines[cursorRow].text = String(chars)
        lines[cursorRow].styles = styles
        cursorCol += 1
    }

    private func handleCSI(params: String, final: Character) {
        let cleaned = params.hasPrefix("?") ? String(params.dropFirst()) : params
        let isPrivate = params.hasPrefix("?")
        let parts = cleaned.isEmpty ? [] : cleaned.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }

        if isPrivate {
            // Private DEC modes (cursor visibility, alternate screen, etc.)
            return
        }

        switch final {
        case "m":
            applySGR(parts.isEmpty ? [0] : parts)
        case "A": // Cursor Up
            cursorRow = max(0, cursorRow - max(1, parts.first ?? 1))
        case "B": // Cursor Down
            cursorRow += max(1, parts.first ?? 1)
            ensureRow(cursorRow)
        case "C": // Cursor Forward
            cursorCol += max(1, parts.first ?? 1)
        case "D": // Cursor Back
            cursorCol = max(0, cursorCol - max(1, parts.first ?? 1))
        case "G": // Cursor Horizontal Absolute
            cursorCol = max(0, (parts.first ?? 1) - 1)
        case "H", "f": // Cursor Position
            // Keep relative to visible screen end for stream-friendly scrollback
            let targetRow = max(0, (parts.count >= 1 && parts[0] > 0 ? parts[0] : 1) - 1)
            let targetCol = max(0, (parts.count >= 2 && parts[1] > 0 ? parts[1] : 1) - 1)
            let screenBase = max(0, lines.count - 24)
            cursorRow = screenBase + targetRow
            cursorCol = targetCol
            ensureRow(cursorRow)
        case "J": // Erase in Display
            let mode = parts.first ?? 0
            if mode == 2 || mode == 3 {
                lines = [makeLine()]
                cursorRow = 0
                cursorCol = 0
            } else if mode == 0 {
                eraseLineFromCursor()
                if cursorRow + 1 < lines.count {
                    lines.removeSubrange((cursorRow + 1)..<lines.count)
                }
            }
        case "K": // Erase in Line
            let mode = parts.first ?? 0
            ensureRow(cursorRow)
            if mode == 0 {
                eraseLineFromCursor()
            } else if mode == 2 {
                lines[cursorRow].text = ""
                lines[cursorRow].styles = []
                cursorCol = 0
            } else if mode == 1 {
                var chars = Array(lines[cursorRow].text)
                let end = min(cursorCol + 1, chars.count)
                for i in 0..<end { chars[i] = " " }
                lines[cursorRow].text = String(chars)
            }
        default:
            break
        }
    }

    private func eraseLineFromCursor() {
        ensureRow(cursorRow)
        var chars = Array(lines[cursorRow].text)
        var styles = lines[cursorRow].styles
        if cursorCol < chars.count {
            chars.removeSubrange(cursorCol..<chars.count)
            if cursorCol < styles.count {
                styles.removeSubrange(cursorCol..<styles.count)
            }
            lines[cursorRow].text = String(chars)
            lines[cursorRow].styles = styles
        }
    }

    private func applySGR(_ codes: [Int]) {
        for code in codes {
            switch code {
            case 0:
                currentStyle = TerminalStyle()
            case 1:
                currentStyle.bold = true
            case 2:
                currentStyle.dim = true
            case 22:
                currentStyle.bold = false
                currentStyle.dim = false
            case 30...37:
                currentStyle.foreground = code - 30
            case 39:
                currentStyle.foreground = nil
            case 90...97:
                currentStyle.foreground = (code - 90) + 8
            default:
                break
            }
        }
    }

    func attributedLines(theme: TerminalTheme, fontSize: CGFloat, maxVisible: Int = 500) -> AttributedString {
        let slice = lines.suffix(maxVisible)
        var result = AttributedString()
        let baseFont = Font.system(size: fontSize, weight: .regular, design: .monospaced)
        let boldFont = Font.system(size: fontSize, weight: .bold, design: .monospaced)

        for (lineIdx, line) in slice.enumerated() {
            if lineIdx > 0 {
                result.append(AttributedString("\n"))
            }
            if line.text.isEmpty { continue }

            let chars = Array(line.text)
            let styles = line.styles.count == chars.count ? line.styles : Array(repeating: TerminalStyle(), count: chars.count)

            var runStart = 0
            while runStart < chars.count {
                let runStyle = styles[runStart]
                var runEnd = runStart + 1
                while runEnd < chars.count && styles[runEnd] == runStyle {
                    runEnd += 1
                }
                var chunk = AttributedString(String(chars[runStart..<runEnd]))
                chunk.font = runStyle.bold ? boldFont : baseFont
                var fg = ansiColor(runStyle.foreground, theme: theme, bold: runStyle.bold)
                if runStyle.dim { fg = fg.opacity(0.65) }
                chunk.foregroundColor = fg
                result.append(chunk)
                runStart = runEnd
            }
        }
        return result
    }

    private func ansiColor(_ index: Int?, theme: TerminalTheme, bold: Bool) -> Color {
        guard let index else { return theme.foregroundColor }
        let idx = (bold && index < 8) ? index + 8 : index
        switch idx {
        case 0: return Color(red: 0.25, green: 0.28, blue: 0.34)
        case 1: return Color(red: 0.88, green: 0.34, blue: 0.34)
        case 2: return Color(red: 0.32, green: 0.82, blue: 0.45)
        case 3: return Color(red: 0.92, green: 0.78, blue: 0.32)
        case 4: return Color(red: 0.36, green: 0.62, blue: 0.98)
        case 5: return Color(red: 0.80, green: 0.48, blue: 0.95)
        case 6: return Color(red: 0.28, green: 0.84, blue: 0.86)
        case 7: return Color(red: 0.82, green: 0.85, blue: 0.90)
        case 8: return Color(red: 0.46, green: 0.50, blue: 0.58)
        case 9: return Color(red: 1.00, green: 0.45, blue: 0.45)
        case 10: return Color(red: 0.40, green: 0.96, blue: 0.58)
        case 11: return Color(red: 1.00, green: 0.88, blue: 0.42)
        case 12: return Color(red: 0.48, green: 0.74, blue: 1.00)
        case 13: return Color(red: 0.90, green: 0.60, blue: 1.00)
        case 14: return Color(red: 0.40, green: 0.95, blue: 0.96)
        case 15: return .white
        default: return theme.foregroundColor
        }
    }
}
