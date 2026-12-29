import SwiftUI

struct ExtraKeysBar: View {
    @EnvironmentObject private var vmManager: LinuxVMManager
    let onDismissKeyboard: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                keyButton("ESC") { vmManager.sendRawBytes([0x1B]) }
                keyButton("TAB") { vmManager.sendRawBytes([0x09]) }

                toggleKey("CTRL", isActive: vmManager.ctrlLatched) {
                    vmManager.ctrlLatched.toggle()
                    vmManager.triggerHaptic(.light)
                }
                toggleKey("ALT", isActive: vmManager.altLatched) {
                    vmManager.altLatched.toggle()
                    vmManager.triggerHaptic(.light)
                }

                Divider()
                    .frame(height: 20)
                    .overlay(Color.white.opacity(0.18))

                keyButton("^C", tint: .red.opacity(0.85)) { vmManager.sendControlByte(0x43) }
                keyButton("^D") { vmManager.sendControlByte(0x44) }
                keyButton("^L") { vmManager.sendControlByte(0x4C) }

                Divider()
                    .frame(height: 20)
                    .overlay(Color.white.opacity(0.18))

                arrowButton("arrow.left", bytes: [0x1B, 0x5B, 0x44])
                arrowButton("arrow.down", bytes: [0x1B, 0x5B, 0x42])
                arrowButton("arrow.up", bytes: [0x1B, 0x5B, 0x41])
                arrowButton("arrow.right", bytes: [0x1B, 0x5B, 0x43])

                Divider()
                    .frame(height: 20)
                    .overlay(Color.white.opacity(0.18))

                ForEach(["/", "|", "~", "-", "_", ":", ">", "$"], id: \.self) { symbol in
                    keyButton(symbol) { vmManager.sendText(symbol) }
                }

                Divider()
                    .frame(height: 20)
                    .overlay(Color.white.opacity(0.18))

                Button {
                    vmManager.pasteFromClipboard()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(minWidth: 36, minHeight: 32)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.12)))
                }

                Button {
                    onDismissKeyboard()
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .frame(minWidth: 36, minHeight: 32)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.10)))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.1))
                .frame(height: 0.5)
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func keyButton(_ label: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(tint)
                .padding(.horizontal, 9)
                .frame(minWidth: 34, minHeight: 32)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    private func toggleKey(_ label: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(isActive ? .black : .white)
                .padding(.horizontal, 9)
                .frame(minWidth: 42, minHeight: 32)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isActive ? vmManager.theme.accentColor : Color.white.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
    }

    private func arrowButton(_ systemImage: String, bytes: [UInt8]) -> some View {
        Button {
            vmManager.sendRawBytes(bytes)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .frame(minWidth: 34, minHeight: 32)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}
