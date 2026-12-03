import Foundation
import Darwin

struct Snapshot: Encodable {
    let projects: [ProjectView]
    let runtimes: [String: Bool]
}

struct ProjectView: Encodable {
    let project: Project
    let address: String
    let running: Bool
    let socket: String?
    let logs: String
}

struct DatabaseEdit: Decodable {
    let id: UUID
    let name: String
    let user: String
    let password: String?
}

struct ProjectAction: Decodable { let id: UUID }
struct RuntimeInstall: Decodable { let formula: String }

final class Engine {
    private struct ServiceSet {
        var web: Process?
        var php: Process?
        var database: Process?

        var all: [Process] { [web, php, database].compactMap { $0 } }

        func stopWeb() {
            if let web { Command.stop(web) }
            if let php { Command.stop(php) }
        }

        func stop() {
            stopWeb()
            if let database { Command.stop(database) }
        }
    }

    let root: URL
    private let lock: FileHandle
    private let store: ProjectStore
    private let programs = Programs()
    private let passwords = Passwords()
    private var running: [UUID: ServiceSet] = [:]

    init() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        root = support.appendingPathComponent("RAVP", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(root.appendingPathComponent("app.lock").path, O_CREAT | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure("Unable to open the RAVP application lock.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw Failure("RAVP is already running.")
        }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        store = try ProjectStore(url: root.appendingPathComponent("projects.sqlite"))
    }

    func snapshot() throws -> Snapshot {
        for (id, services) in running where !services.all.allSatisfy(\.isRunning) {
            services.stop()
            running.removeValue(forKey: id)
        }
        let views = try store.list().map { project in
            let paths = paths(project)
            return ProjectView(project: project, address: project.url.absoluteString,
                               running: running[project.id]?.web?.isRunning == true,
                               socket: project.database.map { _ in paths.dbSocket.path }, logs: paths.root.path)
        }
        return Snapshot(projects: views, runtimes: programs.installed)
    }

    func create(_ draft: ProjectDraft) throws -> UUID {
        let project = try Project(draft)
        let existing = try store.list()
        guard !existing.contains(where: { $0.host == project.host || $0.port == project.port }) else {
            throw Failure("A project already uses this hostname or HTTPS port.")
        }
        let paths = paths(project)
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try checkRuntimes(project)
            if let settings = project.database {
                let database = Database(programs: programs, secrets: passwords, project: project, paths: paths)
                let process = try database.start()
                defer { Command.stop(process) }
                if project.kind == .wordpress {
                    try WordPress(project: project, paths: paths).install(settings: settings, password: database.password())
                }
            }
            try store.save(project)
            return project.id
        } catch {
            // Keep downloaded project files and their private settings if catalog persistence fails.
            if project.kind != .wordpress || !FileManager.default.fileExists(atPath: paths.wpConfig.path) {
                try? FileManager.default.removeItem(at: paths.root)
                try? passwords.remove(project.id, "login")
                try? passwords.remove(project.id, "admin")
            }
            throw error
        }
    }

    func start(_ id: UUID) throws {
        let project = try project(id)
        if let services = running[id] {
            if services.all.allSatisfy(\.isRunning) { return }
            stop(id)
        }
        try checkRuntimes(project)
        let paths = paths(project)
        guard !canConnect(to: project.port) else { throw Failure("The HTTPS port is already in use.") }
        var services = ServiceSet()
        do {
            if project.database != nil {
                services.database = try Database(programs: programs, secrets: passwords, project: project, paths: paths).start()
            }
            try startWeb(project, paths: paths, services: &services)
            running[id] = services
        } catch {
            services.stop()
            throw error
        }
    }

    private func startWeb(_ project: Project, paths: ProjectPaths, services: inout ServiceSet) throws {
        if project.php {
            try clearSocket(paths.phpSocket)
            let config = """
                [global]
                daemonize = no
                error_log = \(paths.phpLog.path)

                [project]
                listen = \(paths.phpSocket.path)
                listen.mode = 0600
                pm = ondemand
                pm.max_children = 4
                pm.process_idle_timeout = 10s
                clear_env = yes
                catch_workers_output = yes
                """
            try writePrivate(config, to: paths.phpConfig)
            let php = try Command.launch(programs.php, ["-y", paths.phpConfig.path, "-F"], log: paths.phpLog)
            services.php = php
            try Command.wait(for: php, message: "PHP-FPM did not become ready. See the project’s runtime logs.") {
                FileManager.default.fileExists(atPath: paths.phpSocket.path)
            }
        }
        try writePrivate(caddyConfig(project, paths), to: paths.webConfig)
        let caddy = try Command.launch(programs.caddy, ["run", "--adapter", "caddyfile", "--config", paths.webConfig.path],
                                       log: paths.webLog, environment: caddyEnvironment(paths))
        services.web = caddy
        try Command.wait(for: caddy, message: "Caddy did not start. Check the HTTPS port and the project’s runtime logs.") {
            canConnect(to: project.port)
        }
    }

