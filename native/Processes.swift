import Foundation
import Darwin

enum RuntimeKind: String, Encodable { case web, php, database }

enum Runtime: String, Codable, CaseIterable {
    case bundledApache = "bundled-apache"
    case bundledPHP = "bundled-php"
    case bundledMariaDB = "bundled-mariadb"
    case caddy, nginx, httpd, php, mariadb, mysql
    case php84 = "php@8.4"
    case php83 = "php@8.3"
    case php82 = "php@8.2"
    case mariadb118 = "mariadb@11.8"
    case mariadb123 = "mariadb@12.3"
    case mysql84 = "mysql@8.4"

    var kind: RuntimeKind {
        switch self {
        case .bundledApache, .caddy, .nginx, .httpd: return .web
        case .bundledPHP, .php, .php84, .php83, .php82: return .php
        case .bundledMariaDB, .mariadb, .mariadb118, .mariadb123, .mysql, .mysql84: return .database
        }
    }

    var label: String {
        switch self {
        case .caddy: return "Caddy"
        case .nginx: return "Nginx"
        case .bundledApache, .httpd: return "Apache"
        case .bundledPHP: return "PHP 8.4"
        case .php: return "PHP"
        case .php84: return "PHP 8.4"
        case .php83: return "PHP 8.3"
        case .php82: return "PHP 8.2"
        case .bundledMariaDB, .mariadb118: return "MariaDB 11.8"
        case .mariadb: return "MariaDB"
        case .mariadb123: return "MariaDB 12.3"
        case .mysql: return "MySQL"
        case .mysql84: return "MySQL 8.4"
        }
    }

    var bundledDirectory: String? {
        switch self {
        case .bundledApache: return "httpd"
        case .bundledPHP: return "php"
        case .bundledMariaDB: return "mariadb"
        case .caddy: return "caddy"
        default: return nil
        }
    }

    var webExecutable: String { self == .bundledApache ? "httpd" : rawValue }

    var isMySQL: Bool { self == .mysql || self == .mysql84 }
    var databaseServer: String { isMySQL ? "mysqld" : "mariadbd" }
    var databaseClient: String { isMySQL ? "mysql" : "mariadb" }
    var databaseDump: String { isMySQL ? "mysqldump" : "mariadb-dump" }

    var executables: [String] {
        switch kind {
        case .web: return ["bin/\(webExecutable)"]
        case .php: return ["sbin/php-fpm"]
        case .database:
            let clients = [databaseServer, databaseClient, databaseDump].map { "bin/\($0)" }
            return isMySQL ? clients : clients + [self == .bundledMariaDB ? "scripts/mariadb-install-db" : "bin/mariadb-install-db"]
        }
    }
}

struct Programs {
    var prefix = "/opt/homebrew"
    var bundle = Bundle.main.resourceURL?.appendingPathComponent("services", isDirectory: true)

    private var brew: String { "\(prefix)/bin/brew" }
    var hasHomebrew: Bool { usable(brew) }

    func isBundled(_ runtime: Runtime) -> Bool {
        guard runtime == .caddy else { return runtime.bundledDirectory != nil }
        return bundle.map { usable($0.appendingPathComponent("caddy/bin/caddy").path) } ?? false
    }

    func directory(_ runtime: Runtime) -> String {
        if isBundled(runtime), let name = runtime.bundledDirectory {
            return bundle?.appendingPathComponent(name).path ?? "/nonexistent/ravp/\(name)"
        }
        return "\(prefix)/opt/\(runtime.rawValue)"
    }

    func executable(_ runtime: Runtime, _ path: String) -> String {
        let installed = "\(directory(runtime))/\(path)"
        if runtime == .caddy && !usable(installed) { return "\(prefix)/bin/caddy" }
        return installed
    }

    func has(_ runtime: Runtime) -> Bool {
        runtime.executables.allSatisfy { usable(executable(runtime, $0)) }
    }

