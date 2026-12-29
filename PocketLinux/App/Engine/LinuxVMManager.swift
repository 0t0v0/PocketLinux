import Foundation
import SwiftUI
import UIKit

enum VMRunState: Equatable {
    case stopped
    case starting
    case running
    case stopping
    case error(String)

    var isActive: Bool {
        switch self {
        case .starting, .running, .stopping:
            return true
        case .stopped, .error:
            return false
        }
    }

    var arabicLabel: String {
        switch self {
        case .stopped: return "متوقف"
        case .starting: return "جاري الإقلاع..."
        case .running: return "يعمل"
        case .stopping: return "جاري الإيقاف..."
        case .error: return "خطأ"
        }
    }

    var badgeColor: Color {
        switch self {
        case .stopped: return .gray
        case .starting, .stopping: return .orange
        case .running: return Color(red: 0.18, green: 0.88, blue: 0.53)
        case .error: return .red
        }
    }
}

private final class VMHandleBox {
    let pointer: OpaquePointer?

    init() {
        self.pointer = temu_vm_create()
    }

    deinit {
        if let pointer {
            temu_vm_destroy(pointer)
        }
    }
}

private final class OutputQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8] = []

    func append(_ data: UnsafePointer<UInt8>, count: Int) {
        let buffer = UnsafeBufferPointer(start: data, count: count)
        lock.lock()
        bytes.append(contentsOf: buffer)
        lock.unlock()
    }

    func drain() -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        if bytes.isEmpty { return [] }
        let out = bytes
        bytes.removeAll(keepingCapacity: true)
        return out
    }
}

@MainActor
final class LinuxVMManager: ObservableObject {
    @Published private(set) var runState: VMRunState = .stopped
    @Published private(set) var terminalRevision: Int = 0
    @Published private(set) var uptimeText: String = "00:00"
    @Published private(set) var cyclesMillions: Double = 0
    @Published var activeProfileID: String = VMProfile.riscv64Default.id.uuidString

    @Published var ctrlLatched: Bool = false
    @Published var altLatched: Bool = false

    let terminal = TerminalBuffer()
    let imageManager = ImageManager()

    private let vmBox = VMHandleBox()
    private let outputQueue = OutputQueue()
    private var flushTimer: Timer?
    private var statsCounter = 0
    private var lastCols = 80
    private var lastRows = 24

    // Persistent preferences
    @AppStorage("pl_ram_mb") var defaultRAMMB: Int = 128
    @AppStorage("pl_network") var enableNetwork: Bool = true
    @AppStorage("pl_writable") var driveWritable: Bool = false
    @AppStorage("pl_shared_folder") var enableSharedFolder: Bool = true
    @AppStorage("pl_font_size") var fontSize: Double = 13.0
    @AppStorage("pl_theme") var themeRaw: String = TerminalTheme.obsidian.rawValue
    @AppStorage("pl_haptics") var hapticsEnabled: Bool = true

    var theme: TerminalTheme {
        get { TerminalTheme(rawValue: themeRaw) ?? .obsidian }
        set { themeRaw = newValue.rawValue; objectWillChange.send() }
    }

    var activeProfile: VMProfile {
        imageManager.installedProfiles.first(where: { $0.id.uuidString == activeProfileID })
            ?? VMProfile.riscv64Default
    }

    init() {
        registerCallbacks()
        appendBanner()
    }

    private func registerCallbacks() {
        guard let vm = vmBox.pointer else { return }
        let ctx = Unmanaged.passUnretained(self).toOpaque()

        let onOutput: TemuConsoleOutputCB = { rawCtx, data, len in
            guard let rawCtx, let data, len > 0 else { return }
            let manager = Unmanaged<LinuxVMManager>.fromOpaque(rawCtx).takeUnretainedValue()
            manager.outputQueue.append(data, count: Int(len))
        }

        let onState: TemuStateChangedCB = { rawCtx, state, exitCode, rawMsg in
            guard let rawCtx else { return }
            let manager = Unmanaged<LinuxVMManager>.fromOpaque(rawCtx).takeUnretainedValue()
            let message = rawMsg.map { String(cString: $0) } ?? ""
            Task { @MainActor in
                manager.handleNativeState(state: state, exitCode: exitCode, message: message)
            }
        }

        temu_vm_set_callbacks(vm, ctx, onOutput, onState)
    }

