import Foundation

enum ImageError: LocalizedError {
    case invalidURL
    case downloadFailed(String)
    case decompressionFailed(String)
    case missingFiles([String])

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "رابط صورة لينكس غير صالح."
        case .downloadFailed(let msg):
            return "فشل تحميل الصورة: \(msg)"
        case .decompressionFailed(let msg):
            return "فشل فك الضغط: \(msg)"
        case .missingFiles(let files):
            return "بعض الملفات المطلوبة غير موجودة: \(files.joined(separator: ", "))"
        }
    }
}

@MainActor
final class ImageManager: NSObject, ObservableObject {
    static let defaultArchiveURL = "https://bellard.org/tinyemu/diskimage-linux-riscv-2018-09-23.tar.gz"
    static let extractedFolderName = "diskimage-linux-riscv-2018-09-23"

    @Published var isDownloading = false
    @Published var downloadProgress: Double = 0
    @Published var statusText: String = ""
    @Published var lastError: String?
    @Published var installedProfiles: [VMProfile] = VMProfile.builtInProfiles
    @Published var diskUsageBytes: Int64 = 0

    let documentsRoot: URL
    let imagesDir: URL
    let sharedDir: URL

    private var downloadContinuation: CheckedContinuation<URL, Error>?
    private var downloadSession: URLSession?

    override init() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.documentsRoot = docs
        self.imagesDir = docs.appendingPathComponent("Images", isDirectory: true)
        self.sharedDir = docs.appendingPathComponent("Shared", isDirectory: true)

        super.init()

