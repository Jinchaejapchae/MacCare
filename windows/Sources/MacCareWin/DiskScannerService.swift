#if os(Windows)
import Foundation
import WinSDK
import MacCareCore
import MacCareWinCore

struct ScanProgress: Sendable {
    let phase: String
    let scannedCount: Int
}

/// 맥 `DiskScannerService`의 Windows 판. 스캔은 읽기 전용(Dry-Run)이고, 맥과 같은 순서로 찾는다.
final class DiskScannerService: @unchecked Sendable {
    private let fileManager = FileManager.default

    func scanAll(
        settings: AppSettings,
        folders: WinUserFolders,
        runningImagePaths: [String],
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) -> [CleanupItem] {
        var results: [CleanupItem] = []
        let now = Date()
        var count = 0

        // 1. 삭제된 앱 잔여물 (AppData\Local, AppData\Roaming 앱 폴더)
        if !Task.isCancelled {
            progress(ScanProgress(phase: "삭제된 앱 잔여물 확인 중…", scannedCount: count))
            let leftovers = scanAppLeftovers(folders: folders, runningImagePaths: runningImagePaths)
            results.append(contentsOf: leftovers)
            count += leftovers.count
        }

        // 2. 카탈로그 규칙 (개발자 캐시, 시스템·앱 캐시, 로컬 AI 모델)
        for winRule in WinCleanupCatalog.rules {
            if Task.isCancelled { return results }
            let rule = winRule.rule
            progress(ScanProgress(phase: "\(rule.name) 확인 중…", scannedCount: count))
            let fullPath = winRule.fullPath(in: folders)
            guard isDirectory(fullPath) else { continue }

            if rule.enumerateChildren {
                let children = scanChildren(of: fullPath, rule: rule, folders: folders)
                results.append(contentsOf: children)
                count += children.count
            } else {
                guard WinCleanupSafety.validateTrashTarget(path: fullPath, homeDirectory: folders.home).isAllowed else { continue }
                let size = directorySize(atPath: fullPath)
                if size >= rule.minimumSizeBytes {
                    results.append(CleanupItem(
                        id: "\(rule.id)::\(fullPath)",
                        category: rule.category,
                        name: rule.name,
                        path: fullPath,
                        sizeBytes: size,
                        lastModified: modificationDate(atPath: fullPath),
                        note: rule.note,
                        risk: rule.risk,
                        action: .trashPath,
                        recommendedSelected: rule.recommendedSelected
                    ))
                    count += 1
                }
            }
        }

        // 3. 다운로드 폴더 (설치 파일 · 대용량 · 오래된 항목) 및 휴지통
        if !Task.isCancelled {
            progress(ScanProgress(phase: "다운로드 · 휴지통 확인 중…", scannedCount: count))
            let downloadItems = scanDownloads(
                folders: folders,
                now: now,
                staleDays: settings.staleDaysThreshold,
                largeMB: settings.largeDownloadMBThreshold
            )
            results.append(contentsOf: downloadItems)
            count += downloadItems.count

            let binSize = ActionService.recycleBinSize()
            if binSize >= 1_000_000 {
                results.append(CleanupItem(
                    id: "trash::recyclebin",
                    category: .downloadsAndTrash,
                    name: "휴지통 비우기",
                    path: "휴지통 (모든 드라이브)",
                    sizeBytes: binSize,
                    lastModified: nil,
                    note: "비우면 복구할 수 없습니다 · 별도 확인 후 실행",
                    risk: .destructive,
                    action: .emptyTrash,
                    recommendedSelected: false
                ))
                count += 1
            }
        }

        // 4. 오래된 node_modules
        if !Task.isCancelled {
            progress(ScanProgress(phase: "오래된 node_modules 탐색 중…", scannedCount: count))
            let nodeModules = scanStaleNodeModules(
                roots: settings.devScanRoots,
                folders: folders,
                now: now,
                staleDays: settings.staleDaysThreshold
            )
            results.append(contentsOf: nodeModules)
            count += nodeModules.count
        }

        // 5. Docker
        if !Task.isCancelled {
            progress(ScanProgress(phase: "Docker 캐시 조회 중…", scannedCount: count))
            results.append(contentsOf: scanDocker())
        }

        var seen = Set<String>()
        let deduped = results.filter { item in
            let key = WinPath.key(item.path)
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
        return deduped.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - Catalog children

    private func scanChildren(of parentPath: String, rule: CleanupRule, folders: WinUserFolders) -> [CleanupItem] {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: parentPath) else { return [] }

        var items: [CleanupItem] = []
        for name in entries {
            if Task.isCancelled { break }
            if name.hasPrefix(".") { continue }
            let childPath = WinPath.join(parentPath, name)
            guard WinCleanupSafety.validateTrashTarget(path: childPath, homeDirectory: folders.home).isAllowed else { continue }
            let size = entrySize(atPath: childPath)
            guard size >= rule.minimumSizeBytes else { continue }

            let label = rule.category == .localAIModels ? "\(rule.name) · \(cleanHFName(name))" : name
            let note = rule.category == .localAIModels
                ? rule.note
                : "\(WinPath.shortPath(parentPath, homeDirectory: folders.home)) 하위 · \(rule.note)"

            items.append(CleanupItem(
                id: "\(rule.id)::\(childPath)",
                category: rule.category,
                name: label,
                path: childPath,
                sizeBytes: size,
                lastModified: modificationDate(atPath: childPath),
                note: note,
                risk: rule.risk,
                action: .trashPath,
                recommendedSelected: rule.recommendedSelected
            ))
        }
        return items
    }

    // MARK: - Downloads

    private func scanDownloads(folders: WinUserFolders, now: Date, staleDays: Int, largeMB: Int) -> [CleanupItem] {
        let downloads = folders.downloads
        guard let entries = try? fileManager.contentsOfDirectory(atPath: downloads) else { return [] }

        var items: [CleanupItem] = []
        for name in entries {
            if Task.isCancelled { break }
            if name.hasPrefix(".") || name.lowercased() == "desktop.ini" { continue }
            let path = WinPath.join(downloads, name)
            let size = entrySize(atPath: path)
            let modDate = modificationDate(atPath: path)
            guard WinCleanupCatalog.shouldReportDownload(
                sizeBytes: size,
                lastModified: modDate,
                now: now,
                staleDaysThreshold: staleDays,
                largeMBThreshold: largeMB,
                fileName: name
            ) else { continue }

            let isInstaller = WinCleanupCatalog.isInstallerFile(name)
            let isLarge = size >= UInt64(max(1, largeMB)) * 1_000_000
            let reason: String
            if isInstaller {
                reason = "설치 끝난 설치 파일(.\(WinPath.fileExtension(name)))"
            } else if isLarge {
                reason = "\(largeMB)MB 이상 대용량 파일"
            } else {
                reason = "\(staleDays)일 이상 경과"
            }
            items.append(CleanupItem(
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
            ))
        }
        return items
    }

    // MARK: - node_modules

    private func scanStaleNodeModules(roots: [String], folders: WinUserFolders, now: Date, staleDays: Int) -> [CleanupItem] {
        var visited = Set<String>()
        var items: [CleanupItem] = []
        let maxDepth = 5

        for raw in roots {
            if Task.isCancelled { break }
            let root = WinPath.normalize(raw)
            let key = WinPath.key(root)
            guard !visited.contains(key), isDirectory(root) else { continue }
            visited.insert(key)

            var stack: [(path: String, depth: Int)] = [(root, 0)]
            while let current = stack.popLast() {
                if Task.isCancelled { break }
                guard let entries = try? fileManager.contentsOfDirectory(atPath: current.path) else { continue }
                for name in entries {
                    if name.hasPrefix(".") { continue }
                    let lower = name.lowercased()
                    let childPath = WinPath.join(current.path, name)
                    guard isDirectory(childPath), !isSymbolicLink(childPath) else { continue }

                    if lower == "node_modules" {
                        let projectDate = latestProjectModificationDate(project: current.path, fallback: modificationDate(atPath: childPath))
                        guard CleanupCatalog.shouldReportStaleNodeModules(
                            lastModified: projectDate,
                            now: now,
                            staleDaysThreshold: staleDays
                        ) else { continue }
                        guard WinCleanupSafety.validateTrashTarget(path: childPath, homeDirectory: folders.home).isAllowed else { continue }
                        let size = directorySize(atPath: childPath)
                        guard size >= 20_000_000 else { continue }
                        let projectName = WinPath.lastComponent(current.path)
                        items.append(CleanupItem(
                            id: "node_modules::\(childPath)",
                            category: .staleNodeModules,
                            name: "\(projectName) / node_modules",
                            path: childPath,
                            sizeBytes: size,
                            lastModified: projectDate,
                            note: "\(WinPath.shortPath(current.path, homeDirectory: folders.home)) · `npm install`로 복구 가능",
                            risk: .review,
                            action: .trashPath,
                            recommendedSelected: false
                        ))
                        continue
                    }

                    if WinCleanupCatalog.skippedWalkDirectoryNames.contains(lower) { continue }
                    if current.depth + 1 <= maxDepth {
                        stack.append((childPath, current.depth + 1))
                    }
                }
            }
        }
        return items
    }

    private func latestProjectModificationDate(project: String, fallback: Date?) -> Date? {
        var latest = fallback
        for marker in ["package.json", "pnpm-lock.yaml", "package-lock.json", "yarn.lock", ".git\\HEAD"] {
            if let date = modificationDate(atPath: WinPath.join(project, marker)) {
                if latest == nil || date > latest! {
                    latest = date
                }
            }
        }
        return latest
    }

    // MARK: - Docker

    private func scanDocker() -> [CleanupItem] {
        guard let docker = ProcessRunner.findDockerExecutable(),
              let result = ProcessRunner.run(
                  executable: docker,
                  arguments: ["system", "df", "--format", "{{.Type}}|{{.Reclaimable}}"],
                  timeoutSeconds: 6.0
              ),
              result.exitCode == 0 else {
            return []
        }
        let summary = MetricsParsers.parseDockerDF(result.stdout)
        guard summary.available else { return [] }

        var items: [CleanupItem] = []
        if summary.buildCacheReclaimableBytes >= 50_000_000 {
            items.append(CleanupItem(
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
            ))
        }
        if summary.imagesReclaimableBytes >= 50_000_000 {
            items.append(CleanupItem(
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
            ))
        }
        return items
    }

    // MARK: - Auto monitor

    /// 맥과 같은 초저부하 자동 감지. 안전한 개발자 캐시 중 작업 중이 아니고 유예 시간이 지난 것만 후보로.
    func scanAutoSafeCandidates(
        settings: AppSettings,
        activeExecutableNames: [String],
        diskUsedPercent: Double,
        snoozedPaths: [String: Date],
        folders: WinUserFolders,
        timeBudgetSeconds: TimeInterval = 1.5
    ) -> [AutoCleanupCandidate] {
        let now = Date()
        let deadline = now.addingTimeInterval(timeBudgetSeconds)
        let activeRuleIDs = AutoCleanPolicy.activeRuleIDs(
            fromProcessCommands: activeExecutableNames,
            keywordsByRuleID: WinCleanupCatalog.activeProcessKeywordsByRuleID
        )
        let minBytes = UInt64(max(10, settings.autoMonitorMinSizeMB)) * 1_000_000

        var candidates: [CleanupItem] = []
        for winRule in WinCleanupCatalog.autoSafeRules {
            if Task.isCancelled || Date() >= deadline { break }
            let rule = winRule.rule
            if activeRuleIDs.contains(rule.id) { continue }

            let fullPath = winRule.fullPath(in: folders)
            guard isDirectory(fullPath) else { continue }
            guard WinCleanupSafety.validateTrashTarget(path: fullPath, homeDirectory: folders.home).isAllowed else { continue }

            let modDate = modificationDate(atPath: fullPath)
            guard AutoCleanPolicy.isPastGracePeriod(lastModified: modDate, now: now, graceHours: settings.autoMonitorGraceHours) else {
                continue
            }
            let size = directorySize(atPath: fullPath, hardLimit: 20_000, deadline: deadline)
            guard size >= minBytes else { continue }

            candidates.append(CleanupItem(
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
            ))
        }

        return AutoCleanPolicy.buildProposal(
            candidates: candidates,
            activeRuleIDs: activeRuleIDs,
            snoozedPaths: snoozedPaths,
            now: now,
            settings: settings,
            diskUsedPercent: diskUsedPercent,
            allowedRuleIDs: WinCleanupCatalog.autoSafeRuleIDs
        )
    }

    // MARK: - App leftovers

    private func scanAppLeftovers(folders: WinUserFolders, runningImagePaths: [String]) -> [CleanupItem] {
        let tokens = WinLeftoversMatcher.tokens(from: InstalledPrograms.names(folders: folders) + runningNames(runningImagePaths, folders: folders))

        var items: [CleanupItem] = []
        for location in WinLeftoverLocation.allCases {
            if Task.isCancelled { break }
            let dir = location == .localAppData ? folders.localAppData : folders.roamingAppData
            guard let entries = try? fileManager.contentsOfDirectory(atPath: dir) else { continue }
            for name in entries {
                if Task.isCancelled { break }
                let full = WinPath.join(dir, name)
                guard isDirectory(full), !isSymbolicLink(full) else { continue }
                guard WinLeftoversMatcher.isOrphaned(folderName: name, knownTokens: tokens) else { continue }
                guard WinCleanupSafety.validateTrashTarget(path: full, homeDirectory: folders.home).isAllowed else { continue }
                let size = directorySize(atPath: full)
                guard size >= location.minimumSizeBytes else { continue }
                items.append(CleanupItem(
                    id: "leftover::\(location.rawValue)::\(full)",
                    category: .appLeftovers,
                    name: WinLeftoversMatcher.displayLabel(for: name, location: location),
                    path: full,
                    sizeBytes: size,
                    lastModified: modificationDate(atPath: full),
                    note: "설치 목록에 없는 앱(\(name))의 잔여 파일 · 확인 후 선택",
                    risk: .review,
                    action: .trashPath,
                    recommendedSelected: false
                ))
            }
        }
        return items
    }

    /// 실행 중인 프로그램의 실행 파일 이름과, AppData 안에서 실행 중이면 그 앱 폴더 이름.
    private func runningNames(_ paths: [String], folders: WinUserFolders) -> [String] {
        var names: [String] = []
        for path in paths {
            names.append(WinCleanupSafety.processBaseName(path))
            for base in [folders.localAppData, folders.roamingAppData, WinPath.join(folders.localAppData, "Programs")] {
                if let parts = WinPath.relativeComponents(of: path, under: base), let first = parts.first {
                    names.append(first)
                }
            }
        }
        return names
    }

    // MARK: - File helpers

    private func cleanHFName(_ raw: String) -> String {
        if raw.hasPrefix("models--") {
            return raw.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
        }
        return raw
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func isSymbolicLink(_ path: String) -> Bool {
        let attrs = try? fileManager.attributesOfItem(atPath: path)
        return (attrs?[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    private func entrySize(atPath path: String) -> UInt64 {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if isDir.boolValue {
            return directorySize(atPath: path)
        }
        let attrs = try? fileManager.attributesOfItem(atPath: path)
        return (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    private func directorySize(atPath path: String, hardLimit: Int = 180_000, deadline: Date? = nil) -> UInt64 {
        let rootURL = URL(fileURLWithPath: path, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: UInt64 = 0
        var inspected = 0
        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled { break }
            if let deadline, Date() >= deadline { break }
            inspected += 1
            if inspected > hardLimit { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true else { continue }
            total &+= UInt64(max(0, values.fileSize ?? 0))
        }
        return total
    }

    private func modificationDate(atPath path: String) -> Date? {
        (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}

/// 설치된 프로그램 이름 목록 (제어판 "프로그램 제거" 목록 + Program Files 폴더 이름).
enum InstalledPrograms {
    static func names(folders: WinUserFolders) -> [String] {
        var names: [String] = []
        let uninstall = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall"
        let sources: [(HKEYRoot, DWORDFlag)] = [
            (.localMachine, .wow64_64),
            (.localMachine, .wow64_32),
            (.currentUser, .none)
        ]
        for (root, flag) in sources {
            let rootKey = root.key
            for sub in WinRegistry.subKeyNames(root: rootKey, subKey: uninstall, wow64Flag: flag.value) {
                let path = uninstall + "\\" + sub
                if let display = WinRegistry.readString(root: rootKey, subKey: path, value: "DisplayName") {
                    names.append(display)
                }
                if let publisher = WinRegistry.readString(root: rootKey, subKey: path, value: "Publisher") {
                    names.append(publisher)
                }
                if let location = WinRegistry.readString(root: rootKey, subKey: path, value: "InstallLocation") {
                    names.append(WinPath.lastComponent(location))
                    names.append(WinPath.lastComponent(WinPath.parent(location)))
                }
            }
        }

        let programDirs = [
            Win32.environment("ProgramFiles") ?? "C:\\Program Files",
            Win32.environment("ProgramFiles(x86)") ?? "C:\\Program Files (x86)",
            WinPath.join(folders.localAppData, "Programs")
        ]
        for dir in programDirs {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                names.append(contentsOf: entries)
            }
        }
        return names
    }

    enum HKEYRoot {
        case localMachine, currentUser
        var key: HKEY? {
            switch self {
            case .localMachine: return MC_HKEY_LOCAL_MACHINE
            case .currentUser: return MC_HKEY_CURRENT_USER
            }
        }
    }

    enum DWORDFlag {
        case none, wow64_64, wow64_32
        var value: DWORD {
            switch self {
            case .none: return 0
            case .wow64_64: return MC_KEY_WOW64_64KEY
            case .wow64_32: return MC_KEY_WOW64_32KEY
            }
        }
    }
}
#endif
