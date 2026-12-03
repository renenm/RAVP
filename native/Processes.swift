import Foundation
import Darwin

struct Programs {
    let prefix = "/opt/homebrew"

    var brew: String { "\(prefix)/bin/brew" }
    var caddy: String { "\(prefix)/bin/caddy" }
    var php: String { "\(prefix)/opt/php/sbin/php-fpm" }
    var mariadb: String { "\(prefix)/opt/mariadb" }

    var installed: [String: Bool] {
        ["brew": usable(brew), "caddy": usable(caddy), "php": usable(php),
         "mariadb": ["mariadbd", "mariadb-install-db", "mariadb", "mariadb-dump"].allSatisfy {
             usable("\(mariadb)/bin/\($0)")
         }]
    }

    func usable(_ path: String) -> Bool { FileManager.default.isExecutableFile(atPath: path) }

    func install(_ formula: String) throws {
        guard ["caddy", "php", "mariadb"].contains(formula) else { throw Failure("Unknown runtime.") }
        guard usable(brew) else { throw Failure("Install Apple Silicon Homebrew first.") }
        try Command.run(brew, ["install", formula], timeout: 900, environment: [
            "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1"
        ], failure: "Homebrew could not install \(formula). Check the Homebrew installation and try again.")
    }
}

enum Command {
    static func process(_ path: String, _ args: [String], environment: [String: String] = [:]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = [
            "PATH": "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"
        ].merging(environment) { _, value in value }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 30,
                    environment: [String: String] = [:], input: FileHandle? = nil, output: FileHandle? = nil,
                    failure: String) throws {
        let command = process(path, args, environment: environment)
        if let input { command.standardInput = input }
        if let output { command.standardOutput = output }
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

func webConfig(_ project: Project, php: String, tls: String) -> String {
    return """
    {
      admin off
      skip_install_trust
      auto_https disable_redirects
    }
    \(project.url.absoluteString) {
      bind 127.0.0.1
      \(tls)
      root * \(caddyQuote(project.folder))
      @private path_regexp private (?i)(^|/)([.]|wp-config[.]php(?:/|$))
      respond @private 404
      \(php)
      file_server
    }
    """
}
