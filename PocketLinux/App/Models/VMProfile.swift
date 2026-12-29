import Foundation
import SwiftUI

enum VMArchitecture: String, Codable, CaseIterable, Identifiable {
    case riscv64 = "riscv64"
    case riscv32 = "riscv32"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .riscv64: return "RISC-V 64-بت"
        case .riscv32: return "RISC-V 32-بت"
        }
    }
}

struct VMProfile: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var subtitle: String
    var architecture: VMArchitecture
    var ramMB: Int
    var biosFile: String
    var kernelFile: String
    var initrdFile: String?
    var driveFile: String?
    var cmdline: String
    var driveWritable: Bool
    var enableNetwork: Bool
    var enableSharedFolder: Bool
    var isBuiltIn: Bool

    static let riscv64Default = VMProfile(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111164")!,
        name: "لينكس RISC-V 64-بت",
        subtitle: "نواة Linux 4.15 • BusyBox • أداء متوازن",
        architecture: .riscv64,
        ramMB: 128,
        biosFile: "bbl64.bin",
        kernelFile: "kernel-riscv64.bin",
        initrdFile: nil,
        driveFile: "root-riscv64.bin",
        cmdline: "console=hvc0 root=/dev/vda rw",
        driveWritable: false,
        enableNetwork: true,
        enableSharedFolder: true,
        isBuiltIn: true
    )

    static let riscv32Default = VMProfile(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111132")!,
        name: "لينكس RISC-V 32-بت",
        subtitle: "نواة Linux 4.15 • خفيف للذاكرة المنخفضة",
        architecture: .riscv32,
        ramMB: 96,
        biosFile: "bbl32.bin",
        kernelFile: "kernel-riscv32.bin",
        initrdFile: nil,
        driveFile: "root-riscv32.bin",
        cmdline: "console=hvc0 root=/dev/vda rw",
        driveWritable: false,
        enableNetwork: true,
        enableSharedFolder: true,
        isBuiltIn: true
    )

    static let builtInProfiles: [VMProfile] = [
        .riscv64Default,
        .riscv32Default
    ]
}

enum TerminalTheme: String, CaseIterable, Identifiable, Codable {
    case obsidian
    case matrix
    case amber
    case solarized

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .obsidian: return "أوبسيديان"
        case .matrix: return "ماتريكس أخضر"
        case .amber: return "كهرماني كلاسيكي"
        case .solarized: return "سولاريزد داكن"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .obsidian: return Color(red: 0.05, green: 0.06, blue: 0.08)
        case .matrix: return Color(red: 0.02, green: 0.05, blue: 0.03)
        case .amber: return Color(red: 0.07, green: 0.05, blue: 0.02)
        case .solarized: return Color(red: 0.00, green: 0.17, blue: 0.21)
        }
    }

    var foregroundColor: Color {
        switch self {
        case .obsidian: return Color(red: 0.88, green: 0.91, blue: 0.95)
        case .matrix: return Color(red: 0.28, green: 0.94, blue: 0.52)
        case .amber: return Color(red: 1.00, green: 0.72, blue: 0.25)
        case .solarized: return Color(red: 0.58, green: 0.63, blue: 0.63)
        }
    }

    var accentColor: Color {
        switch self {
        case .obsidian: return Color(red: 0.18, green: 0.88, blue: 0.53)
        case .matrix: return Color(red: 0.18, green: 0.98, blue: 0.45)
        case .amber: return Color(red: 1.00, green: 0.62, blue: 0.16)
        case .solarized: return Color(red: 0.16, green: 0.63, blue: 0.60)
        }
    }
}
