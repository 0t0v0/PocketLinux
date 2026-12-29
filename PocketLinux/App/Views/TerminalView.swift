import SwiftUI
import UIKit

struct TerminalView: View {
    @EnvironmentObject private var vmManager: LinuxVMManager
    let onOpenMachines: () -> Void

    @State private var keyboardActive = false
    @State private var showQuickCommands = false

    private let quickCommands: [(title: String, cmd: String)] = [
        ("معلومات النظام", "uname -a\n"),
        ("المعالج", "cat /proc/cpuinfo\n"),
        ("الذاكرة", "free -m\n"),
        ("عرض الملفات", "ls -la /\n"),
        ("ربط مجلد الآيفون", "mount -t 9p /dev/root /mnt && ls -la /mnt\n"),
        ("إعدادات الشبكة", "ifconfig\n"),
        ("إيقاف التشغيل", "poweroff -f\n")
    ]

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            ZStack {
                vmManager.theme.backgroundColor.ignoresSafeArea(edges: .horizontal)

                // Hidden native iOS keyboard capture field with autocorrect disabled
                TerminalKeyboardCapture(
                    isFocused: $keyboardActive,
                    onBytes: { bytes in
                        vmManager.sendRawBytes(bytes)
                    },
                    onText: { text in
                        vmManager.sendText(text)
                    }
                )
                .frame(width: 1, height: 1)
                .opacity(0.01)

                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: true) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(vmManager.terminal.attributedLines(
                                    theme: vmManager.theme,
                                    fontSize: CGFloat(vmManager.fontSize)
                                ))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                                .environment(\.layoutDirection, .leftToRight)