    func stop(_ id: UUID) { running.removeValue(forKey: id)?.stop() }

    func stopAll() {
        for services in running.values { services.stop() }
        running.removeAll()
    }

    func install(_ formula: String) throws { try programs.install(formula) }

    func changeDatabase(_ edit: DatabaseEdit) throws {
        let original = try project(edit.id)
        guard let oldSettings = original.database else { throw Failure("This project has no database.") }
        let paths = paths(original)
        let database = Database(programs: programs, secrets: passwords, project: original, paths: paths)
        let next = DatabaseSettings(name: edit.name, user: edit.user)
        try next.validate()
        if let password = edit.password { try DatabaseSettings.validatePassword(password) }
        let oldPassword = try database.password()
        var updated = original
        updated.database = next
        let wasRunning = running[edit.id] != nil
        stop(edit.id)
        var changeError: Error?
        do {
            let process = try database.start()
            defer { Command.stop(process) }
            try database.change(from: oldSettings, to: next, password: edit.password) { newPassword in
                let wordpress = WordPress(project: original, paths: paths)
                do {
                    if original.kind == .wordpress { try wordpress.writeSettings(next, password: newPassword) }
                    try passwords.write(newPassword, edit.id, "login")
                    try store.save(updated)
                } catch {
                    if original.kind == .wordpress { try? wordpress.writeSettings(oldSettings, password: oldPassword) }
                    try? passwords.write(oldPassword, edit.id, "login")
                    throw error
                }
            }
        } catch { changeError = error }
        if wasRunning {
            do { try start(edit.id) } catch {
                if let changeError { throw changeError }
                throw Failure("Database settings were saved, but the project could not restart. \(error.localizedDescription)")
            }
        }
        if let changeError { throw changeError }
    }

    func view(_ id: UUID) throws -> ProjectView {
        guard let view = try snapshot().projects.first(where: { $0.project.id == id }) else {
            throw Failure("The project no longer exists.")
        }
        return view
    }

    func trust(_ id: UUID) throws {
        let project = try project(id)
        guard running[id]?.web?.isRunning == true else { throw Failure("Start the project to generate its certificate.") }
        let paths = paths(project)
        let certificate = paths.root.appendingPathComponent("caddy-data/caddy/pki/authorities/local/root.crt")
        guard FileManager.default.fileExists(atPath: certificate.path) else {
            throw Failure("The project’s local CA certificate is unavailable.")
        }
        try Command.run("/usr/bin/security", ["add-trusted-cert", "-r", "trustRoot", "-p", "ssl", certificate.path],
                        timeout: 120, failure: "macOS did not add this project’s CA to your user trust settings.")
    }

    private func project(_ id: UUID) throws -> Project {
        guard let result = try store.list().first(where: { $0.id == id }) else { throw Failure("The project no longer exists.") }
        return result
    }

    private func paths(_ project: Project) -> ProjectPaths {
        let directory = root.appendingPathComponent(project.id.uuidString.lowercased().prefix(12).description, isDirectory: true)
        return ProjectPaths(root: directory)
    }

    private func checkRuntimes(_ project: Project) throws {
        let installed = programs.installed
        for runtime in ["caddy"] + (project.php ? ["php"] : []) + (project.database == nil ? [] : ["mariadb"]) {
            guard installed[runtime] == true else { throw Failure("Install the \(runtime) runtime before starting or creating this project.") }
        }
    }

    private func clearSocket(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw Failure("Unable to inspect the PHP socket.")
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw Failure("The PHP socket path is blocked.") }
        try FileManager.default.removeItem(at: url)
    }

    private func caddyEnvironment(_ paths: ProjectPaths) -> [String: String] {
        ["XDG_DATA_HOME": paths.root.appendingPathComponent("caddy-data").path,
         "XDG_CONFIG_HOME": paths.root.appendingPathComponent("caddy-config").path]
    }

    private func caddyConfig(_ project: Project, _ paths: ProjectPaths) -> String {
        let socket = caddyQuote("unix/" + paths.phpSocket.path)
        let php = project.php ? "php_fastcgi \(socket)" : "@php path_regexp php (?i)[.]php(?:/|$)\nrespond @php 404"
        return webConfig(project, php: php, tls: "tls internal")
    }
}