    func version(_ runtime: Runtime) -> String? {
        if isBundled(runtime) {
            let version = try? String(contentsOfFile: "\(directory(runtime))/VERSION", encoding: .utf8)
            return version?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let binary = URL(fileURLWithPath: executable(runtime, runtime.executables[0])).resolvingSymlinksInPath()
        let keg = binary.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        guard let range = keg.range(of: #"^\d+(?:\.\d+)+"#, options: .regularExpression) else { return nil }
        return String(keg[range])
    }

    func usable(_ path: String) -> Bool { FileManager.default.isExecutableFile(atPath: path) }

    func install(_ runtime: Runtime, log: URL) throws {
        if has(runtime) { return }
        guard !isBundled(runtime) else { throw Failure("Reinstall RAVP to restore \(runtime.label).") }
        guard hasHomebrew else { throw Failure("Install Homebrew to add \(runtime.label).") }
        let formula = runtime.rawValue
        let flags = ["--skip-link"] + (runtime.kind == .database ? ["--skip-post-install"] : [])
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try writePrivate("$ brew install \((flags + [formula]).joined(separator: " "))\n", to: log)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        try output.seekToEnd()
        do {
            try Command.run(brew, ["install"] + flags + [formula], timeout: 900, environment: [
                "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_COLOR": "1"
            ], output: output, errorOutput: output, failure: "Homebrew could not install \(runtime.label).")
            guard has(runtime) else {
                throw Failure("Homebrew finished but RAVP could not find \(runtime.label) in \(directory(runtime)).")
            }
        } catch {
            let input = try FileHandle(forReadingFrom: log)
            defer { try? input.close() }
            let end = try input.seekToEnd()
            try input.seek(toOffset: end > 8192 ? end - 8192 : 0)
            let detail = String(decoding: try input.readToEnd() ?? Data(), as: UTF8.self)
                .split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("$ brew") }.suffix(10).joined(separator: "\n")
            throw Failure(error.localizedDescription + (detail.isEmpty ? "" : "\n\n" + detail))
        }
    }
}

enum Command {
    static func process(_ path: String, _ args: [String], environment: [String: String] = [:], directory: URL? = nil) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        if let directory { process.currentDirectoryURL = directory }
        process.environment = [
            "PATH": "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"
        ].merging(environment) { _, value in value }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 30,
                    environment: [String: String] = [:], directory: URL? = nil, input: FileHandle? = nil,
                    output: FileHandle? = nil, errorOutput: FileHandle? = nil,
                    failure: String) throws {
        let command = process(path, args, environment: environment, directory: directory)
        if let input { command.standardInput = input }
        if let output { command.standardOutput = output }
        if let errorOutput { command.standardError = errorOutput }
        let finished = DispatchSemaphore(value: 0)
        command.terminationHandler = { _ in finished.signal() }
        try command.run()
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            stop(command)
            throw Failure("\(failure) The command timed out.")
        }
        guard command.terminationStatus == 0 else { throw Failure(failure) }
    }

    static func launch(_ path: String, _ args: [String], log: URL, environment: [String: String] = [:]) throws -> Process {
        if !FileManager.default.fileExists(atPath: log.path) { try writePrivate("", to: log) }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        try output.seekToEnd()
        let child = process(path, args, environment: environment)
        child.standardOutput = output
        child.standardError = output
        try child.run()
        return child
    }

    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<80 where process.isRunning { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }

    static func wait(for child: Process, message: String, until ready: () -> Bool) throws {
        for _ in 0..<60 {
            guard child.isRunning else { throw Failure(message) }
            if ready() { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw Failure(message)
    }
}

enum Administrator {
    static func run(_ executable: String, _ arguments: [String], failure: String) throws {
        let authorize = """
            use scripting additions
            on run commandParts
                set commandText to quoted form of (item 1 of commandParts)
                repeat with part in (rest of commandParts)
                    set commandText to commandText & " " & quoted form of (part as text)
                end repeat
                do shell script commandText with administrator privileges
            end run
            """
        try Command.run("/usr/bin/osascript", ["-e", authorize, executable] + arguments, timeout: 120, failure: failure)
    }
}

func canConnect(to port: Int) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { Darwin.close(fd) }
    var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                              sin_port: UInt16(port).bigEndian, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
                              sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
    }
}

func caddyQuote(_ value: String) -> String {
    "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

func ephemeralLoopbackPort() throws -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure("Unable to open a local socket.") }
    defer { Darwin.close(fd) }
    var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                              sin_port: 0, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
                              sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let result = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
        }
    }
    guard result else { throw Failure("Unable to allocate a local backend port.") }
    return Int(UInt16(bigEndian: address.sin_port))
}
