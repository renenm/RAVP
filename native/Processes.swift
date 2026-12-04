import Foundation
import Darwin

enum RuntimeKind: String, Encodable { case web, php, database }

enum RuntimeFamily: String, CaseIterable {
    case caddy, nginx, httpd, php, mariadb, mysql

    var kind: RuntimeKind {
        switch self {
        case .caddy, .nginx, .httpd: return .web
        case .php: return .php
        case .mariadb, .mysql: return .database
        }
    }

    var name: String {
        switch self {
        case .caddy: return "Caddy"
        case .nginx: return "Nginx"
        case .httpd: return "Apache"
        case .php: return "PHP"
        case .mariadb: return "MariaDB"
        case .mysql: return "MySQL"
        }
    }
}

struct Runtime: RawRepresentable, Codable, Hashable {
    let rawValue: String
    let family: RuntimeFamily
    let series: String?

    init?(rawValue: String) {
        let parts = rawValue.split(separator: "@", omittingEmptySubsequences: false)
        guard rawValue.utf8.count <= 32, parts.count == 1 || parts.count == 2, let first = parts.first else { return nil }
        switch first {
        case "bundled-apache": family = .httpd
        case "bundled-php": family = .php
        case "bundled-mariadb": family = .mariadb
        default:
            guard let family = RuntimeFamily(rawValue: String(first)) else { return nil }
            self.family = family
        }
        if parts.count == 2 {
            guard !first.hasPrefix("bundled-"), family.kind != .web,
                  parts[1].range(of: #"\A[0-9]{1,3}\.[0-9]{1,3}\z"#, options: .regularExpression) != nil else { return nil }
            series = String(parts[1])
        } else { series = nil }
        self.rawValue = rawValue
    }

    private init(_ id: String) { self.init(rawValue: id)! }

    static let bundledApache = Runtime("bundled-apache")
    static let bundledPHP = Runtime("bundled-php")
    static let bundledMariaDB = Runtime("bundled-mariadb")
    static let caddy = Runtime("caddy")
    static let nginx = Runtime("nginx")
    static let httpd = Runtime("httpd")
    static let php = Runtime("php")
    static let mariadb = Runtime("mariadb")
    static let mysql84 = Runtime("mysql@8.4")
    static let php84 = Runtime("php@8.4")
    static let php83 = Runtime("php@8.3")
    static let defaults: [Runtime] = [.bundledApache, .bundledPHP, .bundledMariaDB, .caddy]

    var kind: RuntimeKind { family.kind }
    var label: String { family.name + (series.map { " \($0)" } ?? "") }
    var canBeBundled: Bool { rawValue.hasPrefix("bundled-") || self == .caddy }
    var isFormula: Bool { !rawValue.hasPrefix("bundled-") }
    var webExecutable: String { family.rawValue }
    var isMySQL: Bool { family == .mysql }
    var databaseServer: String { isMySQL ? "mysqld" : "mariadbd" }
    var databaseClient: String { isMySQL ? "mysql" : "mariadb" }
    var databaseDump: String { isMySQL ? "mysqldump" : "mariadb-dump" }

    func executables(bundled: Bool) -> [String] {
        switch kind {
        case .web: return ["bin/\(webExecutable)"]
        case .php: return ["sbin/php-fpm"]
        case .database:
            let clients = [databaseServer, databaseClient, databaseDump].map { "bin/\($0)" }
            return isMySQL ? clients : clients + [bundled ? "scripts/mariadb-install-db" : "bin/mariadb-install-db"]
        }
    }

    static func releaseSeries(_ version: String) -> String? {
        let parts = version.split(separator: ".")
        return parts.count >= 2 ? parts.prefix(2).joined(separator: ".") : nil
    }
}

struct Programs {
    var prefix = "/opt/homebrew"
    var bundle = Bundle.main.resourceURL?.appendingPathComponent("services", isDirectory: true)
    var runtimeSources: URL?

    private var brew: String { "\(prefix)/bin/brew" }
    var hasHomebrew: Bool { usable(brew) }

    var homebrewPermissionProblem: String? {
        guard hasHomebrew else { return nil }
        let files = FileManager.default
        for path in [prefix, "\(prefix)/Cellar", "\(prefix)/opt", "\(prefix)/var", "\(prefix)/var/homebrew", "\(prefix)/var/homebrew/locks"]
            where files.fileExists(atPath: path) && !files.isWritableFile(atPath: path) {
            let owner = (try? files.attributesOfItem(atPath: path))?[.ownerAccountName] as? String
            let action = owner.map { $0 == NSUserName() ? "Repair this Homebrew installation’s permissions." :
                "Run Homebrew as the owning account (\($0)) to install or update packages." } ?? "Check this Homebrew installation’s permissions."
            return "The account \(NSUserName()) cannot write to \(path). \(action)"
        }
        return nil
    }

    func homebrewFormula(for runtime: Runtime) -> Runtime? {
        guard runtime.canBeBundled else { return runtime }
        if let source = runtimeSources?.appendingPathComponent(runtime.rawValue),
           let id = try? String(contentsOf: source, encoding: .utf8),
           let formula = Runtime(rawValue: id), formula.isFormula, formula.family == runtime.family {
            return formula
        }
        if runtime == .caddy && (bundle.map { usable($0.appendingPathComponent("caddy/bin/caddy").path) } != true) {
            return .caddy
        }
        return nil
    }

