import Foundation

struct CommandOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool
}

enum ProcessRunner {
    static func run(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval = 5.0
    ) -> CommandOutput? {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            return nil
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return nil
        }

        final class TimeoutFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func mark() {
                lock.lock()
                value = true
                lock.unlock()
            }
            func get() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let timeoutFlag = TimeoutFlag()
        let killer = DispatchWorkItem {
            if process.isRunning {
                timeoutFlag.mark()
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: killer)

        final class DataBox: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            func set(_ newData: Data) {
                lock.lock()
                data = newData
                lock.unlock()
            }
            func get() -> Data {
                lock.lock()
                defer { lock.unlock() }
                return data
            }
        }

        let readGroup = DispatchGroup()
        let outBox = DataBox()
        let errBox = DataBox()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            readGroup.leave()
        }

        process.waitUntilExit()
        killer.cancel()
        readGroup.wait()

        return CommandOutput(
            exitCode: process.terminationStatus,
            stdout: String(data: outBox.get(), encoding: .utf8) ?? "",
            stderr: String(data: errBox.get(), encoding: .utf8) ?? "",
            timedOut: timeoutFlag.get()
        )
    }

    static func findDockerExecutable() -> String? {
        let candidates = [
            "/usr/local/bin/docker",
            "/opt/homebrew/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker",
            "/usr/bin/docker"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
