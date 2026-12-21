import Foundation
import MacCareCore

struct ScanProgress: Sendable {
    let phase: String
    let scannedCount: Int
}

final class DiskScannerService: @unchecked Sendable {
    private let fileManager = FileManager.default

    func scanAll(
        settings: AppSettings,
        homeDirectory: String = NSHomeDirectory(),
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) -> [CleanupItem] {
        var results: [CleanupItem] = []
        let now = Date()
        var count = 0

        // 1. 카탈로그 기반 규칙 스캔 (개발자 캐시, 시스템·앱 캐시, 로컬 AI 모델)
        for rule in CleanupCatalog.rules {
            if Task.isCancelled { return results }
            progress(ScanProgress(phase: "\(rule.name) 확인 중…", scannedCount: count))
            let fullPath = (homeDirectory as NSString).appendingPathComponent(rule.relativePath)
            guard fileManager.fileExists(atPath: fullPath) else { continue }

            if rule.enumerateChildren {
                let children = scanChildren(
                    of: fullPath,
                    rule: rule,
                    homeDirectory: homeDirectory
                )
                results.append(contentsOf: children)
                count += children.count
            } else {
                let size = directorySize(atPath: fullPath)
                if size >= rule.minimumSizeBytes {
                    let modDate = modificationDate(atPath: fullPath)
                    results.append(
                        CleanupItem(
                            id: "\(rule.id)::\(fullPath)",
                            category: rule.category,
                            name: rule.name,
                            path: fullPath,
                            sizeBytes: size,
                            lastModified: modDate,
                            note: rule.note,
                            risk: rule.risk,
                            action: .trashPath,
                            recommendedSelected: rule.recommendedSelected
                        )
                    )
                    count += 1
                }
            }
        }

        // 2. 다운로드 폴더 (대용량 또는 오래된 항목) 및 휴지통
        if !Task.isCancelled {
            progress(ScanProgress(phase: "다운로드 · 휴지통 확인 중…", scannedCount: count))
            let downloadItems = scanDownloads(
                homeDirectory: homeDirectory,
                now: now,
                staleDays: settings.staleDaysThreshold,
                largeMB: settings.largeDownloadMBThreshold
            )
            results.append(contentsOf: downloadItems)
            count += downloadItems.count

            if let trashItem = scanTrash(homeDirectory: homeDirectory) {
                results.append(trashItem)
                count += 1
            }
        }

        // 3. 오래된 node_modules 스캔 (사용자 지정 루트, 중복 방지, 최대 깊이 제한)
        if !Task.isCancelled {
            progress(ScanProgress(phase: "오래된 node_modules 탐색 중…", scannedCount: count))
            let nodeModules = scanStaleNodeModules(
                roots: settings.devScanRoots,
                homeDirectory: homeDirectory,
                now: now,
                staleDays: settings.staleDaysThreshold
            )
            results.append(contentsOf: nodeModules)
            count += nodeModules.count
        }

        // 4. Docker 미사용 캐시/이미지 조회
        if !Task.isCancelled {
            progress(ScanProgress(phase: "Docker 캐시 조회 중…", scannedCount: count))
            results.append(contentsOf: scanDocker())
        }

        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func scanChildren(
        of parentPath: String,
        rule: CleanupRule,
        homeDirectory: String
    ) -> [CleanupItem] {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: parentPath) else {
            return []
        }

        var items: [CleanupItem] = []
        for name in entries {
            if Task.isCancelled { break }
            if name.hasPrefix(".") { continue }
            if rule.id == "sys-user-caches" && CleanupCatalog.excludedSystemCacheNames.contains(name) {
                continue
            }

            let childPath = (parentPath as NSString).appendingPathComponent(name)
            let size = entrySize(atPath: childPath)
            guard size >= rule.minimumSizeBytes else { continue }

            let modDate = modificationDate(atPath: childPath)
            let label = rule.category == .localAIModels ? "\(rule.name) · \(cleanHFName(name))" : name
            let note = rule.category == .localAIModels
                ? rule.note
                : "\(Formatters.shortPath(parentPath, homeDirectory: homeDirectory)) 하위 · \(rule.note)"

            items.append(
                CleanupItem(
                    id: "\(rule.id)::\(childPath)",
                    category: rule.category,
                    name: label,
                    path: childPath,
                    sizeBytes: size,
                    lastModified: modDate,
                    note: note,
                    risk: rule.risk,
                    action: .trashPath,
                    recommendedSelected: rule.recommendedSelected
                )
            )
        }
        return items
    }