                                Color.clear
                                    .frame(height: 8)
                                    .id("TERMINAL_BOTTOM")
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if vmManager.runState == .running {
                                keyboardActive = true
                            }
                        }
                        .onChange(of: vmManager.terminalRevision) { _ in
                            proxy.scrollTo("TERMINAL_BOTTOM", anchor: .bottom)
                        }
                        .onAppear {
                            updateConsoleSize(for: geo.size)
                        }
                        .onChange(of: geo.size) { newSize in
                            updateConsoleSize(for: newSize)
                        }
                        .onChange(of: vmManager.fontSize) { _ in
                            updateConsoleSize(for: geo.size)
                        }
                    }
                }

                // First-run onboarding card when default image is not yet downloaded
                if !vmManager.imageManager.isReady(vmManager.activeProfile) && !vmManager.runState.isActive {
                    onboardingOverlay
                }
            }

            if vmManager.runState == .running && keyboardActive {
                ExtraKeysBar(onDismissKeyboard: { keyboardActive = false })
            } else {
                bottomActionStrip
            }
        }
        .background(vmManager.theme.backgroundColor)
        .sheet(isPresented: $showQuickCommands) {
            quickCommandsSheet
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(vmManager.runState.badgeColor)
                    .frame(width: 9, height: 9)
                Text(vmManager.runState.arabicLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.08)))

            VStack(alignment: .leading, spacing: 1) {
                Text(vmManager.activeProfile.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if vmManager.runState == .running {
                    Text("\(vmManager.uptimeText) • \(Int(vmManager.cyclesMillions))M cycles • \(vmManager.defaultRAMMB) MB")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.white.opacity(0.6))
                        .environment(\.layoutDirection, .leftToRight)
                }
            }

            Spacer()

            Menu {
                Button {
                    showQuickCommands = true
                } label: {
                    Label("أوامر سريعة", systemImage: "bolt.fill")
                }
                Button {
                    vmManager.copyAllOutput()
                } label: {
                    Label("نسخ المخرجات", systemImage: "doc.on.doc")
                }
                Button {
                    vmManager.pasteFromClipboard()
                } label: {
                    Label("لصق في الطرفية", systemImage: "doc.on.clipboard")
                }
                Button {
                    vmManager.clearTerminal()
                } label: {
                    Label("مسح الشاشة", systemImage: "trash")
                }
                if vmManager.runState.isActive {
                    Divider()
                    Button(role: .destructive) {
                        keyboardActive = false
                        vmManager.restart()
                    } label: {
                        Label("إعادة التشغيل", systemImage: "arrow.clockwise")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.85))
            }

            if vmManager.runState.isActive {
                Button {
                    keyboardActive = false
                    vmManager.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.red.opacity(0.85)))
                }
                .accessibilityLabel("إيقاف لينكس")
            } else {
                Button {
                    vmManager.start()
                    keyboardActive = true
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.black)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(vmManager.theme.accentColor))
                }
                .disabled(!vmManager.imageManager.isReady(vmManager.activeProfile))
                .opacity(vmManager.imageManager.isReady(vmManager.activeProfile) ? 1 : 0.45)
                .accessibilityLabel("تشغيل لينكس")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.55))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private var bottomActionStrip: some View {
        HStack(spacing: 10) {
            Button {
                keyboardActive = true
            } label: {
                Label("لوحة المفاتيح", systemImage: "keyboard")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.1)))
            }
            .disabled(vmManager.runState != .running)
            .opacity(vmManager.runState == .running ? 1 : 0.45)

            Button {
                showQuickCommands = true
            } label: {
                Label("أوامر سريعة", systemImage: "bolt.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(vmManager.theme.accentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9).fill(vmManager.theme.accentColor.opacity(0.14)))
            }
            .disabled(vmManager.runState != .running)
            .opacity(vmManager.runState == .running ? 1 : 0.45)

            Spacer()

            Button {
                vmManager.sendRawBytes([0x0D])
            } label: {
                Text("Enter ↵")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.08)))
            }
            .disabled(vmManager.runState != .running)
            .opacity(vmManager.runState == .running ? 1 : 0.45)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.55))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private var onboardingOverlay: some View {
        VStack(spacing: 16) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 40))
                .foregroundColor(vmManager.theme.accentColor)
                .padding(18)
                .background(Circle().fill(vmManager.theme.accentColor.opacity(0.14)))

            Text("مرحباً بك في PocketLinux")
                .font(.title2.bold())
                .foregroundColor(.white)

            Text("يشغّل التطبيق نواة لينكس حقيقية (RISC-V 64/32-بت) داخل الآيفون مباشرة باستخدام محاكي TinyEMU بدون الحاجة إلى JIT أو جلبريك.")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)

            if vmManager.imageManager.isDownloading {
                VStack(spacing: 8) {
                    ProgressView(value: vmManager.imageManager.downloadProgress)
                        .tint(vmManager.theme.accentColor)
                    Text(vmManager.imageManager.statusText)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.75))
                }
                .padding(.top, 4)
            } else {
                Button {
                    Task {
                        await vmManager.imageManager.downloadDefaultLinuxImage()
                        if vmManager.imageManager.isReady(vmManager.activeProfile) {
                            vmManager.start()
                            keyboardActive = true
                        }
                    }
                } label: {
                    Label("تحميل وتشغيل لينكس (~8 MB)", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(RoundedRectangle(cornerRadius: 12).fill(vmManager.theme.accentColor))
                }

                Button("أو استيراد صورة خاصة من الملفات") {
                    onOpenMachines()
                }
                .font(.caption.weight(.medium))
                .foregroundColor(.white.opacity(0.7))

                if let err = vmManager.imageManager.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(24)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.12), lineWidth: 1))
        )
        .padding(24)
    }

    private var quickCommandsSheet: some View {
        NavigationStack {
            List {
                ForEach(quickCommands, id: \.title) { item in
                    Button {
                        showQuickCommands = false
                        vmManager.sendText(item.cmd)
                        keyboardActive = true
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.headline)
                                .foregroundColor(.primary)
                            Text(item.cmd.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.caption.monospaced())
                                .foregroundColor(.secondary)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle("أوامر لينكس سريعة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("إغلاق") { showQuickCommands = false }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .presentationDetents([.medium])
    }

    private func updateConsoleSize(for size: CGSize) {
        let charWidth = max(6.0, CGFloat(vmManager.fontSize) * 0.62)
        let lineHeight = max(12.0, CGFloat(vmManager.fontSize) * 1.28)
        let cols = Int((size.width - 20) / charWidth)
        let rows = Int((size.height - 20) / lineHeight)
        vmManager.resizeConsole(cols: cols, rows: rows)
    }
}

/// Invisible UIKeyInput responder that routes iOS software & hardware keystrokes directly to Linux.
private struct TerminalKeyboardCapture: UIViewRepresentable {
    @Binding var isFocused: Bool
    let onBytes: ([UInt8]) -> Void
    let onText: (String) -> Void

    func makeUIView(context: Context) -> KeyCaptureView {
        let view = KeyCaptureView()
        view.onBytes = onBytes
        view.onText = onText
        view.onResign = {
            DispatchQueue.main.async {
                if isFocused { isFocused = false }
            }
        }
        return view
    }

    func updateUIView(_ uiView: KeyCaptureView, context: Context) {
        uiView.onBytes = onBytes
        uiView.onText = onText
        if isFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isFocused && uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
    }

    final class KeyCaptureView: UIView, UIKeyInput, UITextInputTraits {
        var onBytes: (([UInt8]) -> Void)?
        var onText: ((String) -> Void)?
        var onResign: (() -> Void)?

        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
        var keyboardAppearance: UIKeyboardAppearance = .dark
        var returnKeyType: UIReturnKeyType = .default

        override var canBecomeFirstResponder: Bool { true }

        var hasText: Bool { true }

        func insertText(_ text: String) {
            if text == "\n" {
                onBytes?([0x0D])
            } else {
                onText?(text)
            }
        }

        func deleteBackward() {
            onBytes?([0x7F])
        }

        override func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            onResign?()
            return result
        }

        override var keyCommands: [UIKeyCommand]? {
            [
                UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleUp)),
                UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleDown)),
                UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(handleLeft)),
                UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(handleRight)),
                UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEsc)),
                UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTab))
            ]
        }

        @objc private func handleUp() { onBytes?([0x1B, 0x5B, 0x41]) }
        @objc private func handleDown() { onBytes?([0x1B, 0x5B, 0x42]) }
        @objc private func handleRight() { onBytes?([0x1B, 0x5B, 0x43]) }
        @objc private func handleLeft() { onBytes?([0x1B, 0x5B, 0x44]) }
        @objc private func handleEsc() { onBytes?([0x1B]) }
        @objc private func handleTab() { onBytes?([0x09]) }
    }
}
