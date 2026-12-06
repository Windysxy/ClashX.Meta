//
//  AntigravityCliRunner.swift
//  ClashX Meta (Personal Enhanced)
//
//  Invokes the official local `agy usage --json` binary safely without touching
//  any OAuth tokens, cookies, or undocumented internal APIs.
//

import Foundation

enum AntigravityCliError: LocalizedError, Equatable {
    case binaryNotFound([String])
    case timedOut(Int)
    case nonZeroExit(Int32, String)
    case rateLimited(String)
    case authRequired(String)
    case parseFailed(String)

    var isRateLimit: Bool {
        if case .rateLimited = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "未找到官方 agy CLI（请确认已安装至 ~/.local/bin/agy 或手动指定路径）"
        case .timedOut(let sec):
            return "agy usage 执行超时（>\(sec) 秒）"
        case .nonZeroExit(let code, let detail):
            return detail.isEmpty ? "agy usage 退出码 \(code)" : "agy usage 失败（\(code)）：\(detail)"
        case .rateLimited(let detail):
            return detail.isEmpty ? "触发限流，已自动进入冷却退避" : "触发限流：\(detail)"
        case .authRequired(let detail):
            return detail.isEmpty ? "Antigravity CLI 尚未登录，请先在终端运行 agy 登录" : "鉴权异常：\(detail)"
        case .parseFailed(let detail):
            return detail
        }
    }
}

enum AntigravityCliRunner {
    static func candidatePaths(customPath: String = "", homeDirectory: String = NSHomeDirectory()) -> [String] {
        var paths: [String] = []
        let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            paths.append(expanded)
        }
        paths.append(contentsOf: [
            "\(homeDirectory)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/usr/bin/agy",
        ])
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    static func resolveBinaryPath(customPath: String = "", homeDirectory: String = NSHomeDirectory()) -> String? {
        let fm = FileManager.default
        for path in candidatePaths(customPath: customPath, homeDirectory: homeDirectory) {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    static func fetchUsage(customBinaryPath: String = "", timeoutSeconds: Int = 20) async throws -> AgentQuotaSnapshot {
        let candidates = candidatePaths(customPath: customBinaryPath)
        guard let binaryPath = resolveBinaryPath(customPath: customBinaryPath) else {
            throw AntigravityCliError.binaryNotFound(candidates)
        }

        let result = try await runProcess(binaryPath: binaryPath, arguments: ["usage", "--json"], timeoutSeconds: timeoutSeconds)

        if result.exitCode != 0 {
            let combined = (result.stderr.isEmpty ? result.stdout : result.stderr)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = combined.lowercased()
            if lower.contains("429") || lower.contains("rate limit") || lower.contains("too many requests") || lower.contains("resource_exhausted") {
                throw AntigravityCliError.rateLimited(String(combined.prefix(160)))
            }
            if lower.contains("login") || lower.contains("unauthenticated") || lower.contains("auth") || lower.contains("401") {
                throw AntigravityCliError.authRequired(String(combined.prefix(160)))
            }
            throw AntigravityCliError.nonZeroExit(result.exitCode, String(combined.prefix(180)))
        }

        guard let outData = result.stdout.data(using: .utf8) else {
            throw AntigravityCliError.parseFailed("agy usage 输出为空")
        }

        do {
            return try AntigravityUsageParser.parse(data: outData)
        } catch {
            throw AntigravityCliError.parseFailed(error.localizedDescription)
        }
    }

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runProcess(binaryPath: String, arguments: [String], timeoutSeconds: Int) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: binaryPath)
                proc.arguments = arguments

                // Ensure standard user PATHs are present even when launched from Finder/LaunchServices
                var env = ProcessInfo.processInfo.environment
                let home = NSHomeDirectory()
                env["HOME"] = env["HOME"] ?? home
                let extraPaths = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
                if let existingPath = env["PATH"], !existingPath.isEmpty {
                    env["PATH"] = "\(extraPaths):\(existingPath)"
                } else {
                    env["PATH"] = extraPaths
                }
                proc.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                proc.standardInput = FileHandle.nullDevice

                let lock = NSLock()
                var didTimeout = false

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + .seconds(timeoutSeconds))
                timer.setEventHandler {
                    lock.lock()
                    didTimeout = true
                    lock.unlock()
                    if proc.isRunning {
                        proc.terminate()
                    }
                }
                timer.resume()

                do {
                    try proc.run()
                } catch {
                    timer.cancel()
                    continuation.resume(throwing: AntigravityCliError.nonZeroExit(-1, error.localizedDescription))
                    return
                }

                // Read pipes before waitUntilExit to avoid deadlocking if output exceeds pipe buffer
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                timer.cancel()

                lock.lock()
                let timedOut = didTimeout
                lock.unlock()

                if timedOut {
                    continuation.resume(throwing: AntigravityCliError.timedOut(timeoutSeconds))
                    return
                }

                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(returning: ProcessResult(exitCode: proc.terminationStatus, stdout: stdout, stderr: stderr))
            }
        }
    }
}

// MARK: - Optional Antigravity Stop Hook Manager

enum AntigravityHookManager {
    static let hookKey = "clashx-agent-quota"

    static func hooksConfigURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent(".gemini/config/hooks.json")
    }

    static func triggerFileURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent(".config/clash.meta/personal/agent_quota_trigger")
    }

    static var hookCommand: String {
        "mkdir -p \"$HOME/.config/clash.meta/personal\" && touch \"$HOME/.config/clash.meta/personal/agent_quota_trigger\""
    }

    static func isInstalled(homeDirectory: String = NSHomeDirectory()) -> Bool {
        let url = hooksConfigURL(homeDirectory: homeDirectory)
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return dict[hookKey] != nil
    }

    /// Safely adds or removes only the `clashx-agent-quota` Stop hook entry while preserving
    /// every existing hook (such as `botmux`) untouched.
    static func setInstalled(_ enabled: Bool, homeDirectory: String = NSHomeDirectory()) throws {
        let url = hooksConfigURL(homeDirectory: homeDirectory)
        let fm = FileManager.default
        var root: [String: Any] = [:]

        if fm.fileExists(atPath: url.path) {
            let existing = try Data(contentsOf: url)
            if !existing.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                    throw NSError(
                        domain: "AntigravityHookManager",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "现有 ~/.gemini/config/hooks.json 不是合法的 JSON 对象，为安全起见已跳过修改"]
                    )
                }
                root = parsed
            }
        }

        if enabled {
            root[hookKey] = [
                "Stop": [
                    [
                        "hooks": [
                            [
                                "type": "command",
                                "command": hookCommand,
                                "timeout": 5,
                            ]
                        ]
                    ]
                ]
            ]
        } else {
            root.removeValue(forKey: hookKey)
        }

        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: url, options: .atomic)
    }
}
