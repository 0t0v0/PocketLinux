import SwiftUI
import UniformTypeIdentifiers

struct MachinesView: View {
    @EnvironmentObject private var vmManager: LinuxVMManager
    let onLaunchVM: (VMProfile) -> Void

    @State private var showFileImporter = false
    @State private var showNewProfileSheet = false
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if vmManager.imageManager.isDownloading {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: vmManager.imageManager.downloadProgress)
                                .tint(vmManager.theme.accentColor)
                            Text(vmManager.imageManager.statusText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button {
                            Task { await vmManager.imageManager.downloadDefaultLinuxImage() }
                        } label: {
                            Label("تحميل حزمة لينكس الرسمية (RISC-V 64/32-بت)", systemImage: "arrow.down.circle.fill")
                                .foregroundColor(vmManager.theme.accentColor)
                        }
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("استيراد ملفات نواة أو قرص من تطبيق الملفات", systemImage: "folder.badge.plus")
                    }

                    Button {
                        showNewProfileSheet = true
                    } label: {
                        Label("إنشاء ملف آلة افتراضية مخصّص", systemImage: "plus.rectangle.on.rectangle")
                    }

                    HStack {
                        Text("المساحة المستخدمة")
                        Spacer()
                        Text(vmManager.imageManager.formattedDiskUsage)
                            .foregroundColor(.secondary)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                } header: {
                    Text("إدارة الصور والملفات")
                } footer: {
                    Text("يمكنك أيضاً نسخ ملفات الصور إلى مجلد PocketLinux/Images أو مشاركة الملفات مع لينكس عبر PocketLinux/Shared في تطبيق الملفات.")
                }

                Section("الأنظمة المتوفرة") {
                    ForEach(vmManager.imageManager.installedProfiles) { profile in
                        let ready = vmManager.imageManager.isReady(profile)
                        HStack(spacing: 12) {
                            Image(systemName: profile.architecture == .riscv64 ? "cpu.fill" : "memorychip.fill")
                                .font(.title2)
                                .foregroundColor(ready ? vmManager.theme.accentColor : .secondary)
                                .frame(width: 40, height: 40)
                                .background(
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill((ready ? vmManager.theme.accentColor : Color.gray).opacity(0.14))
                                )

                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.name)
                                    .font(.headline)
                                Text(profile.subtitle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                HStack(spacing: 6) {
                                    Text(profile.architecture.displayName)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.white.opacity(0.08)))
                                    Text(ready ? "جاهز" : "يحتاج تحميل")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(ready ? vmManager.theme.accentColor : .orange)
                                }
                            }

                            Spacer()

                            Button {
                                onLaunchVM(profile)
                            } label: {
                                Text("تشغيل")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(ready ? .black : .secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(ready ? vmManager.theme.accentColor : Color.white.opacity(0.1)))
                            }
                            .buttonStyle(.plain)
                            .disabled(!ready)
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing) {
                            if !profile.isBuiltIn {
                                Button(role: .destructive) {
                                    vmManager.imageManager.removeCustomProfile(id: profile.id)
                                } label: {
                                    Label("حذف", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                if vmManager.imageManager.diskUsageBytes > 0 {
                    Section {
                        Button(role: .destructive) {
                            if vmManager.runState.isActive {
                                vmManager.stop()
                            }
                            vmManager.imageManager.deleteDownloadedImages()
                        } label: {
                            Label("حذف حزمة الصور المحمّلة", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("الأنظمة")
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    var imported: [String] = []
                    for url in urls {
                        do {
                            imported.append(try vmManager.imageManager.importFile(from: url))
                        } catch {
                            alertMessage = "فشل الاستيراد: \(error.localizedDescription)"
                            return
                        }
                    }
                    alertMessage = "تم استيراد الملفات بنجاح:\n\(imported.joined(separator: "\n"))"
                case .failure(let error):
                    alertMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $showNewProfileSheet) {
                NewProfileSheet { profile in
                    vmManager.imageManager.addCustomProfile(profile)
                }
            }
            .alert("تنبيه", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("حسناً", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }
}

private struct NewProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCreate: (VMProfile) -> Void

    @State private var name = "نظام لينكس مخصّص"
    @State private var arch: VMArchitecture = .riscv64
    @State private var ramMB = 128
    @State private var biosFile = "bbl64.bin"
    @State private var kernelFile = "kernel-riscv64.bin"
    @State private var driveFile = "root-riscv64.bin"
    @State private var cmdline = "console=hvc0 root=/dev/vda rw"

    var body: some View {
        NavigationStack {
            Form {
                Section("معلومات أساسية") {
                    TextField("اسم النظام", text: $name)
                    Picker("المعمارية", selection: $arch) {
                        ForEach(VMArchitecture.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    Stepper("الذاكرة: \(ramMB) MB", value: $ramMB, in: 32...512, step: 32)
                }

                Section("أسماء الملفات داخل مجلد Images") {
                    TextField("ملف BIOS (bbl)", text: $biosFile)
                        .environment(\.layoutDirection, .leftToRight)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("ملف النواة (Kernel)", text: $kernelFile)
                        .environment(\.layoutDirection, .leftToRight)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("ملف القرص (RootFS)", text: $driveFile)
                        .environment(\.layoutDirection, .leftToRight)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("سطر إقلاع النواة (cmdline)", text: $cmdline)
                        .environment(\.layoutDirection, .leftToRight)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("نظام مخصّص")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("حفظ") {
                        let profile = VMProfile(
                            id: UUID(),
                            name: name.isEmpty ? "نظام مخصّص" : name,
                            subtitle: "\(arch.displayName) • \(ramMB) MB",
                            architecture: arch,
                            ramMB: ramMB,
                            biosFile: biosFile,
                            kernelFile: kernelFile,
                            initrdFile: nil,
                            driveFile: driveFile.isEmpty ? nil : driveFile,
                            cmdline: cmdline,
                            driveWritable: false,
                            enableNetwork: true,
                            enableSharedFolder: true,
                            isBuiltIn: false
                        )
                        onCreate(profile)
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}