    private func scanDownloads(
        homeDirectory: String,
        now: Date,
        staleDays: Int,
        largeMB: Int
    ) -> [CleanupItem] {
        let downloadsPath = (homeDirectory as NSString).appendingPathComponent("Downloads")
        guard let entries = try? fileManager.contentsOfDirectory(atPath: downloadsPath) else {
            return []
        }

        var items: [CleanupItem] = []
        for name in entries {
            if Task.isCancelled { break }
            if name.hasPrefix(".") { continue }
            let path = (downloadsPath as NSString).appendingPathComponent(name)
            let size = entrySize(atPath: path)
            let modDate = modificationDate(atPath: path)
            guard CleanupCatalog.shouldReportDownload(
                sizeBytes: size,
                lastModified: modDate,
                now: now,
                staleDaysThreshold: staleDays,
                largeMBThreshold: largeMB
            ) else {
                continue
            }

            let isLarge = size >= UInt64(max(1, largeMB)) * 1_000_000
            let reason = isLarge ? "\(largeMB)MB 이상 대용량 파일" : "\(staleDays)일 이상 경과"
            items.append(
                CleanupItem(
                    id: "download::\(path)",
                    category: .downloadsAndTrash,
                    name: name,
                    path: path,
                    sizeBytes: size,
                    lastModified: modDate,
                    note: "다운로드 폴더 · \(reason) (직접 확인 후 선택)",
                    risk: .review,
                    action: .trashPath,
                    recommendedSelected: false
                )
            )
        }
        return items
    }

    private func scanTrash(homeDirectory: String) -> CleanupItem? {
        let trashPath = (homeDirectory as NSString).appendingPathComponent(".Trash")
        guard fileManager.fileExists(atPath: trashPath) else { return nil }
        let size = directorySize(atPath: trashPath)
        guard size >= 1_000_000 else { return nil }
        return CleanupItem(
            id: "trash::\(trashPath)",
            category: .downloadsAndTrash,
            name: "휴지통 비우기",
            path: trashPath,
            sizeBytes: size,
            lastModified: modificationDate(atPath: trashPath),
            note: "비우면 복구할 수 없습니다 · 별도 확인 후 실행",
            risk: .destructive,
            action: .emptyTrash,
            recommendedSelected: false
        )
    }