    func isBundled(_ runtime: Runtime) -> Bool { homebrewFormula(for: runtime) == nil }

    func replacement(for runtime: Runtime) -> Runtime? {
        guard isBundled(runtime) else { return nil }
        if runtime.kind == .web { return Runtime(rawValue: runtime.family.rawValue) }
        guard let version = version(runtime), let series = Runtime.releaseSeries(version) else { return nil }
        return Runtime(rawValue: "\(runtime.family.rawValue)@\(series)")
    }

    func useHomebrew(_ formula: Runtime, for runtime: Runtime) throws {
        guard replacement(for: runtime) == formula, let runtimeSources else {
            throw Failure("RAVP could not change the source of \(runtime.label).")
        }
        try FileManager.default.createDirectory(at: runtimeSources, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try writePrivate(formula.rawValue, to: runtimeSources.appendingPathComponent(runtime.rawValue))
    }

    func directory(_ runtime: Runtime) -> String {
        if let formula = homebrewFormula(for: runtime) { return homebrewDirectory(formula) }
        let folder = runtime.family.rawValue
        return bundle?.appendingPathComponent(folder).path ?? "/nonexistent/ravp/\(folder)"
    }

    func executable(_ runtime: Runtime, _ path: String) -> String {
        if let formula = homebrewFormula(for: runtime) { return homebrewExecutable(formula, path) }
        return "\(directory(runtime))/\(path)"
    }

    func has(_ runtime: Runtime) -> Bool {
        if let formula = homebrewFormula(for: runtime) { return hasHomebrewFormula(formula) }
        return runtime.executables(bundled: true).allSatisfy { usable(executable(runtime, $0)) }
    }

    func version(_ runtime: Runtime) -> String? {
        if let formula = homebrewFormula(for: runtime) { return homebrewVersion(formula)?.release }
        let version = try? String(contentsOfFile: "\(directory(runtime))/VERSION", encoding: .utf8)
        return version?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func homebrewDirectory(_ formula: Runtime) -> String { "\(prefix)/opt/\(formula.rawValue)" }

    private func homebrewExecutable(_ formula: Runtime, _ path: String) -> String {
        let candidate = homebrewDirectory(formula) + "/" + path
        return formula == .caddy && !usable(candidate) ? "\(prefix)/bin/caddy" : candidate
    }

    func homebrewVersion(_ formula: Runtime) -> PackageVersion? {
        let path = homebrewExecutable(formula, formula.executables(bundled: false)[0])
        guard usable(path) else { return nil }
        let binary = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let keg = binary.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        return PackageVersion(keg)
    }

    func hasHomebrewFormula(_ formula: Runtime) -> Bool {
        if let series = formula.series,
           homebrewVersion(formula).flatMap({ Runtime.releaseSeries($0.release) }) != series { return false }
        return formula.executables(bundled: false).allSatisfy { usable(homebrewExecutable(formula, $0)) }
    }

    func installedFormulae() -> [Runtime] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "\(prefix)/opt")) ?? []
        let installed = entries.compactMap(Runtime.init(rawValue:)).filter { $0.isFormula && hasHomebrewFormula($0) }
        func keg(_ formula: Runtime) -> URL { URL(fileURLWithPath: homebrewDirectory(formula)).resolvingSymlinksInPath() }
        let versionedKegs = Set(installed.filter { $0.series != nil }.map(keg))
        return installed.filter { $0.series != nil || !versionedKegs.contains(keg($0)) }
    }

    func usable(_ path: String) -> Bool { FileManager.default.isExecutableFile(atPath: path) }

    func install(_ formula: Runtime, version: PackageVersion, log: URL) throws {
        if hasHomebrewFormula(formula), let installed = homebrewVersion(formula) {
            if formula.kind == .database && Runtime.releaseSeries(installed.release) != Runtime.releaseSeries(version.release) {
                throw Failure("Homebrew reports a different database series for \(formula.label). Refresh the component catalog.")
            }
            if installed >= version { return }
        }
        guard hasHomebrew else { throw Failure("Install Homebrew to add \(formula.label).") }
        let flags = ["--formula", "--skip-link"] + (formula.kind == .database ? ["--skip-post-install"] : [])
        let args = ["install"] + flags + ["homebrew/core/\(formula.rawValue)"]
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try writePrivate("$ brew \(args.joined(separator: " "))\n", to: log)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        try output.seekToEnd()
        do {
            if let problem = homebrewPermissionProblem { throw Failure(problem) }
            try Command.run(brew, args, timeout: 900, environment: [
                "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_COLOR": "1",
                "HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK": "1", "HOMEBREW_NO_AUTO_UPDATE": "1",
                "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_ASK": "1"
            ], output: output, errorOutput: output, failure: "Homebrew could not install \(formula.label).")
            guard hasHomebrewFormula(formula), let installed = homebrewVersion(formula), installed >= version else {
                throw Failure("Homebrew did not provide \(formula.label) \(version.release). Check the Homebrew output and refresh the component catalog.")
            }
            if formula.kind == .database && Runtime.releaseSeries(installed.release) != Runtime.releaseSeries(version.release) {
                throw Failure("Homebrew installed a different database series. Refresh the component catalog for its current version.")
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