    private func appendBanner() {
        let banner = "\u{1B}[1;32mPocketLinux\u{1B}[0m — محاكي نواة لينكس RISC-V للآيفون (بدون JIT)\r\n"
            + "\u{1B}[2mالمحرك: TinyEMU • المعمارية: RV32/RV64 • الشبكة: SLIRP User-Mode\u{1B}[0m\r\n\r\n"
        terminal.append(bytes: Array(banner.utf8))
        terminalRevision = terminal.revision
    }

    func start(profile overrideProfile: VMProfile? = nil, cols: Int? = nil, rows: Int? = nil) {
        guard let vm = vmBox.pointer else { return }
        let profile = overrideProfile ?? activeProfile
        activeProfileID = profile.id.uuidString

        let missing = imageManager.missingFiles(for: profile)
        if !missing.isEmpty {
            let msg = "الملفات غير موجودة: \(missing.joined(separator: ", ")). حمّل الصورة من تبويب الأنظمة أولاً."
            runState = .error(msg)
            terminal.append(bytes: Array("\r\n\u{1B}[1;31m[خطأ]\u{1B}[0m \(msg)\r\n".utf8))
            terminalRevision = terminal.revision
            return
        }

        let biosPath = imageManager.resolveFileURL(named: profile.biosFile).path
        let kernelPath = imageManager.resolveFileURL(named: profile.kernelFile).path
        let initrdPath = profile.initrdFile.map { imageManager.resolveFileURL(named: $0).path }
        let drivePath = profile.driveFile.map { imageManager.resolveFileURL(named: $0).path }
        let sharedPath = enableSharedFolder ? imageManager.sharedDir.path : nil
        let machineName = profile.architecture.rawValue
        let cmdline = profile.cmdline
        let useCols = Int32(cols ?? lastCols)
        let useRows = Int32(rows ?? lastRows)

        terminal.clear()
        terminal.append(bytes: Array("\u{1B}[1;36m[PocketLinux]\u{1B}[0m جاري إقلاع \(profile.name) (\(defaultRAMMB) MB RAM)...\r\n".utf8))
        terminalRevision = terminal.revision
        startFlushTimer()

        let started: Bool = withOptionalCStrings(
            machineName, biosPath, kernelPath, initrdPath, drivePath, sharedPath, cmdline
        ) { mPtr, bPtr, kPtr, iPtr, dPtr, sPtr, cPtr in
            var cfg = TemuVMConfig(
                machine_name: mPtr,
                ram_mb: UInt32(max(32, min(1024, defaultRAMMB))),
                bios_path: bPtr,
                kernel_path: kPtr,
                initrd_path: iPtr,
                drive_path: dPtr,
                drive_writable: driveWritable,
                shared_dir: sPtr,
                cmdline: cPtr,
                enable_network: enableNetwork,
                cols: useCols,
                rows: useRows
            )
            return temu_vm_start(vm, &cfg)
        }

        if !started {
            runState = .error("تعذّر إنشاء خيط تشغيل الآلة الافتراضية.")
            stopFlushTimer()
        } else {
            triggerHaptic(.light)
        }
    }

    func stop() {
        guard let vm = vmBox.pointer else { return }
        if runState.isActive {
            runState = .stopping
            Task.detached(priority: .userInitiated) {
                temu_vm_stop(vm)
            }
            triggerHaptic(.medium)
        }
    }

    func restart() {
        guard let vm = vmBox.pointer else { return }
        let profile = activeProfile
        if runState.isActive {
            Task.detached(priority: .userInitiated) {
                temu_vm_stop(vm)
                await MainActor.run {
                    self.start(profile: profile)
                }
            }
        } else {
            start(profile: profile)
        }
    }

