import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var vmManager: LinuxVMManager

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("ذاكرة الوصول العشوائي (RAM)")
                            Spacer()
                            Text("\(vmManager.defaultRAMMB) MB")
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundColor(vmManager.theme.accentColor)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(vmManager.defaultRAMMB) },
                                set: { vmManager.defaultRAMMB = Int($0) }
                            ),
                            in: 64...512,
                            step: 32
                        )
                        .tint(vmManager.theme.accentColor)
                    }

                    Toggle("تفعيل الشبكة (SLIRP NAT)", isOn: $vmManager.enableNetwork)
                    Toggle("حفظ التغييرات على القرص (وضع RW)", isOn: $vmManager.driveWritable)
                    Toggle("مشاركة مجلد الآيفون (virtio-9p)", isOn: $vmManager.enableSharedFolder)
                } header: {
                    Text("إعدادات الآلة الافتراضية")
                } footer: {
                    Text("عند تعطيل وضع RW يعمل القرص بوضع اللقطة الآمنة (Snapshot)، أي تبقى الصورة الأصلية سليمة بعد إغلاق التطبيق. التغييرات تُطبَّق عند إعادة التشغيل.")
                }

                Section("مظهر الطرفية") {
                    Picker("السمة اللونية", selection: Binding(
                        get: { vmManager.theme },
                        set: { vmManager.theme = $0 }
                    )) {
                        ForEach(TerminalTheme.allCases) { theme in
                            HStack {
                                Circle()
                                    .fill(theme.accentColor)
                                    .frame(width: 10, height: 10)
                                Text(theme.displayName)
                            }
                            .tag(theme)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("حجم الخط")
                            Spacer()
                            Text("\(Int(vmManager.fontSize)) pt")
                                .foregroundColor(.secondary)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        Slider(value: $vmManager.fontSize, in: 9...20, step: 1)
                            .tint(vmManager.theme.accentColor)
                    }

                    Toggle("الاهتزاز اللمسي للمفاتيح", isOn: $vmManager.hapticsEnabled)

                    // Live preview box
                    Text("~ # uname -a\nLinux localhost 4.15.0 riscv64 GNU/Linux")
                        .font(.system(size: CGFloat(vmManager.fontSize), design: .monospaced))
                        .foregroundColor(vmManager.theme.foregroundColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(vmManager.theme.backgroundColor))
                        .environment(\.layoutDirection, .leftToRight)
                }

                Section("دليل سريع") {
                    LabeledContent("ربط الملفات المشتركة") {
                        Text("mount -t 9p /dev/root /mnt")
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    LabeledContent("عنوان الشبكة الافتراضي") {
                        Text("10.0.2.15")
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    LabeledContent("إيقاف التشغيل الآمن") {
                        Text("poweroff -f")
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }

                Section("حول PocketLinux") {
                    LabeledContent("الإصدار", value: "1.0.0")
                    LabeledContent("نواة المحاكاة", value: "TinyEMU (MIT)")
                    LabeledContent("وضع التنفيذ", value: "Interpreter (بدون JIT)")
                }
            }
            .navigationTitle("الإعدادات")
        }
    }
}
