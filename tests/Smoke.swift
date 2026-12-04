import Foundation

private final class MemoryCredentials: Credentials {
    private var values: [String: String] = [:]
    func read(_ project: UUID, _ account: String) throws -> String? { values[project.uuidString + account] }
    func write(_ value: String, _ project: UUID, _ account: String) throws { values[project.uuidString + account] = value }
    func remove(_ project: UUID, _ account: String) throws { values.removeValue(forKey: project.uuidString + account) }
}

@main
struct Smoke {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let working = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: working) }
        let one = try Project(ProjectDraft(name: "One", folder: working.path, host: "one.localhost",
                                           port: 8443, kind: .existing, php: false))
        let two = try Project(ProjectDraft(name: "Two", folder: working.path, host: "two.localhost",
                                           port: 8444, kind: .wordpress, php: false))
        try require(one.id != two.id && one.database == .initial && one.php && one.configuration == .newInstance,
                    "New instances must use the included Apache, PHP and MariaDB stack")
        try require(two.php && two.database == .initial, "WordPress dependencies")
        try require(caddyQuote("/a b/\"c") == "\"/a b/\\\"c\"", "Caddy path quoting")
        for host in ["foo..localhost", "x.localhost/config", "x\nlocalhost", "dev.local:443", "127.0.0.1"] {
            try rejects("Invalid host accepted") {
                _ = try Project(ProjectDraft(name: "Invalid", folder: working.path, host: host,
                                             port: 8445, kind: .existing, php: false))
            }
        }
        let standard = try Project(ProjectDraft(name: "Standard", folder: working.path, host: "standard.local",
                                                port: 0, kind: .existing, php: false))
        try require(standard.httpsPort == 443 && standard.url.absoluteString == "https://standard.local", "Standard HTTPS exposed a port")
        let custom = try Project(ProjectDraft(name: "Custom", folder: working.path, host: "example.tld",
                                              port: 52852, kind: .existing, php: false, options: ProjectOptions(routing: .direct)))
        try require(custom.url.absoluteString == "https://example.tld:52852", "An explicit HTTPS port was lost")
        try rejects("System schema accepted") { try DatabaseSettings(name: "mysql", user: "root").validate() }
        try rejects("Control characters accepted") { try DatabaseSettings.validatePassword("bad\npass") }
        let store = try ProjectStore(url: working.appendingPathComponent("projects.sqlite"))
        try store.save(one)
        try store.save(two)
        try require(Set(try store.list().map(\.id)) == Set([one.id, two.id]), "Independent projects persist")
        print("PASS project validation, profile defaults, Caddy quoting and SQLite persistence")
        try wordpressInstallation(working: working)
        try projectLifecycle(working: working, legacy: one)
        try hostsFile(working: working)
        try componentCatalog(working: working)
        try installationFeedback(working: working)
        let prefix = ProcessInfo.processInfo.environment["RAVP_TEST_HOMEBREW_PREFIX"] ?? "/opt/homebrew"
        let programs = Programs(prefix: prefix)
        if CommandLine.arguments.contains("--mariadb") {
            try databaseIntegration(working: working, programs: programs, runtime: .mariadb)
        }
        if CommandLine.arguments.contains("--mysql") {
            try databaseIntegration(working: working, programs: programs, runtime: .mysql84)
        }
        if CommandLine.arguments.contains("--web") {
            try webIntegration(working: working, programs: programs)
        }
        if CommandLine.arguments.contains("--bundled") {
            try bundledIntegration(working: working)
        }
    }

    private static func require(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
        if try !value() { throw Failure(label) }
    }

    private static func rejects(_ label: String, containing expected: String? = nil, _ value: () throws -> Void) throws {
        do { try value() } catch {
            if let expected { try require(error.localizedDescription.contains(expected), "\(label) (\(error.localizedDescription))") }
            return
        }
        throw Failure(label)
    }

    private static func wordpressInstallation(working: URL) throws {
        let files = FileManager.default
        let fixture = working.appendingPathComponent("fixture")
        let source = fixture.appendingPathComponent("wordpress")
        let destination = working.appendingPathComponent("WordPress Site")
        let paths = ProjectPaths(root: working.appendingPathComponent("runtime"))
        try files.createDirectory(at: source.appendingPathComponent("wp-admin"), withIntermediateDirectories: true)
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        try files.createDirectory(at: paths.root, withIntermediateDirectories: false)
        try writePrivate("metadata", to: destination.appendingPathComponent(".DS_Store"))
        try writePrivate("<?php // WordPress settings", to: source.appendingPathComponent("wp-settings.php"))
        try writePrivate("<?php // WordPress installer", to: source.appendingPathComponent("wp-admin/install.php"))

        let archive = working.appendingPathComponent("wordpress.tar.gz")
        try Command.run("/usr/bin/tar", ["-czf", archive.path, "-C", fixture.path, "wordpress"],
                        failure: "Could not create the WordPress test archive.")
        let project = try Project(ProjectDraft(name: "WordPress", folder: destination.path, host: "wp.local",
                                               port: 8445, kind: .wordpress, php: true))
        let wordpress = WordPress(project: project, paths: paths)
        func install(_ archive: URL, save: () throws -> Void) throws {
            try wordpress.install(settings: .initial, password: "test-password", download: { target in
                try files.copyItem(at: archive, to: target)
            }, save: save)
        }

        let invalid = working.appendingPathComponent("invalid.tar.gz")
        try writePrivate("invalid archive", to: invalid)
        try rejects("Invalid WordPress archive installed") { try install(invalid) {} }
        try require(try files.contentsOfDirectory(atPath: destination.path) == [".DS_Store"], "Invalid archive left site files")

        let bootstrap = destination.appendingPathComponent("wp-config.php")
        var saving = false
        try rejects("Failed WordPress catalog save succeeded") {
            try install(archive) {
                saving = files.fileExists(atPath: bootstrap.path) && files.fileExists(atPath: paths.wpConfig.path)
                throw Failure("Simulated catalog error")
            }
        }
        try require(saving, "WordPress did not reach the catalog save")
        try require(try files.contentsOfDirectory(atPath: destination.path) == [".DS_Store"], "Failed installation left site files")
        try require(!files.fileExists(atPath: paths.wpConfig.path), "Failed installation left private settings")

        try install(archive) {}
        let config = try String(contentsOf: bootstrap, encoding: .utf8)
        let settings = try String(contentsOf: paths.wpConfig, encoding: .utf8)
        try require(files.fileExists(atPath: destination.appendingPathComponent("wp-admin/install.php").path), "WordPress files were not extracted")
        try require(config.contains(paths.wpConfig.path) && !config.contains("test-password"), "WordPress bootstrap exposes credentials")
        try require(settings.contains("define('DB_NAME', 'app');") && settings.contains("localhost:\(paths.dbSocket.path)"),
                    "Private WordPress settings do not use the project database")
        let legacy = settings.replacingOccurrences(of: "https://wp.local", with: "https://wp.local:9443")
        try writePrivate(legacy, to: paths.wpConfig)
        try wordpress.writeAddress()
        try require(try String(contentsOf: paths.wpConfig, encoding: .utf8) == settings && settings.contains("https://wp.local'"),
                    "Migrating the WordPress URL changed database settings or authentication keys")
        print("PASS WordPress archive installation, private database settings and rollback")
    }

    private static func projectLifecycle(working: URL, legacy: Project) throws {
        var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any] ?? [:]
        saved.removeValue(forKey: "options")
        saved["php"] = false
        let project = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: saved))
        try require(project.configuration == ProjectOptions() && !project.php && !project.routed && project.httpsPort == 8443,
                    "Legacy instance settings changed")
        let root = working.appendingPathComponent("lifecycle")
        let engine = try Engine(root: root, passwords: MemoryCredentials())
        let store = try ProjectStore(url: root.appendingPathComponent("projects.sqlite"))
        try store.save(project)
        for (host, port, expected) in [(project.host, 8444, project.host), ("other.localhost", 8443, "HTTPS port 8443")] {
            let conflict = ProjectDraft(name: "Conflicting", folder: working.path, host: host, port: port,
                                        kind: .existing, php: true, options: ProjectOptions())
            do {
                _ = try engine.create(conflict)
                throw Failure("A conflicting address was accepted")
            } catch {
                try require(error.localizedDescription.contains(expected) && error.localizedDescription.contains(project.name),
                            "Address error did not identify the conflicting value and instance")
            }
        }
        let retained = working.appendingPathComponent("project-file")
        try writePrivate("keep this file", to: retained)
        let update = ProjectDraft(name: "Renamed", folder: working.path, host: "renamed.localhost", port: 8444,
                                  kind: .existing, php: true, options: ProjectOptions(web: .nginx, php: .php84, routing: .shared))
        try engine.edit(ProjectEdit(id: project.id, draft: update))
        let edited = try engine.view(project.id)
        try require(edited.project.name == "Renamed" && edited.project.database == .initial && edited.socket != nil,
                    "Editing changed database state")
        try require(edited.project.configuration.php == .php84 && edited.address == "https://renamed.localhost", "Runtime or routing was not saved")
        try engine.archive(project.id)
        try require(try engine.view(project.id).project.archived == true, "Project was not archived")
        try require(FileManager.default.fileExists(atPath: retained.path), "Archiving removed project files")
        try engine.restore(project.id)
        try require(try engine.view(project.id).project.archived != true, "Project was not restored")
        var invalid = update
        invalid.options?.database = .mysql84
        try rejects("Editing changed the database engine in place") { try engine.edit(ProjectEdit(id: project.id, draft: invalid)) }
        print("PASS legacy settings, project edit, archive, restore and retained data")
    }

    private static func hostsFile(working: URL) throws {
        let file = working.appendingPathComponent("hosts")
        let manual = "# Manual entries\n127.0.0.1 localhost manual.test\n192.0.2.1 custom.test\n"
        try writePrivate(manual, to: file)
        let names = ["zeta.tld", "alpha.local", "manual.test", "custom.test"]
        try updateHostsFile(file, names, requiring: "alpha.local")
        let added = try String(contentsOf: file, encoding: .utf8)
        try require(added == manual + "# BEGIN RAVP\n127.0.0.1\talpha.local\n127.0.0.1\tzeta.tld\n# END RAVP\n",
                    "Hosts sync changed manual entries or added duplicates")
        try rejects("Hosts sync accepted a conflicting manual hostname") {
            try updateHostsFile(file, names, requiring: "custom.test")
        }
        try require(try String(contentsOf: file, encoding: .utf8) == added, "Failed hosts sync changed the file")
        try updateHostsFile(file, ["custom.test"])
        try require(try String(contentsOf: file, encoding: .utf8) == manual, "Hosts cleanup changed manual entries")
        print("PASS managed .local and custom hosts, isolated manual conflicts and removal")
    }

    private static func updateHostsFile(_ file: URL, _ hosts: [String], requiring hostname: String? = nil) throws {
        try Command.run("/usr/bin/perl", ["-e", Hosts.update, "--", "write", file.path, hostname ?? ""] + hosts,
                        failure: "Hosts update was rejected.")
    }

    private static func componentCatalog(working: URL) throws {
        let files = FileManager.default
        let fixture = """
            [
              {"name":"php","tap":"homebrew/core","aliases":["php@9.1","php@8.2"],"versions":{"stable":"9.1.1"},"revision":0,"deprecated":false,"disabled":false},
              {"name":"php@8.1","tap":"homebrew/core","aliases":[],"versions":{"stable":"8.1.34"},"revision":0,"deprecated":true,"disabled":false},
              {"name":"php@7.0","tap":"example/tap","aliases":[],"versions":{"stable":"7.0.1"},"revision":0,"deprecated":false,"disabled":false},
              {"name":"caddy","tap":"homebrew/core","aliases":[],"versions":{"stable":"2.11.9"},"revision":1,"deprecated":false,"disabled":false}
            ]
            """
        let catalog = try HomebrewCatalog.parse(Data(fixture.utf8))
        let ids = Set(catalog.packages.map(\.formula.rawValue))
        try require(ids == ["php", "php@9.1", "php@8.1", "caddy"], "Catalog accepted an invalid series alias or lost a supported series")
        let series = Runtime(rawValue: "php@9.1")!
        let decoded = try JSONDecoder().decode(Runtime.self, from: JSONEncoder().encode(series))
        try require(decoded == series && Runtime(rawValue: "mysql@8.4")?.isMySQL == true, "Runtime IDs no longer round-trip")

        let root = working.appendingPathComponent("components")
        let prefix = root.appendingPathComponent("homebrew")
        let bundle = root.appendingPathComponent("bundle")
        let bin = bundle.appendingPathComponent("caddy/bin")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try writePrivate("2.11.8\n", to: bin.deletingLastPathComponent().appendingPathComponent("VERSION"))
        let bundled = bin.appendingPathComponent("caddy")
        try writePrivate("#!/bin/sh\nexit 0\n", to: bundled)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bundled.path)

        let opt = prefix.appendingPathComponent("opt")
        let keg = prefix.appendingPathComponent("Cellar/caddy/2.11.9_1")
        try files.createDirectory(at: opt, withIntermediateDirectories: true)
        try files.createDirectory(at: keg.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try files.copyItem(at: bundled, to: keg.appendingPathComponent("bin/caddy"))
        try files.createSymbolicLink(at: opt.appendingPathComponent("caddy"), withDestinationURL: keg)

        for version in ["9.1.0", "9.1.1"] {
            let sbin = prefix.appendingPathComponent("Cellar/php@9.1/\(version)/sbin")
            try files.createDirectory(at: sbin, withIntermediateDirectories: true)
            try files.copyItem(at: bundled, to: sbin.appendingPathComponent("php-fpm"))
        }
        let phpKeg = prefix.appendingPathComponent("Cellar/php@9.1/9.1.0")
        try files.createSymbolicLink(at: opt.appendingPathComponent("php@9.1"), withDestinationURL: phpKeg)
        try files.createSymbolicLink(at: opt.appendingPathComponent("php@8.2"), withDestinationURL: phpKeg)
        let brew = prefix.appendingPathComponent("bin/brew")
        try files.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: false)
        try writePrivate("""
            #!/bin/sh
            set -eu
            [ "$*" = "install --formula --skip-link homebrew/core/php@9.1" ]
            [ "$HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK" = 1 ]
            cd "${0%/*}/.."
            /bin/ln -sfn '../Cellar/php@9.1/9.1.1' 'opt/php@9.1'
            """ + "\n", to: brew)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)

        let programs = Programs(prefix: prefix.path, bundle: bundle)
        try require(!programs.has(Runtime(rawValue: "php@8.2")!), "A Homebrew alias pointing to a different PHP series was treated as installed")
        try writePrivate(String(decoding: try JSONEncoder().encode(catalog), as: UTF8.self), to: root.appendingPathComponent("homebrew-catalog.json"))
        do {
            let engine = try Engine(root: root, programs: programs, passwords: MemoryCredentials())
            let before = try engine.snapshot()
            let caddy = before.components.first { $0.id == "caddy" }
            try require(caddy?.version == "2.11.8" && caddy?.change?.action == .switchSource, "An installed Homebrew package switched the default implicitly")
            try require(before.components.contains { $0.id == "php@9.1" && $0.change?.action == .update } &&
                        !before.components.contains { $0.id == "php@8.1" }, "Catalog exposed a retired series or hid a new one")
            try engine.install(series)
            try require(try engine.snapshot().components.contains { $0.id == "php@9.1" && $0.version == "9.1.1" && $0.change == nil },
                        "Updating PHP did not select the new package version")
            try engine.install(.caddy)
        }
        let reopened = try Engine(root: root, programs: programs, passwords: MemoryCredentials())
        let caddy = try reopened.snapshot().components.first { $0.id == "caddy" }
        try require(caddy?.version == "2.11.9" && caddy?.bundled == false && caddy?.change == nil,
                    "Homebrew selection or version was lost when the engine reopened")

        let mariaDB = bundle.appendingPathComponent("mariadb")
        try files.createDirectory(at: mariaDB, withIntermediateDirectories: false)
        let sqlVersion = mariaDB.appendingPathComponent("VERSION")
        try writePrivate("11.8.10\n", to: sqlVersion)
        let project = try Project(ProjectDraft(name: "SQL version", folder: working.path, host: "version.localhost", port: 8443,
                                               kind: .existing, php: true))
        let paths = ProjectPaths(root: root.appendingPathComponent("sql-version"))
        try files.createDirectory(at: paths.databaseDirectory(for: .bundledMariaDB), withIntermediateDirectories: true)
        let recorded = paths.databaseVersion(for: .bundledMariaDB)
        try writePrivate("11.8.9", to: recorded)
        let database = Database(programs: programs, secrets: MemoryCredentials(), project: project, paths: paths)
        try database.rememberRuntimeVersion()
        try require(try String(contentsOf: recorded, encoding: .utf8) == "11.8.10", "A database patch could not advance its version")
        for version in ["11.8.9", "12.3.1"] {
            try writePrivate(version + "\n", to: sqlVersion)
            try rejects("Existing database accepted an incompatible version", containing: "This database uses MariaDB 11.8.10") {
                try database.rememberRuntimeVersion()
            }
        }
        print("PASS Homebrew series discovery, runtime IDs, and persistent component source selection")
    }

    private static func installationFeedback(working: URL) throws {
        let directory = working.appendingPathComponent("brew/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let brew = directory.appendingPathComponent("brew")
        let log = working.appendingPathComponent("install/php@8.3.log")
        let programs = Programs(prefix: directory.deletingLastPathComponent().path)
        try writePrivate("#!/bin/sh\necho 'Error: the Homebrew prefix is not writable' >&2\nexit 1\n", to: brew)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
        let version = PackageVersion("8.3.40")!
        try rejects("Install error hid the Homebrew reason", containing: "the Homebrew prefix is not writable") {
            try programs.install(.php83, version: version, log: log)
        }
        try require(try String(contentsOf: log, encoding: .utf8).contains("brew install --formula --skip-link homebrew/core/php@8.3"),
                    "Installation log was not saved or the formula was not pinned to Homebrew Core")
        let locks = working.appendingPathComponent("brew/var/homebrew/locks")
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locks.path)
        try rejects("A non-writable lock directory was passed to Homebrew", containing: "cannot write to \(locks.path)") {
            try programs.install(.php83, version: version, log: log)
        }
        try require(try !String(contentsOf: log, encoding: .utf8).contains("Error: the Homebrew prefix"), "Homebrew ran after a permission preflight failure")
        print("PASS actionable Homebrew installation error and log")
    }

    private static func bundledIntegration(working: URL) throws {
        let files = FileManager.default
        let bundle = URL(fileURLWithPath: ProcessInfo.processInfo.environment["RAVP_TEST_SERVICES"] ?? "build/RAVP.app/Contents/Resources/services")
        let relocated = working.appendingPathComponent("RAVP Update.app/Contents/Resources/services")
        try files.createDirectory(at: relocated.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: bundle, to: relocated)
        let prefix = working.appendingPathComponent("absent-brew").path
        let root = working.appendingPathComponent("data space")
        let folder = working.appendingPathComponent("Server Documents")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try files.createDirectory(at: folder.appendingPathComponent("nested"), withIntermediateDirectories: false)
        let page = """
            <?php
            mysqli_report(MYSQLI_REPORT_ERROR | MYSQLI_REPORT_STRICT);
            $db = new mysqli('localhost', 'root', 'root', 'app');
            $db->query('CREATE TABLE IF NOT EXISTS notes (id INT)');
            if (isset($_GET['write'])) { $db->query('INSERT INTO notes VALUES (1)'); }
            echo PHP_VERSION, ':', $db->query('SELECT COUNT(*) FROM notes')->fetch_row()[0];
            """
        try writePrivate(page, to: folder.appendingPathComponent("index.php"))
        let credentials = MemoryCredentials()
        let hosts = working.appendingPathComponent("bundled-hosts")
        let manual = "127.0.0.1 localhost\n192.0.2.1 taken.test other.test\n"
        try writePrivate(manual, to: hosts)
        func launch(using directory: URL) throws -> Engine {
            try Engine(root: root, programs: Programs(prefix: prefix, bundle: directory), passwords: credentials,
                       updateHosts: { try updateHostsFile(hosts, $0, requiring: $1) })
        }

        func request(_ id: UUID, on engine: Engine, path: String = "/") throws -> String {
            let view = try engine.view(id)
            let certificate = ca(for: view)
            let output = working.appendingPathComponent("local-response")
            try Command.run("/usr/bin/curl", ["--disable", "--silent", "--show-error", "--fail", "--noproxy", "*",
                "--retry", "4", "--retry-all-errors", "--retry-delay", "1", "--max-time", "3",
                "--resolve", "\(view.project.host):\(view.project.httpsPort):127.0.0.1", "--cacert", certificate.path,
                "--output", output.path, view.address + path], errorOutput: .standardError,
                failure: "The bundled stack did not serve \(view.address + path).")
            return try String(contentsOf: output, encoding: .utf8)
        }

        func ca(for view: ProjectView) -> URL {
            let directory = view.project.routed ? root.appendingPathComponent("router") : URL(fileURLWithPath: view.logs)
            return directory.appendingPathComponent("caddy-data/caddy/pki/authorities/local/root.crt")
        }

        func checkDirectoryRedirect(_ view: ProjectView, path: String, location: String) throws {
            let headers = working.appendingPathComponent("directory-redirect")
            let certificate = ca(for: view)
            try Command.run("/usr/bin/curl", ["--disable", "--silent", "--show-error", "--fail", "--noproxy", "*",
                "--resolve", "\(view.project.host):\(view.project.httpsPort):127.0.0.1", "--cacert", certificate.path,
                "--dump-header", headers.path, "--output", "/dev/null", view.address + path], errorOutput: .standardError,
                failure: "The bundled web server directory redirect failed.")
            let lines = try String(contentsOf: headers, encoding: .utf8).split(whereSeparator: \.isNewline)
            try require(lines.contains { $0.caseInsensitiveCompare("Location: \(location)") == .orderedSame },
                        "Directory redirect had an unexpected location: \(lines)")
        }

        var id: UUID
        do {
            let first = try launch(using: bundle)
            defer { first.stopAll() }
            let snapshot = try first.snapshot()
            try require(!snapshot.homebrew && snapshot.components.filter(\.bundled).count == 4 &&
                        snapshot.components.filter(\.bundled).allSatisfy { $0.installed && $0.version != nil },
                        "Bundled versions are missing or Homebrew was detected in the isolated prefix")
            var options = ProjectOptions.newInstance
            options.routing = .direct
            let draft = ProjectDraft(name: "Bundled", folder: folder.path, host: "bundled.test", port: try ephemeralLoopbackPort(),
                                     kind: .existing, php: true, options: options)
            id = try first.create(draft)
            try first.start(id)
            try require(try String(contentsOf: hosts, encoding: .utf8).contains("127.0.0.1\tbundled.test\n"),
                        "Starting an instance did not register its local address")
            let phpVersion = snapshot.components.first { $0.id == Runtime.bundledPHP.rawValue }?.version
            try require(try request(id, on: first, path: "/?write=1") == "\(phpVersion ?? "missing"):1", "Bundled PHP did not use the isolated database")
            let view = try first.view(id)
            try checkDirectoryRedirect(view, path: "/nested", location: view.address + "/nested/")
        }
        let updated = try launch(using: relocated)
        defer { updated.stopAll() }
        try updated.start(id)
        try require(try request(id, on: updated).hasSuffix(":1"), "Replacing the application lost database contents or credentials")
        let view = try updated.view(id)
        let database = Database(programs: Programs(prefix: prefix, bundle: relocated), secrets: credentials,
                                project: view.project, paths: ProjectPaths(root: URL(fileURLWithPath: view.logs)))
        try database.query("CREATE VIEW totals AS SELECT COUNT(*) FROM notes;", user: "root", password: "root", database: "app")
        try rejects("Username change did not report the dependent view", containing: "View app.totals uses this account as its DEFINER") {
            try updated.changeDatabase(DatabaseEdit(id: id, name: "app", user: "demo", password: nil))
        }
        try require(try updated.view(id).project.database == .initial && updated.view(id).running,
                    "Blocked username change altered the catalog or stopped the instance")
        try database.query("SELECT * FROM totals; DROP VIEW totals;", user: "root", password: "root", database: "app")
        try updated.changeDatabase(DatabaseEdit(id: id, name: "app", user: "demo", password: nil))
        try require(try updated.view(id).project.database?.user == "demo", "Username change failed after removing the dependency")
        try database.query("SELECT * FROM notes;", user: "demo", password: "root", database: "app")
        try updated.archive(id)
        try require(try String(contentsOf: hosts, encoding: .utf8) == manual, "Archiving an instance did not remove its local address")
        try updated.restore(id)
        try require(try String(contentsOf: hosts, encoding: .utf8).contains("127.0.0.1\tbundled.test\n"),
                    "Restoring an instance did not restore its local address")
        print("PASS relocated bundled Apache, PHP, MariaDB and HTTPS, retained database and view dependencies")

        let caddySite = working.appendingPathComponent("Caddy Site")
        let docs = caddySite.appendingPathComponent("docs")
        try files.createDirectory(at: docs, withIntermediateDirectories: true)
        try writePrivate("Home", to: caddySite.appendingPathComponent("index.html"))
        try writePrivate("Docs", to: docs.appendingPathComponent("index.html"))
        try writePrivate("<?php echo 'PHP';", to: caddySite.appendingPathComponent("check.php"))
        let options = ProjectOptions(web: .caddy, php: .bundledPHP, database: .bundledMariaDB, routing: .direct, manageHosts: true)
        var usedPorts = Set([view.project.httpsPort])
        func caddyDraft(_ host: String) throws -> ProjectDraft {
            var port = try ephemeralLoopbackPort()
            while !usedPorts.insert(port).inserted { port = try ephemeralLoopbackPort() }
            return ProjectDraft(name: host, folder: caddySite.path, host: host, port: port, kind: .existing, php: true, options: options)
        }
        let taken = try updated.create(caddyDraft("taken.test"))
        let other = try updated.create(caddyDraft("other.test"))
        try rejects("A manual hostname conflict allowed the instance to start") { try updated.start(taken) }
        let freeDraft = try caddyDraft("free.test")
        let free = try updated.create(freeDraft)
        try updated.start(free)
        try require(!files.fileExists(atPath: caddySite.appendingPathComponent("index.php").path), "Welcome page shadowed an existing HTML index")
        try updated.archive(taken)
        try rejects("A manual hostname conflict allowed the instance to be restored") { try updated.restore(taken) }
        try updated.edit(ProjectEdit(id: taken, draft: caddyDraft("fixed.test")))
        try updated.restore(taken)
        try updated.edit(ProjectEdit(id: other, draft: caddyDraft("other-fixed.test")))
        let hostEntries = try String(contentsOf: hosts, encoding: .utf8)
        try require(hostEntries.hasPrefix(manual) && hostEntries.contains("127.0.0.1\tother-fixed.test\n") &&
                    !hostEntries.contains("127.0.0.1\ttaken.test\n"), "Hostname recovery overwrote a manual mapping or missed the new name")
        print("PASS starting, archiving, restoring and editing instances with unrelated hostname conflicts")

        try require(try request(free, on: updated) == "Home", "Caddy skipped the root HTML index with PHP enabled")
        try require(try request(free, on: updated, path: "/docs/") == "Docs", "Caddy skipped the nested HTML index with PHP enabled")
        try checkDirectoryRedirect(updated.view(free), path: "/docs?lang=en", location: "./docs/?lang=en")
        try require(try request(free, on: updated, path: "/check.php") == "PHP", "Caddy did not execute PHP alongside HTML indexes")
        try writePrivate("<?php echo 'Front controller';", to: caddySite.appendingPathComponent("index.php"))
        try require(try request(free, on: updated) == "Front controller" && request(free, on: updated, path: "/route") == "Front controller",
                    "Caddy did not prefer the PHP index or preserve the front controller")
        try updated.stop(free)
        let moved = working.appendingPathComponent("Moved Site")
        try files.moveItem(at: caddySite, to: moved)
        try rejects("Caddy accepted a missing website folder", containing: "Instance Settings → Change Folder") { try updated.start(free) }
        try require(try !updated.view(free).running, "An instance with a missing website folder was marked running")
        let recovered = ProjectDraft(name: freeDraft.name, folder: moved.path, host: freeDraft.host, port: freeDraft.port,
                                     kind: freeDraft.kind, php: freeDraft.php, options: options)
        try updated.edit(ProjectEdit(id: free, draft: recovered))
        try updated.start(free)
        try require(try request(free, on: updated, path: "/docs/") == "Docs", "Selecting the moved folder did not recover the site")
        print("PASS Caddy HTML and PHP index routing, missing folder detection and folder recovery")

        let welcomeFolder = working.appendingPathComponent("Welcome Site")
        try files.createDirectory(at: welcomeFolder, withIntermediateDirectories: false)
        let welcome = try updated.create(ProjectDraft(name: "Shop <test>", folder: welcomeFolder.path, host: "welcome.localhost",
                                                       port: try ephemeralLoopbackPort(), kind: .existing, php: true, options: options))
        try updated.start(welcome)
        let body = try request(welcome, on: updated)
        try require(body.contains("Server created successfully") && body.contains("Shop &lt;test&gt;") &&
                    body.contains("welcome.localhost") && body.contains("PHP Version"), "Welcome page did not serve its banner and PHP diagnostics")
        print("PASS PHP welcome page and existing document-root preservation")
    }

    private static func databaseIntegration(working: URL, programs: Programs, runtime: Runtime) throws {
        let credentials = MemoryCredentials()
        func database(_ label: String) throws -> Database {
            let folder = working.appendingPathComponent("\(runtime.isMySQL ? "my" : "ma")-\(label)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let project = try Project(ProjectDraft(name: label, folder: working.path, host: "\(label).localhost", port: 8443,
                                                   kind: .existing, php: false, options: ProjectOptions(database: runtime)))
            return Database(programs: programs, secrets: credentials, project: project, paths: ProjectPaths(root: folder))
        }
        let dbA = try database("a")
        let dbB = try database("b")
        let a = try dbA.start()
        defer { Command.stop(a) }
        let b = try dbB.start()
        defer { Command.stop(b) }
        try require(dbA.paths.dbSocket != dbB.paths.dbSocket &&
                    dbA.paths.databaseDirectory(for: runtime) != dbB.paths.databaseDirectory(for: runtime),
                    "Database sockets and data directories are independent")
        try dbA.query("CREATE TABLE a_only (value INT); INSERT INTO a_only VALUES (1);", user: "root", password: "root", database: "app")
        try dbB.query("CREATE TABLE b_only (value INT); INSERT INTO b_only VALUES (2);", user: "root", password: "root", database: "app")
        try rejects("Schemas leak across projects") {
            try dbB.query("SELECT * FROM a_only;", user: "root", password: "root", database: "app")
        }
        let new = DatabaseSettings(name: "app_copy", user: "project_user")
        let newPassword = "local test 'quote' \\ backslash"
        try dbA.query("CREATE VIEW totals AS SELECT SUM(value) FROM a_only;", user: "root", password: "root", database: "app")
        try rejects("Username change did not report the dependent view", containing: "app.totals") {
            try dbA.change(from: .initial, to: new, password: newPassword) { _ in throw Failure("Unexpected credential save") }
        }
        try dbA.query("SELECT * FROM totals; DROP VIEW totals;", user: "root", password: "root", database: "app")
        try dbA.change(from: .initial, to: new, password: newPassword) { password in
            try credentials.write(password, dbA.project.id, "login")
        }
        try dbA.query("SELECT * FROM a_only;", user: new.user, password: newPassword, database: new.name)
        try rejects("Old credentials remained active") {
            try dbA.query("SELECT * FROM a_only;", user: "root", password: "root", database: "app")
        }
        try dbB.query("SELECT * FROM b_only;", user: "root", password: "root", database: "app")
        let rollback = DatabaseSettings(name: "failed_copy", user: "temporary_user")
        try rejects("A failed save did not return an error") {
            try dbA.change(from: new, to: rollback, password: "transient") { _ in throw Failure("Simulated save failure") }
        }
        try dbA.query("SELECT * FROM a_only;", user: new.user, password: newPassword, database: new.name)
        try rejects("The rolled-back login remained active") {
            try dbA.query("SELECT 1;", user: rollback.user, password: "transient", database: rollback.name)
        }
        print("PASS simultaneous \(runtime.label) instances, data isolation, credential rotation and rollback")
    }

    private static func webIntegration(working: URL, programs: Programs) throws {
        let files = FileManager.default
        let root = working.appendingPathComponent("web test")
        let authorize: StandardPorts.Authorize = { endpoint, httpsPort, httpPort, log in
            if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
                let arguments = StandardPorts.arguments(endpoint, httpsPort: httpsPort, httpPort: httpPort, log: log)
                try Command.run("/usr/bin/sudo", ["-n", "/usr/bin/ruby"] + arguments,
                                failure: "The macOS CI runner could not grant access to HTTPS port 443.")
            } else {
                try StandardPorts.authorize(endpoint, httpsPort: httpsPort, httpPort: httpPort, log: log)
            }
        }
        let engine = try Engine(root: root, programs: programs, passwords: MemoryCredentials(), authorizeStandardPorts: authorize)
        var completed = false
        defer {
            engine.stopAll()
            if !completed, let entries = files.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let file as URL in entries where file.pathExtension == "log" {
                    if let log = try? String(contentsOf: file, encoding: .utf8), !log.isEmpty {
                        print("\(file.lastPathComponent)\n\(log.split(separator: "\n").suffix(12).joined(separator: "\n"))")
                    }
                }
            }
        }
        let store = try ProjectStore(url: root.appendingPathComponent("projects.sqlite"))
        var projects = [Project]()
        for server in [Runtime.caddy, .nginx, .httpd] {
            let site = working.appendingPathComponent("\(server.rawValue) site")
            try files.createDirectory(at: site, withIntermediateDirectories: false)
            let php = "<?php echo '\(server.rawValue):' . ($_SERVER['HTTPS'] ?? 'off') . ':' . $_SERVER['SERVER_PORT'];"
            try writePrivate(php, to: site.appendingPathComponent("index.php"))
            try writePrivate("private", to: site.appendingPathComponent(".env"))
            let suffix = server == .nginx ? "tld" : "local"
            var project = try Project(ProjectDraft(name: server.label, folder: site.path, host: "\(server.rawValue).\(suffix)", port: 8443,
                                                  kind: .existing, php: true, options: ProjectOptions(web: server, routing: .shared)))
            project.database = nil
            try store.save(project)
            try engine.start(project.id)
            try require(project.httpsPort == 443 && project.url.port == nil, "Shared project does not use a standard HTTPS address")
            projects.append(project)
        }

        func request(_ project: Project, path: String) throws -> String {
            let output = working.appendingPathComponent("http-response")
            let errors = root.appendingPathComponent("curl.log")
            let view = try engine.view(project.id)
            let certificateRoot = project.routed ? root.appendingPathComponent("router") : URL(fileURLWithPath: view.logs)
            let ca = certificateRoot.appendingPathComponent("caddy-data/caddy/pki/authorities/local/root.crt")
            try Command.run("/usr/bin/curl", ["--disable", "--silent", "--show-error", "--fail", "--noproxy", "*",
                                             "--retry", "4", "--retry-all-errors", "--retry-delay", "1", "--max-time", "3",
                                             "--connect-to", "\(project.host):\(project.httpsPort):127.0.0.1:\(project.httpsPort)",
                                             "--cacert", ca.path, "--stderr", errors.path,
                                             "--output", output.path, project.url.absoluteString + path],
                            timeout: 20, failure: "HTTPS request for \(project.host) failed.")
            return try String(contentsOf: output, encoding: .utf8)
        }
        for project in projects {
            let expected = "\(project.configuration.web.rawValue):on:443"
            let body = try request(project, path: "/")
            try require(body == expected, "Wrong HTTPS backend or PHP response. Expected \(expected), got \(body)")
            try rejects("Web server exposed a private project file") { _ = try request(project, path: "/.env") }
        }
        let config = try String(contentsOf: root.appendingPathComponent("router/Caddyfile"), encoding: .utf8)
        if config.contains("http://\(projects[0].host):") {
            let project = projects[0]
            let headers = working.appendingPathComponent("http-redirect-headers")
            let errors = root.appendingPathComponent("curl.log")
            try Command.run("/usr/bin/curl", ["--disable", "--silent", "--show-error", "--noproxy", "*",
                                             "--max-time", "8", "--connect-to", "\(project.host):80:127.0.0.1:80",
                                             "--dump-header", headers.path, "--stderr", errors.path,
                                             "--output", "/dev/null", "http://\(project.host)/"],
                            failure: "The HTTP request for the bare hostname failed.")
            let response = try String(contentsOf: headers, encoding: .utf8)
            let lines = response.split(whereSeparator: \.isNewline)
            try require(lines.first?.contains(" 308 ") == true && lines.contains {
                $0.caseInsensitiveCompare("Location: \(project.url.absoluteString)/") == .orderedSame
            }, "Unexpected HTTP redirect: \(response)")
        }
        try engine.archive(projects[0].id)
        try require(try request(projects[1], path: "/") == "nginx:on:443", "Removing a route interrupted another project")
        try engine.restore(projects[0].id)
        try engine.start(projects[0].id)
        try require(try request(projects[0], path: "/") == "caddy:on:443", "Restoring a project did not restore its route")

        let php: Runtime = programs.has(.php84) ? .php84 : .php
        let port = try ephemeralLoopbackPort()
        let change = ProjectDraft(name: "Dedicated", folder: projects[0].folder, host: "dedicated.localhost", port: port,
                                  kind: .existing, php: true, options: ProjectOptions(php: php))
        try engine.edit(ProjectEdit(id: projects[0].id, draft: change))
        let dedicated = try engine.view(projects[0].id)
        try require(dedicated.running && !dedicated.project.routed && dedicated.project.configuration.php == php,
                    "Editing a running project did not apply dedicated routing and the PHP runtime")
        try require(try request(dedicated.project, path: "/") == "caddy:on:\(port)", "Dedicated HTTPS did not serve PHP")
        try require(try request(projects[2], path: "/") == "httpd:on:443", "Changing a route interrupted another project")
        completed = true
        print("PASS shared and dedicated HTTPS, Caddy/Nginx/Apache PHP, private files and live route updates")
    }
}
