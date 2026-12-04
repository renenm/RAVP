import Foundation
import Darwin
import Security

struct Snapshot: Encodable {
    let projects: [ProjectView]
    let components: [RuntimeOption]
    let homebrew: Bool
    let homebrewPermissionProblem: String?
    let catalogCheckedAt: String?
    let defaults: ProjectOptions
}

struct ProjectView: Encodable {
    let project: Project
    let address: String
    let running: Bool
    let trusted: Bool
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
struct ProjectEdit: Decodable { let id: UUID; let draft: ProjectDraft }
struct RuntimeInstall: Decodable { let formula: Runtime }

final class Engine {
    private struct ServiceSet {
        var web: Process?
        var backend: Process?
        var php: Process?
        var database: Process?
        var route: Route?

        var all: [Process] { [web, backend, php, database].compactMap { $0 } }

        func stopWeb() {
            if let web { Command.stop(web) }
            if let backend { Command.stop(backend) }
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
    private let programs: Programs
    private let passwords: any Credentials
    private let router: Router
    private let updateHosts: ([String], String?) throws -> Void
    private var running: [UUID: ServiceSet] = [:]
    private var componentCatalog: HomebrewCatalog?
    private var catalogFile: URL { root.appendingPathComponent("homebrew-catalog.json") }

    init(root customRoot: URL? = nil, programs: Programs = Programs(), passwords: any Credentials = Passwords(),
         authorizeStandardPorts: @escaping StandardPorts.Authorize = StandardPorts.authorize,
         updateHosts: @escaping ([String], String?) throws -> Void = Hosts.synchronize) throws {
        if let customRoot {
            root = customRoot
        } else {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            root = support.appendingPathComponent("RAVP", isDirectory: true)
        }
        var programs = programs
        programs.runtimeSources = root.appendingPathComponent("Runtime Sources", isDirectory: true)
        self.programs = programs
        self.passwords = passwords
        self.updateHosts = updateHosts
        router = Router(root: root.appendingPathComponent("router", isDirectory: true), programs: programs,
                        authorizeStandardPorts: authorizeStandardPorts)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(root.appendingPathComponent("app.lock").path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("Unable to open the RAVP application lock.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw Failure("RAVP is already running.")
        }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        store = try ProjectStore(url: root.appendingPathComponent("projects.sqlite"))
        if let data = try? Data(contentsOf: catalogFile) {
            componentCatalog = try? JSONDecoder().decode(HomebrewCatalog.self, from: data)
        }
    }

    func snapshot() throws -> Snapshot {
        reapStoppedProjects()
        let projects = try store.list()
        let views = projects.map { project in
            let paths = paths(project)
            let started = running[project.id] != nil
            return ProjectView(project: project, address: project.url.absoluteString,
                               running: started, trusted: started && certificateIsTrusted(project),
                               socket: project.database.map { _ in paths.dbSocket.path }, logs: paths.root.path)
        }
        return Snapshot(projects: views, components: runtimeOptions(projects), homebrew: programs.hasHomebrew,
                        homebrewPermissionProblem: programs.homebrewPermissionProblem,
                        catalogCheckedAt: componentCatalog.map { ISO8601DateFormatter().string(from: $0.checkedAt) }, defaults: .newInstance)
    }

    func create(_ draft: ProjectDraft) throws -> UUID {
        let project = try Project(draft)
        try checkAddress(project)
        try checkRuntimes(project)
        let paths = paths(project)
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            if project.kind == .wordpress, let settings = project.database {
                let database = Database(programs: programs, secrets: passwords, project: project, paths: paths)
                let process = try database.start()
                defer { Command.stop(process) }
                try WordPress(project: project, paths: paths).install(settings: settings, password: database.password()) {
                    try store.save(project)
                }
            } else {
                try store.save(project)
                do { try WelcomePage.create(for: project) }
                catch {
                    try store.delete(project)
                    throw error
                }
            }
            return project.id
        } catch {
            try? FileManager.default.removeItem(at: paths.root)
            try? passwords.remove(project.id, "login")
            try? passwords.remove(project.id, "admin")
            throw error
        }
    }

    func edit(_ edit: ProjectEdit) throws {
        let original = try project(edit.id, includeArchived: true)
        let updated = try Project(edit.draft, updating: original)
        try checkAddress(updated)
        let paths = paths(original)
        let updateAddress = original.kind == .wordpress && original.url != updated.url
        let updateHostname = original.archived != true && original.managedHostname != updated.managedHostname
        let wasRunning = running[edit.id] != nil
        if wasRunning { try checkRuntimes(updated) }
        try stop(edit.id)
        var saved = false
        do {
            if updateAddress { try WordPress(project: updated, paths: paths).writeAddress() }
            try store.save(updated)
            saved = true
            if updateHostname && (!wasRunning || updated.managedHostname == nil) { try syncHosts(requiring: updated.managedHostname) }
            if wasRunning { try start(edit.id) }
        } catch {
            let editError = error
            do {
                if saved { try store.save(original) }
                if updateAddress { try WordPress(project: original, paths: paths).writeAddress() }
                if saved && updateHostname && (!wasRunning || original.managedHostname == nil) { try syncHosts() }
                if wasRunning { try start(edit.id) }
            } catch {
                throw Failure("\(editError.localizedDescription) Restoring the previous instance failed: \(error.localizedDescription)")
            }
            throw editError
        }
    }

    func archive(_ id: UUID) throws {
        let original = try project(id)
        var item = original
        let wasRunning = running[id] != nil
        try stop(id)
        item.archived = true
        do { try store.save(item) }
        catch {
            if wasRunning { try? start(id) }
            throw error
        }
        do {
            if item.managedHostname != nil { try syncHosts() }
        } catch {
            try store.save(original)
            if wasRunning { try? start(id) }
            throw error
        }
    }

    func restore(_ id: UUID) throws {
        let original = try project(id, includeArchived: true)
        var item = original
        try checkAddress(item)
        item.archived = nil
        try store.save(item)
        if let hostname = item.managedHostname {
            do { try syncHosts(requiring: hostname) }
            catch { try store.save(original); throw error }
        }
    }

    private func syncHosts(requiring hostname: String? = nil) throws {
        let hosts = try store.list().filter { $0.archived != true }.compactMap(\.managedHostname)
        try updateHosts(hosts, hostname)
    }

    func start(_ id: UUID) throws {
        reapStoppedProjects()
        let project = try project(id)
        if running[id] != nil { return }
        guard Project.folderExists(at: project.folder) else {
            let recovery = project.kind == .wordpress ? "Put the WordPress folder back at this path." :
                "Choose the current website folder in Instance Settings → Change Folder."
            throw Failure("The website folder is unavailable at \(project.folder).\n\(recovery)")
        }
        try checkRuntimes(project)
        let paths = paths(project)
        try paths.prepare()
        let sharesPort = project.configuration.routing == .shared && running.values.contains {
            $0.route?.project.configuration.routing == .shared
        }
        guard sharesPort || !canConnect(to: project.httpsPort) else {
            throw Failure("HTTPS port \(project.httpsPort) is already in use. Stop the other server or choose a custom port in Instance Settings.")
        }
        if let hostname = project.managedHostname { try syncHosts(requiring: hostname) }
        if project.kind == .wordpress { try WordPress(project: project, paths: paths).writeAddress() }
        var services = ServiceSet()
        do {
            if project.database != nil {
                services.database = try Database(programs: programs, secrets: passwords, project: project, paths: paths).start()
            }
            try startWeb(project, paths: paths, services: &services)
            if let route = services.route { try router.apply(activeRoutes() + [route]) }
            running[id] = services
        } catch {
            services.stop()
            throw error
        }
    }

    private func startWeb(_ project: Project, paths: ProjectPaths, services: inout ServiceSet) throws {
        if project.php {
            try clearSocket(paths.phpSocket)
            let databaseSettings = project.database == nil ? "" : """
                php_admin_value[mysqli.default_socket] = \(paths.dbSocket.path)
                php_admin_value[pdo_mysql.default_socket] = \(paths.dbSocket.path)
                """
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
                \(databaseSettings)
                """
            try writePrivate(config, to: paths.phpConfig)
            let ini = programs.isBundled(project.configuration.php) ? ["-n"] : []
            let php = try Command.launch(programs.executable(project.configuration.php, "sbin/php-fpm"),
                                         ini + ["-y", paths.phpConfig.path, "-F"], log: paths.phpLog)
            services.php = php
            try Command.wait(for: php, message: "\(project.configuration.php.label) did not start. Open the instance logs for details.") {
                FileManager.default.fileExists(atPath: paths.phpSocket.path)
            }
        }
        var route = Route(project: project, paths: paths)
        if project.configuration.web != .caddy {
            var port = try ephemeralLoopbackPort()
            while port == project.httpsPort { port = try ephemeralLoopbackPort() }
            services.backend = try WebBackend(project: project, paths: paths, programs: programs, port: port).start()
            route.backend = port
        }
        if project.configuration.routing == .shared {
            services.route = route
            return
        }
        try writePrivate(caddyConfiguration([route]), to: paths.webConfig)
        let caddy = try Command.launch(programs.executable(.caddy, "bin/caddy"),
                                       ["run", "--adapter", "caddyfile", "--config", paths.webConfig.path],
                                       log: paths.webLog, environment: caddyEnvironment(project.routed ? router.root : paths.root))
        services.web = caddy
        try Command.wait(for: caddy, message: "Local HTTPS did not start. Check the port and the instance logs.") {
            canConnect(to: project.httpsPort)
        }
    }

    private func activeRoutes(excluding ids: Set<UUID> = []) -> [Route] {
        running.compactMap { ids.contains($0.key) ? nil : $0.value.route }
    }

    private func reapStoppedProjects() {
        var stopped = Set(running.filter { _, services in
            !services.all.allSatisfy(\.isRunning) || (services.route != nil && !router.isRunning)
        }.keys)
        if stopped.contains(where: { running[$0]?.route != nil }) {
            do { try router.apply(activeRoutes(excluding: stopped)) }
            catch {
                router.stop()
                stopped.formUnion(running.filter { $0.value.route != nil }.keys)
            }
        }
        for id in stopped { running.removeValue(forKey: id)?.stop() }
    }

    func stop(_ id: UUID) throws {
        reapStoppedProjects()
        if running[id]?.route != nil { try router.apply(activeRoutes(excluding: [id])) }
        running.removeValue(forKey: id)?.stop()
    }

    func stopAll() {
        router.stop()
        for services in running.values { services.stop() }
        running.removeAll()
    }

    func installLog(_ formula: Runtime) -> URL {
        root.appendingPathComponent("Install Logs", isDirectory: true).appendingPathComponent("\(formula.rawValue).log")
    }

    private var catalogPackages: [Runtime: HomebrewCatalog.Package] {
        Dictionary((componentCatalog?.packages ?? []).map { ($0.formula, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func runtimeOptions(_ projects: [Project]) -> [RuntimeOption] {
        let packages = catalogPackages
        let saved = Set(projects.flatMap { [$0.configuration.web, $0.configuration.php, $0.configuration.database] })
        let available = packages.values.filter { package in
            guard !package.retired else { return false }
            guard package.formula.series == nil, package.formula.kind != .web,
                  let series = Runtime.releaseSeries(package.version.release),
                  let fixed = Runtime(rawValue: "\(package.formula.rawValue)@\(series)") else { return true }
            return packages[fixed]?.retired != false
        }.map(\.formula)
        let adopted = Set(Runtime.defaults.compactMap { programs.homebrewFormula(for: $0) })
        let optional = Set(programs.installedFormulae() + available).subtracting(adopted)
        let runtimes = optional.union(saved).union(Runtime.defaults)
        let active = activeRuntimes(projects)
        return runtimes.map { RuntimeOption($0, programs: programs, packages: packages, active: active) }.sorted { first, second in
            if first.installed != second.installed { return first.installed }
            if first.bundled != second.bundled { return first.bundled }
            return first.name.compare(second.name, options: .numeric) == .orderedAscending ||
                (first.name == second.name && first.id < second.id)
        }
    }

    func refreshComponents() throws {
        let updated = try HomebrewCatalog.fetch(working: root)
        let data = try JSONEncoder().encode(updated)
        try writePrivate(String(decoding: data, as: UTF8.self), to: catalogFile)
        componentCatalog = updated
    }

    func install(_ runtime: Runtime) throws {
        reapStoppedProjects()
        let projects = try store.list()
        let option = RuntimeOption(runtime, programs: programs, packages: catalogPackages, active: activeRuntimes(projects))
        guard let change = option.change else { throw Failure("Refresh the catalog to check for an available version of \(runtime.label).") }
        if let reason = change.reason { throw Failure(reason) }
        if runtime.kind == .database {
            for project in projects where project.database != nil {
                let database = project.configuration.database
                if programs.has(database) && (database == runtime || programs.homebrewFormula(for: database) == change.formula) {
                    try Database(programs: programs, secrets: passwords, project: project, paths: paths(project)).rememberRuntimeVersion()
                }
            }
        }
        try programs.install(change.formula, version: change.target, log: installLog(runtime))
        if change.action == .switchSource { try programs.useHomebrew(change.formula, for: runtime) }
    }

    private func activeRuntimes(_ projects: [Project]) -> Set<Runtime> {
        Set(projects.filter { running[$0.id] != nil }.flatMap { runtimes(for: $0) })
    }

    func changeDatabase(_ edit: DatabaseEdit) throws {
        let original = try project(edit.id)
        guard let oldSettings = original.database else { throw Failure("This instance has no database.") }
        let paths = paths(original)
        let database = Database(programs: programs, secrets: passwords, project: original, paths: paths)
        let next = DatabaseSettings(name: edit.name, user: edit.user)
        try next.validate()
        if let password = edit.password { try DatabaseSettings.validatePassword(password) }
        var updated = original
        updated.database = next
        let wasRunning = running[edit.id] != nil
        try stop(edit.id)
        var changeError: Error?
        do {
            let process = try database.start()
            defer { Command.stop(process) }
            let oldPassword = try database.password()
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
                throw Failure("Database credentials were saved. Restarting the instance failed. \(error.localizedDescription)")
            }
        }
        if let changeError { throw changeError }
    }

    func view(_ id: UUID) throws -> ProjectView {
        guard let view = try snapshot().projects.first(where: { $0.project.id == id }) else {
            throw Failure("The instance no longer exists.")
        }
        return view
    }

    func trust(_ id: UUID) throws {
        let project = try project(id)
        reapStoppedProjects()
        guard running[id] != nil else { throw Failure("Start the instance to generate its certificate.") }
        let certificate = certificateURL(project)
        guard FileManager.default.fileExists(atPath: certificate.path) else {
            throw Failure("The local HTTPS certificate is unavailable. Restart this instance to create it.")
        }
        try Command.run("/usr/bin/security", ["add-trusted-cert", "-r", "trustRoot", "-p", "ssl", certificate.path],
                        timeout: 120, failure: "macOS did not trust the RAVP certificate. Choose Open in Browser to try again.")
    }

    private func certificateURL(_ project: Project) -> URL {
        let root = project.routed ? router.root : paths(project).root
        return root.appendingPathComponent("caddy-data/caddy/pki/authorities/local/root.crt")
    }

    private func certificateIsTrusted(_ project: Project) -> Bool {
        guard let pem = try? String(contentsOf: certificateURL(project), encoding: .utf8),
              let der = Data(base64Encoded: pem.split(whereSeparator: \.isNewline)
                .filter { !$0.hasPrefix("-----") }.joined()),
              let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return false }
        return [SecTrustSettingsDomain.user, .admin].contains { domain in
            var settings: CFArray?
            guard SecTrustSettingsCopyTrustSettings(certificate, domain, &settings) == errSecSuccess else { return false }
            let entries = settings as? [[String: Any]] ?? []
            return entries.isEmpty || entries.contains { entry in
                let result = entry[kSecTrustSettingsResult as String] as? UInt32 ?? SecTrustSettingsResult.trustRoot.rawValue
                return result == SecTrustSettingsResult.trustRoot.rawValue || result == SecTrustSettingsResult.trustAsRoot.rawValue
            }
        }
    }

    private func project(_ id: UUID, includeArchived: Bool = false) throws -> Project {
        guard let result = try store.list().first(where: { $0.id == id && (includeArchived || $0.archived != true) }) else {
            throw Failure("This instance is no longer in the sidebar.")
        }
        return result
    }

    private func paths(_ project: Project) -> ProjectPaths {
        let directory = root.appendingPathComponent(project.id.uuidString.lowercased().prefix(12).description, isDirectory: true)
        return ProjectPaths(root: directory)
    }

    private func runtimes(for project: Project) -> [Runtime] {
        let options = project.configuration
        return [.caddy, options.web] + (project.php ? [options.php] : []) + (project.database == nil ? [] : [options.database])
    }

    private func checkRuntimes(_ project: Project) throws {
        for runtime in runtimes(for: project) where !programs.has(runtime) {
            let action = programs.isBundled(runtime) ? "Reinstall RAVP to restore it." : "Install it in Settings → Components."
            throw Failure("\(runtime.label) is unavailable. \(action)")
        }
    }

    private func checkAddress(_ project: Project) throws {
        for other in try store.list() where other.id != project.id && other.archived != true {
            guard other.host != project.host else {
                throw Failure("The hostname \(project.host) is already used by “\(other.name)”. Choose another hostname.")
            }
            let bothShared = project.configuration.routing == .shared && other.configuration.routing == .shared
            guard bothShared || other.httpsPort != project.httpsPort else {
                throw Failure("HTTPS port \(project.httpsPort) is already used by “\(other.name)”. Choose another port.")
            }
        }
    }
}