    func sendText(_ text: String) {
        guard let vm = vmBox.pointer, runState == .running else { return }
        var bytes: [UInt8] = []

        if ctrlLatched || altLatched {
            for char in text {
                if altLatched {
                    bytes.append(0x1B)
                }
                if ctrlLatched, let ascii = char.asciiValue {
                    if ascii >= 0x40 && ascii <= 0x7F {
                        bytes.append(ascii & 0x1F)
                    } else if ascii == 0x20 {
                        bytes.append(0x00)
                    } else {
                        bytes.append(ascii)
                    }
                } else {
                    bytes.append(contentsOf: String(char).utf8)
                }
                ctrlLatched = false
                altLatched = false
            }
        } else {
            bytes = Array(text.utf8)
        }

        guard !bytes.isEmpty else { return }
        bytes.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                temu_vm_send_input(vm, base, Int32(buf.count))
            }
        }
    }

    func sendRawBytes(_ bytes: [UInt8]) {
        guard let vm = vmBox.pointer, runState == .running, !bytes.isEmpty else { return }
        bytes.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                temu_vm_send_input(vm, base, Int32(buf.count))
            }
        }
        triggerHaptic(.soft)
    }

    func sendControlByte(_ asciiLetter: UInt8) {
        sendRawBytes([asciiLetter & 0x1F])
    }

    func resizeConsole(cols: Int, rows: Int) {
        let clampedCols = max(24, min(200, cols))
        let clampedRows = max(10, min(80, rows))
        guard clampedCols != lastCols || clampedRows != lastRows else { return }
        lastCols = clampedCols
        lastRows = clampedRows
        if let vm = vmBox.pointer {
            temu_vm_resize_console(vm, Int32(clampedCols), Int32(clampedRows))
        }
    }

    func clearTerminal() {
        terminal.clear()
        terminalRevision = terminal.revision
        triggerHaptic(.light)
    }

    func copyAllOutput() {
        UIPasteboard.general.string = terminal.plainText()
        triggerHaptic(.light)
    }

    func pasteFromClipboard() {
        if let str = UIPasteboard.general.string, !str.isEmpty {
            let normalized = str.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\n", with: "\r")
            sendText(normalized)
            triggerHaptic(.light)
        }
    }

    func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    private func handleNativeState(state: TemuVMState, exitCode: Int32, message: String) {
        switch state {
        case TEMU_STATE_STARTING:
            runState = .starting
        case TEMU_STATE_RUNNING:
            runState = .running
            startFlushTimer()
        case TEMU_STATE_STOPPING:
            runState = .stopping
        case TEMU_STATE_STOPPED:
            flushOutputNow()
            stopFlushTimer()
            runState = .stopped
            terminal.append(bytes: Array("\r\n\u{1B}[2m[تم إيقاف النظام - رمز الخروج \(exitCode)]\u{1B}[0m\r\n".utf8))
            terminalRevision = terminal.revision
        case TEMU_STATE_ERROR:
            flushOutputNow()
            stopFlushTimer()
            let errText = message.isEmpty ? "حدث خطأ غير معروف أثناء التشغيل." : message
            runState = .error(errText)
            terminal.append(bytes: Array("\r\n\u{1B}[1;31m[خطأ]\u{1B}[0m \(errText)\r\n".utf8))
            terminalRevision = terminal.revision
        default:
            break
        }
    }

    private func startFlushTimer() {
        flushTimer?.invalidate()
        flushTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.flushTick()
            }
        }
    }

    private func stopFlushTimer() {
        flushTimer?.invalidate()
        flushTimer = nil
    }

    private func flushTick() {
        flushOutputNow()
        statsCounter += 1
        if statsCounter >= 15, let vm = vmBox.pointer, runState == .running {
            statsCounter = 0
            let secs = Int(temu_vm_get_uptime_seconds(vm))
            let mins = secs / 60
            let rem = secs % 60
            uptimeText = String(format: "%02d:%02d", mins, rem)
            cyclesMillions = Double(temu_vm_get_cycles(vm)) / 1_000_000.0
        }
    }

    private func flushOutputNow() {
        let bytes = outputQueue.drain()
        if !bytes.isEmpty {
            terminal.append(bytes: bytes)
            terminalRevision = terminal.revision
        }
    }
}

private func withOptionalCStrings<R>(
    _ s1: String,
    _ s2: String,
    _ s3: String,
    _ s4: String?,
    _ s5: String?,
    _ s6: String?,
    _ s7: String,
    body: (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>,
           UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
           UnsafePointer<CChar>) -> R
) -> R {
    s1.withCString { p1 in
        s2.withCString { p2 in
            s3.withCString { p3 in
                withOptCString(s4) { p4 in
                    withOptCString(s5) { p5 in
                        withOptCString(s6) { p6 in
                            s7.withCString { p7 in
                                body(p1, p2, p3, p4, p5, p6, p7)
                            }
                        }
                    }
                }
            }
        }
    }
}

private func withOptCString<R>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
    if let value {
        return value.withCString { body($0) }
    } else {
        return body(nil)
    }
}
