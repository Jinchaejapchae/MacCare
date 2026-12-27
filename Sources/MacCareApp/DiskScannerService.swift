import Foundation
import AppKit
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

        // 1. 삭제된 앱 잔여물 스캔 (Application Support, Caches, Preferences, LaunchAgents, Containers 등)
        if !Task.isCancelled {
            progress(ScanProgress(phase: "삭제된 앱 잔여물 확인 중…", scannedCount: count))
            let leftovers = scanAppLeftovers(homeDirectory: homeDirectory)
            results.append(contentsOf: leftovers)
            count += leftovers.count
        }

        // 2. 카탈로그 기반 규칙 스캔 (개발자 캐시, 시스템·앱 캐시, 로컬 AI 모델)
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

        // 3. 다운로드 폴더 (설치 파일 · 대용량 · 오래된 항목) 및 휴지통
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

        // 4. 오래된 node_modules 스캔 (사용자 지정 루트, 중복 방지, 최대 깊이 제한)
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

        // 5. Docker 미사용 캐시/이미지 조회
        if !Task.isCancelled {
            progress(ScanProgress(phase: "Docker 캐시 조회 중…", scannedCount: count))
            results.append(contentsOf: scanDocker())
        }

        // 같은 경로가 appLeftovers와 systemCaches에 중복 노출되지 않도록 먼저 발견된 항목 우선 유지
        var seenPaths = Set<String>()
        let deduped = results.filter { item in
            let key = CleanupSafety.standardize(item.path).lowercased()
            if seenPaths.contains(key) { return false }
            seenPaths.insert(key)
            return true
        }
        return deduped.sorted { $0.sizeBytes > $1.sizeBytes }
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
                largeMBThreshold: largeMB,
                fileName: name
            ) else {
                continue
            }

            let isInstaller = CleanupCatalog.isInstallerFile(name)
            let isLarge = size >= UInt64(max(1, largeMB)) * 1_000_000
            let ext = (name as NSString).pathExtension.lowercased()
            let reason: String
            if isInstaller {
                reason = "설치 끝난 설치 파일(.\(ext))"
            } else if isLarge {
                reason = "\(largeMB)MB 이상 대용량 파일"
            } else {
                reason = "\(staleDays)일 이상 경과"
            }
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

    private func directorySize(
        atPath path: String,
        hardLimit: Int = 180_000,
        deadline: Date? = nil
    ) -> UInt64 {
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

        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled { break }
            if let deadline, Date() >= deadline { break }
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

    /// 리소스 1% 미만 목표의 초저부하 자동 감지 스캔.
    /// 오직 안전한 개발자 캐시(recreatable) 중 작업 중이지 않고 유예 시간이 지난 항목만 후보로 반환한다.
    func scanAutoSafeCandidates(
        settings: AppSettings,
        activeProcessCommands: [String],
        diskUsedPercent: Double,
        snoozedPaths: [String: Date],
        homeDirectory: String = NSHomeDirectory(),
        timeBudgetSeconds: TimeInterval = 1.5
    ) -> [AutoCleanupCandidate] {
        let now = Date()
        let deadline = now.addingTimeInterval(timeBudgetSeconds)
        let activeRuleIDs = AutoCleanPolicy.activeRuleIDs(fromProcessCommands: activeProcessCommands)
        let minBytes = UInt64(max(10, settings.autoMonitorMinSizeMB)) * 1_000_000

        var candidates: [CleanupItem] = []
        for rule in AutoCleanPolicy.autoSafeRules {
            if Task.isCancelled || Date() >= deadline { break }
            if activeRuleIDs.contains(rule.id) { continue }

            let fullPath = (homeDirectory as NSString).appendingPathComponent(rule.relativePath)
            guard fileManager.fileExists(atPath: fullPath) else { continue }
            guard CleanupSafety.validateTrashTarget(
                path: fullPath,
                homeDirectory: homeDirectory,
                resolvedPath: URL(fileURLWithPath: fullPath).resolvingSymlinksInPath().path
            ).isAllowed else {
                continue
            }

            let modDate = modificationDate(atPath: fullPath)
            guard AutoCleanPolicy.isPastGracePeriod(
                lastModified: modDate,
                now: now,
                graceHours: settings.autoMonitorGraceHours
            ) else {
                continue
            }

            let size = directorySize(atPath: fullPath, hardLimit: 20_000, deadline: deadline)
            guard size >= minBytes else { continue }

            candidates.append(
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
                    recommendedSelected: true
                )
            )
        }

        return AutoCleanPolicy.buildProposal(
            candidates: candidates,
            activeRuleIDs: activeRuleIDs,
            snoozedPaths: snoozedPaths,
            now: now,
            settings: settings,
            diskUsedPercent: diskUsedPercent
        )
    }

    /// 종료된 앱의 안전한 재생성 캐시 폴더만 짧은 시간 예산(기본 1.2초) 안에서 조회한다.
    func scanQuitCaches(
        bundleID: String,
        appName: String,
        minSizeMB: Int,
        excluded: [String],
        homeDirectory: String = NSHomeDirectory(),
        timeBudgetSeconds: TimeInterval = 1.2
    ) -> [CleanupItem] {
        let candidatePaths = AppQuitCachePolicy.candidateCachePaths(
            bundleID: bundleID,
            appName: appName,
            homeDirectory: homeDirectory,
            excluded: excluded
        )
        guard !candidatePaths.isEmpty else { return [] }

        let deadline = Date().addingTimeInterval(timeBudgetSeconds)
        let totalThresholdBytes = UInt64(max(1, minSizeMB)) * 1_000_000
        let labelBase = appName.isEmpty ? bundleID : appName

        var found: [CleanupItem] = []
        var totalSize: UInt64 = 0

        for path in candidatePaths {
            if Task.isCancelled || Date() >= deadline { break }
            guard fileManager.fileExists(atPath: path) else { continue }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard CleanupSafety.validateTrashTarget(
                path: path,
                homeDirectory: homeDirectory,
                resolvedPath: resolved
            ).isAllowed else {
                continue
            }

            let size = directorySize(atPath: path, hardLimit: 20_000, deadline: deadline)
            guard size >= 512_000 else { continue }
            totalSize &+= size

            let leaf = (path as NSString).lastPathComponent
            let short = Formatters.shortPath(path, homeDirectory: homeDirectory)
            found.append(
                CleanupItem(
                    id: "quit-cache::\(path)",
                    category: .systemCaches,
                    name: "\(labelBase) · \(leaf)",
                    path: path,
                    sizeBytes: size,
                    lastModified: modificationDate(atPath: path),
                    note: "앱 종료 감지(\(short)) · 재생성 가능한 캐시 전용 폴더",
                    risk: .safe,
                    action: .trashPath,
                    recommendedSelected: true
                )
            )
        }

        guard totalSize >= totalThresholdBytes else { return [] }
        return found.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private func scanAppLeftovers(homeDirectory: String) -> [CleanupItem] {
        let installedApps = collectInstalledApps(homeDirectory: homeDirectory)
        let runningBundleIDs = Set(
            NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
        )

        var items: [CleanupItem] = []
        for location in LeftoverLocation.allCases {
            if Task.isCancelled { break }
            let dirPath = (homeDirectory as NSString).appendingPathComponent(location.relativePath)
            guard let entries = try? fileManager.contentsOfDirectory(atPath: dirPath) else {
                continue
            }

            for entryName in entries {
                if Task.isCancelled { break }
                if entryName.hasPrefix(".") { continue }
                guard AppLeftoversMatcher.isOrphaned(
                    entryName: entryName,
                    installedApps: installedApps,
                    runningBundleIDs: runningBundleIDs
                ) else {
                    continue
                }

                let fullPath = (dirPath as NSString).appendingPathComponent(entryName)
                guard CleanupSafety.validateTrashTarget(
                    path: fullPath,
                    homeDirectory: homeDirectory,
                    resolvedPath: URL(fileURLWithPath: fullPath).resolvingSymlinksInPath().path
                ).isAllowed else {
                    continue
                }

                let size = entrySize(atPath: fullPath)
                guard size >= location.minimumSizeBytes else { continue }

                let modDate = modificationDate(atPath: fullPath)
                let normalizedID = AppLeftoversMatcher.normalizeIdentifier(from: entryName)
                let note: String
                if location == .launchAgents {
                    note = "삭제된 앱(\(normalizedID))의 백그라운드 자동실행 plist · 확인 후 휴지통 이동"
                } else {
                    note = "설치 목록에 없는 앱(\(normalizedID))의 잔여 파일 · 확인 후 선택"
                }

                items.append(
                    CleanupItem(
                        id: "leftover::\(location.rawValue)::\(fullPath)",
                        category: .appLeftovers,
                        name: AppLeftoversMatcher.displayLabel(for: entryName, location: location),
                        path: fullPath,
                        sizeBytes: size,
                        lastModified: modDate,
                        note: note,
                        risk: .review,
                        action: .trashPath,
                        recommendedSelected: false
                    )
                )
            }
        }
        return items
    }

    private func collectInstalledApps(homeDirectory: String) -> [InstalledAppRecord] {
        let roots = [
            "/Applications",
            "/Applications/Utilities",
            "/Applications/Setapp",
            "/System/Applications",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices",
            (homeDirectory as NSString).appendingPathComponent("Applications")
        ]

        var records = Set<InstalledAppRecord>()
        for root in roots {
            collectAppBundles(in: root, maxDepth: 2, into: &records)
        }
        return Array(records)
    }

    private func collectAppBundles(
        in directoryPath: String,
        maxDepth: Int,
        into records: inout Set<InstalledAppRecord>
    ) {
        guard maxDepth >= 0, let entries = try? fileManager.contentsOfDirectory(atPath: directoryPath) else {
            return
        }

        for entry in entries {
            let fullPath = (directoryPath as NSString).appendingPathComponent(entry)
            if entry.lowercased().hasSuffix(".app") {
                let appName = String(entry.dropLast(4))
                let plistPath = (fullPath as NSString).appendingPathComponent("Contents/Info.plist")
                var bundleID = ""
                var displayName = appName
                if let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
                   let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                    bundleID = (dict["CFBundleIdentifier"] as? String) ?? ""
                    if let name = dict["CFBundleDisplayName"] as? String, !name.isEmpty {
                        displayName = name
                    } else if let name = dict["CFBundleName"] as? String, !name.isEmpty {
                        displayName = name
                    }
                }
                records.insert(InstalledAppRecord(bundleID: bundleID, name: displayName))
                if displayName.lowercased() != appName.lowercased() {
                    records.insert(InstalledAppRecord(bundleID: bundleID, name: appName))
                }
                continue
            }

            if maxDepth > 0 && !entry.hasPrefix(".") {
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue {
                    collectAppBundles(in: fullPath, maxDepth: maxDepth - 1, into: &records)
                }
            }
        }
    }

    private func modificationDate(atPath path: String) -> Date? {
        let attrs = try? fileManager.attributesOfItem(atPath: path)
        return attrs?[.modificationDate] as? Date
    }
}
