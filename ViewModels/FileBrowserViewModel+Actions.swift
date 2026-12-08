import Foundation

/// 文件维护、文本编辑与传输进度的动作编排；状态属性定义在主类型中。
@MainActor
extension FileBrowserViewModel {
    /// 统一传输包装：负责进度回主线程、取消、错误提示与成功反馈。
    private func runTransfer<R>(
        description: String,
        operation: @escaping @Sendable (@Sendable (Double) -> Void) async throws -> R
    ) async -> R? {
        transferTask?.cancel()
        errorMessage = nil
        transferDescription = description
        transferProgress = 0

        let task = Task<R?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            do {
                let value = try await operation { fraction in
                    Task { @MainActor [weak self] in self?.transferProgress = min(max(fraction, 0), 1) }
                }
                self.transferProgress = nil
                self.transferDescription = nil
                HapticManager.notification(.success)
                return value
            } catch {
                self.transferProgress = nil
                self.transferDescription = nil
                self.report(error, log: "SFTP transfer failed")
                return nil
            }
        }
        transferTask = task
        let value = await task.value
        transferTask = nil
        return value
    }

    private func report(_ error: Error, log: String) {
        errorMessage = error.localizedDescription
        AppLogger.sftp.error("\(log): \(error.localizedDescription)")
        HapticManager.notification(.error)
    }

    // MARK: - 上传 / 下载

    func upload(from localURL: URL) async {
        let remotePath = RemoteFileItem.join(directory: currentPath, name: localURL.lastPathComponent)
        let description = String(localized: "Uploading \(localURL.lastPathComponent)")
        let service = sftpService
        let uploaded: Void? = await runTransfer(description: description) { progress in
            try await service.upload(from: localURL, to: remotePath, progress: progress)
        }
        guard uploaded != nil else { return }
        await loadDirectory(at: currentPath)
    }

    func download(_ item: RemoteFileItem) async {
        guard !item.isDirectory else { return }
        let description = String(localized: "Downloading \(item.name)")
        let service = sftpService
        let data = await runTransfer(description: description) { progress in
            try await service.download(at: item.path, progress: progress)
        }
        guard let data else { return }
        exportData = data
        exportFilename = item.name
    }

    func cancelTransfer() {
        transferTask?.cancel()
        transferDescription = String(localized: "Cancelling transfer…")
    }

    func createDirectory(named name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await sftpService.createDirectory(at: RemoteFileItem.join(directory: currentPath, name: trimmed))
            await loadDirectory(at: currentPath)
        } catch {
            report(error, log: "Create directory failed")
        }
    }

    // MARK: - 删除 / 重命名

    func confirmDelete() async {
        guard let item = deleteCandidate else { return }
        deleteCandidate = nil
        isLoading = true
        defer { isLoading = false }
        do {
            if item.isDirectory {
                try await sftpService.deleteDirectory(at: item.path)
            } else {
                try await sftpService.deleteFile(at: item.path)
            }
            HapticManager.notification(.success)
            await loadDirectory(at: currentPath)
        } catch {
            report(error, log: "SFTP delete failed")
        }
    }

    func requestRename(_ item: RemoteFileItem) {
        renameItem = item
        renameText = item.name
    }

    func confirmRename() async {
        guard let item = renameItem else { return }
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(localized: "Enter a new name or destination path.")
            return
        }
        let destination = trimmed.hasPrefix("/") || trimmed.hasPrefix("~")
            ? RemoteFileItem.normalized(path: trimmed)
            : RemoteFileItem.join(directory: currentPath, name: trimmed)
        guard destination != item.path else {
            renameItem = nil
            return
        }
        renameItem = nil
        isLoading = true
        defer { isLoading = false }
        do {
            try await sftpService.rename(from: item.path, to: destination)
            HapticManager.notification(.success)
            await loadDirectory(at: currentPath)
        } catch {
            report(error, log: "SFTP rename failed")
        }
    }

    // MARK: - 属性与权限

    func showDetails(_ item: RemoteFileItem) async {
        var updated = item
        if updated.permissions == nil {
            do {
                updated = updated.with(permissions: try await sftpService.getPermissions(at: item.path))
            } catch {
                report(error, log: "SFTP stat failed")
                return
            }
        }
        detailItem = updated
    }

    func updatePermissions(_ rawValue: UInt32) async {
        guard let item = detailItem else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await sftpService.setPermissions(at: item.path, permissions: rawValue)
            let refreshed = try await sftpService.listFiles(at: currentPath)
            files = refreshed
            detailItem = refreshed.first { $0.path == item.path } ?? item.with(permissions: rawValue)
            HapticManager.notification(.success)
        } catch {
            report(error, log: "SFTP chmod failed")
        }
    }

    // MARK: - 轻量文本查看 / 编辑

    func openTextEditor(_ item: RemoteFileItem) async {
        guard !item.isDirectory else { return }
        guard item.size <= Int64(SFTPService.maximumTextSize) else {
            errorMessage = String(localized: "This file is larger than 1 MB. Download it to view or edit locally.")
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let text = try await sftpService.readTextFile(at: item.path)
            editorText = text
            originalEditorText = text
            editorItem = item
        } catch {
            report(error, log: "SFTP text read failed")
        }
    }

    func saveTextEditor() async {
        guard let item = editorItem else { return }
        guard editorText != originalEditorText else {
            editorItem = nil
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            try await sftpService.writeTextFile(editorText, at: item.path)
            editorItem = nil
            HapticManager.notification(.success)
            await loadDirectory(at: currentPath)
        } catch {
            report(error, log: "SFTP text write failed")
        }
    }
}