    private func scanStaleNodeModules(
        roots: [String],
        homeDirectory: String,
        now: Date,
        staleDays: Int
    ) -> [CleanupItem] {
        var visited = Set<String>()
        var items: [CleanupItem] = []

        for rawRoot in roots {
            if Task.isCancelled { break }
            let expanded = (rawRoot as NSString).expandingTildeInPath
            let standardized = CleanupSafety.standardize(expanded)
            guard !visited.contains(standardized) else { continue }
            visited.insert(standardized)

            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: standardized, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            let rootURL = URL(fileURLWithPath: standardized)
            let rootDepth = rootURL.pathComponents.count
            let maxDepth = 5

            guard let enumerator = fileManager.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                continue
            }

            while let next = enumerator.nextObject() as? URL {
                if Task.isCancelled { break }
                let depth = next.pathComponents.count - rootDepth
                if depth > maxDepth {
                    enumerator.skipDescendants()
                    continue
                }

                let values = try? next.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }

                let name = next.lastPathComponent
                if CleanupCatalog.skippedWalkDirectoryNames.contains(name) {
                    enumerator.skipDescendants()
                    continue
                }

                if name == "node_modules" {
                    enumerator.skipDescendants()
                    let projectURL = next.deletingLastPathComponent()
                    let projectDate = latestProjectModificationDate(projectURL: projectURL, fallback: values?.contentModificationDate)
                    guard CleanupCatalog.shouldReportStaleNodeModules(
                        lastModified: projectDate,
                        now: now,
                        staleDaysThreshold: staleDays
                    ) else {
                        continue
                    }

                    let size = directorySize(atPath: next.path)
                    guard size >= 20_000_000 else { continue }

                    let projectName = projectURL.lastPathComponent
                    let shortProject = Formatters.shortPath(projectURL.path, homeDirectory: homeDirectory)
                    items.append(
                        CleanupItem(
                            id: "node_modules::\(next.path)",
                            category: .staleNodeModules,
                            name: "\(projectName) / node_modules",
                            path: next.path,
                            sizeBytes: size,
                            lastModified: projectDate,
                            note: "\(shortProject) · `npm install`로 복구 가능",
                            risk: .review,
                            action: .trashPath,
                            recommendedSelected: false
                        )
                    )
                }
            }
        }
        return items
    }

    private func scanDocker() -> [CleanupItem] {
        guard let dockerPath = ProcessRunner.findDockerExecutable() else { return [] }
        guard let result = ProcessRunner.run(
            executable: dockerPath,
            arguments: ["system", "df", "--format", "{{.Type}}|{{.Reclaimable}}"],
            timeoutSeconds: 6.0
        ), result.exitCode == 0 else {
            return []
        }

        let summary = MetricsParsers.parseDockerDF(result.stdout)
        guard summary.available else { return [] }

        var items: [CleanupItem] = []
        if summary.buildCacheReclaimableBytes >= 50_000_000 {
            items.append(
                CleanupItem(
                    id: "docker::builder",
                    category: .docker,
                    name: "Docker 빌드 캐시 정리",
                    path: "docker builder prune -f",
                    sizeBytes: summary.buildCacheReclaimableBytes,
                    lastModified: nil,
                    note: "미사용 빌드 레이어 캐시 제거 (다음 빌드 시 재생성)",
                    risk: .destructive,
                    action: .dockerPruneBuilder,
                    recommendedSelected: false
                )
            )
        }
        if summary.imagesReclaimableBytes >= 50_000_000 {
            items.append(
                CleanupItem(
                    id: "docker::images",
                    category: .docker,
                    name: "Docker 미사용 이미지 정리",
                    path: "docker image prune -a -f",
                    sizeBytes: summary.imagesReclaimableBytes,
                    lastModified: nil,
                    note: "현재 컨테이너가 쓰지 않는 이미지 삭제 (주의)",
                    risk: .destructive,
                    action: .dockerPruneImages,
                    recommendedSelected: false
                )
            )
        }
        return items
    }

    private func latestProjectModificationDate(projectURL: URL, fallback: Date?) -> Date? {
        var latest = fallback
        let markers = ["package.json", "pnpm-lock.yaml", "package-lock.json", "yarn.lock", ".git/HEAD"]
        for marker in markers {
            let url = projectURL.appendingPathComponent(marker)
            if let date = modificationDate(atPath: url.path) {
                if latest == nil || date > latest! {
                    latest = date
                }
            }
        }
        return latest
    }

    private func cleanHFName(_ raw: String) -> String {
        if raw.hasPrefix("models--") {
            return raw.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
        }
        return raw
    }

    private func entrySize(atPath path: String) -> UInt64 {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if isDir.boolValue {
            return directorySize(atPath: path)
        }
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        return UInt64(max(0, values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize ?? 0))
    }

    private func directorySize(atPath path: String) -> UInt64 {
        let rootURL = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }

        var total: UInt64 = 0
        var inspected = 0
        let hardLimit = 180_000

        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled { break }
            inspected += 1
            if inspected > hardLimit { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true else {
                continue
            }
            let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
            total &+= UInt64(max(0, bytes))
        }
        return total
    }

    private func modificationDate(atPath path: String) -> Date? {
        let attrs = try? fileManager.attributesOfItem(atPath: path)
        return attrs?[.modificationDate] as? Date
    }
}