        try? fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        createWelcomeFileIfNeeded()
        loadCustomProfiles()
        refreshDiskUsage()
    }

    private func createWelcomeFileIfNeeded() {
        let readme = sharedDir.appendingPathComponent("README.txt")
        guard !FileManager.default.fileExists(atPath: readme.path) else { return }
        let content = """
        PocketLinux Shared Folder
        =========================
        Files placed here appear in the iPhone Files app under PocketLinux/Shared.
        Inside guest Linux, mount this folder with:
            mount -t 9p /dev/root /mnt
            ls /mnt
        """
        try? content.write(to: readme, atomically: true, encoding: .utf8)
    }

    func resolveFileURL(named fileName: String) -> URL {
        // Support absolute paths, direct Images/ files, or nested default archive folder
        if fileName.hasPrefix("/") {
            return URL(fileURLWithPath: fileName)
        }
        let direct = imagesDir.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        let nested = imagesDir.appendingPathComponent(Self.extractedFolderName).appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: nested.path) {
            return nested
        }
        let inDocs = documentsRoot.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: inDocs.path) {
            return inDocs
        }
        return direct
    }

    func missingFiles(for profile: VMProfile) -> [String] {
        let fm = FileManager.default
        var missing: [String] = []
        if !fm.fileExists(atPath: resolveFileURL(named: profile.biosFile).path) {
            missing.append(profile.biosFile)
        }
        if !fm.fileExists(atPath: resolveFileURL(named: profile.kernelFile).path) {
            missing.append(profile.kernelFile)
        }
        if let initrd = profile.initrdFile, !initrd.isEmpty,
           !fm.fileExists(atPath: resolveFileURL(named: initrd).path) {
            missing.append(initrd)
        }
        if let drive = profile.driveFile, !drive.isEmpty,
           !fm.fileExists(atPath: resolveFileURL(named: drive).path) {
            missing.append(drive)
        }
        return missing
    }

    func isReady(_ profile: VMProfile) -> Bool {
        missingFiles(for: profile).isEmpty
    }

    func downloadDefaultLinuxImage() async {
        guard !isDownloading else { return }
        guard let url = URL(string: Self.defaultArchiveURL) else {
            lastError = ImageError.invalidURL.localizedDescription
            return
        }

        isDownloading = true
        downloadProgress = 0
        lastError = nil
        statusText = "جاري تحميل نظام لينكس RISC-V (~8 MB)..."

        do {
            let tempGz = try await downloadFile(from: url)
            let tempTar = FileManager.default.temporaryDirectory
                .appendingPathComponent("pocketlinux-\(UUID().uuidString).tar")
            defer {
                try? FileManager.default.removeItem(at: tempGz)
                try? FileManager.default.removeItem(at: tempTar)
            }

            statusText = "جاري فك ضغط الأرشيف..."
            downloadProgress = 0.9

            let srcPath = tempGz.path
            let dstPath = tempTar.path
            let gunzipResult: (Bool, String) = await Task.detached(priority: .userInitiated) {
                var errBuf = [CChar](repeating: 0, count: 256)
                let ok = srcPath.withCString { srcPtr in
                    dstPath.withCString { dstPtr in
                        temu_gunzip_file(srcPtr, dstPtr, &errBuf, Int32(errBuf.count))
                    }
                }
                let errMsg = String(cString: errBuf)
                return (ok, errMsg)
            }.value

            guard gunzipResult.0 else {
                throw ImageError.decompressionFailed(gunzipResult.1)
            }

            statusText = "جاري تثبيت ملفات النواة ونظام الملفات..."
            downloadProgress = 0.95

            let destDir = self.imagesDir
            try await Task.detached(priority: .userInitiated) {
                try TarExtractor.extract(tarURL: tempTar, to: destDir)
            }.value

            refreshDiskUsage()
            downloadProgress = 1.0
            statusText = "تم التثبيت بنجاح! النظام جاهز للتشغيل."
        } catch {
            lastError = error.localizedDescription
            statusText = "تعذّر التثبيت."
        }

        isDownloading = false
    }

    func importFile(from sourceURL: URL) throws -> String {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        let targetURL = imagesDir.appendingPathComponent(sourceURL.lastPathComponent)
        if fm.fileExists(atPath: targetURL.path) {
            try fm.removeItem(at: targetURL)
        }
        try fm.copyItem(at: sourceURL, to: targetURL)
        refreshDiskUsage()
        return targetURL.lastPathComponent
    }

    func deleteDownloadedImages() {
        let fm = FileManager.default
        let folder = imagesDir.appendingPathComponent(Self.extractedFolderName)
        try? fm.removeItem(at: folder)
        refreshDiskUsage()
        statusText = "تم حذف الصور المحمّلة."
    }

    func addCustomProfile(_ profile: VMProfile) {
        installedProfiles.append(profile)
        saveCustomProfiles()
    }

    func removeCustomProfile(id: UUID) {
        installedProfiles.removeAll { $0.id == id && !$0.isBuiltIn }
        saveCustomProfiles()
    }

    private var customProfilesURL: URL {
        documentsRoot.appendingPathComponent("custom_profiles.json")
    }

    private func loadCustomProfiles() {
        var result = VMProfile.builtInProfiles
        if let data = try? Data(contentsOf: customProfilesURL),
           let custom = try? JSONDecoder().decode([VMProfile].self, from: data) {
            result.append(contentsOf: custom)
        }
        installedProfiles = result
    }

    private func saveCustomProfiles() {
        let custom = installedProfiles.filter { !$0.isBuiltIn }
        if let data = try? JSONEncoder().encode(custom) {
            try? data.write(to: customProfilesURL, options: .atomic)
        }
    }

    func refreshDiskUsage() {
        let fm = FileManager.default
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: imagesDir, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let fileURL as URL in enumerator {
                if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
        }
        diskUsageBytes = total
    }

    var formattedDiskUsage: String {
        ByteCountFormatter.string(fromByteCount: diskUsageBytes, countStyle: .file)
    }

    private func downloadFile(from url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.downloadContinuation = continuation
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 60
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.downloadSession = session
            let task = session.downloadTask(with: url)
            task.resume()
        }
    }
}

extension ImageManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession,
                                downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            self.downloadProgress = min(0.88, ratio * 0.88)
            let done = ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: totalBytesExpectedToWrite, countStyle: .file)
            self.statusText = "جاري التحميل: \(done) / \(total)"
        }
    }

    nonisolated func urlSession(_ session: URLSession,
                                downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        let stableTemp = fm.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString).tar.gz")
        do {
            try fm.copyItem(at: location, to: stableTemp)
            Task { @MainActor in
                let cont = self.downloadContinuation
                self.downloadContinuation = nil
                self.downloadSession?.invalidateAndCancel()
                self.downloadSession = nil
                cont?.resume(returning: stableTemp)
            }
        } catch {
            Task { @MainActor in
                let cont = self.downloadContinuation
                self.downloadContinuation = nil
                self.downloadSession?.invalidateAndCancel()
                self.downloadSession = nil
                cont?.resume(throwing: error)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession,
                                task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            let cont = self.downloadContinuation
            self.downloadContinuation = nil
            self.downloadSession?.invalidateAndCancel()
            self.downloadSession = nil
            cont?.resume(throwing: ImageError.downloadFailed(error.localizedDescription))
        }
    }
}
