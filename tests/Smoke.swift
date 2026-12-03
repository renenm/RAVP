import Foundation

private final class MemoryCredentials: Credentials {
    private var values: [String: String] = [:]
    func read(_ project: UUID, _ account: String) throws -> String? { values[project.uuidString + account] }
    func write(_ value: String, _ project: UUID, _ account: String) throws { values[project.uuidString + account] = value }
    func remove(_ project: UUID, _ account: String) throws { values.removeValue(forKey: project.uuidString + account) }
}

@main
struct Smoke {
    static func main() throws {
        let working = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: working) }
        let one = try Project(ProjectDraft(name: "One", folder: working.path, host: "one.localhost",
                                           port: 8443, kind: .existing, php: false))
        let two = try Project(ProjectDraft(name: "Two", folder: working.path, host: "two.localhost",
                                           port: 8444, kind: .wordpress, php: false))
        try require(one.id != two.id && one.database == .initial && !one.php, "Project defaults")
        try require(two.php && two.database == .initial, "WordPress dependencies")
        try require(caddyQuote("/a b/\"c") == "\"/a b/\\\"c\"", "Caddy path quoting")
        for host in ["foo..localhost", "remote.com", "x.localhost/config", "x\nlocalhost"] {
            try rejects("Invalid host accepted") {
                _ = try Project(ProjectDraft(name: "Invalid", folder: working.path, host: host,
                                             port: 8445, kind: .existing, php: false))
            }
        }
        try rejects("System schema accepted") { try DatabaseSettings(name: "mysql", user: "root").validate() }
        try rejects("Control characters accepted") { try DatabaseSettings.validatePassword("bad\npass") }
        let store = try ProjectStore(url: working.appendingPathComponent("projects.sqlite"))
        try store.save(one)
        try store.save(two)
        try require(Set(try store.list().map(\.id)) == Set([one.id, two.id]), "Independent projects persist")
        print("PASS project validation, profile defaults, Caddy quoting and SQLite persistence")
        try wordpressInstallation(working: working)
        if CommandLine.arguments.contains("--mariadb") {
            try integration(working: working, one: one, two: two)
        }
    }

    private static func require(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
        if try !value() { throw Failure(label) }
    }

    private static func rejects(_ label: String, _ value: () throws -> Void) throws {
        do { try value() } catch { return }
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
        let project = try Project(ProjectDraft(name: "WordPress", folder: destination.path, host: "wp.localhost",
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
        print("PASS WordPress archive installation, private database settings and rollback")
    }

    private static func integration(working: URL, one: Project, two: Project) throws {
        let credentials = MemoryCredentials()
        func database(_ project: Project, _ label: String) throws -> Database {
            let folder = working.appendingPathComponent(label)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            return Database(programs: Programs(), secrets: credentials, project: project, paths: ProjectPaths(root: folder))
        }
        let dbA = try database(one, "a")
        let dbB = try database(two, "b")
        let a = try dbA.start()
        defer { Command.stop(a) }
        let b = try dbB.start()
        defer { Command.stop(b) }
        try require(dbA.paths.dbSocket != dbB.paths.dbSocket && dbA.paths.dbData != dbB.paths.dbData,
                    "Database sockets and data directories are independent")
        try dbA.query("CREATE TABLE a_only (value INT); INSERT INTO a_only VALUES (1);", user: "root", password: "root", database: "app")
        try dbB.query("CREATE TABLE b_only (value INT); INSERT INTO b_only VALUES (2);", user: "root", password: "root", database: "app")
        try rejects("Schemas leak across projects") {
            try dbB.query("SELECT * FROM a_only;", user: "root", password: "root", database: "app")
        }
        let new = DatabaseSettings(name: "app_copy", user: "project_user")
        let newPassword = "local test 'quote' \\ backslash"
        try dbA.change(from: .initial, to: new, password: newPassword) { password in
            try credentials.write(password, one.id, "login")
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
        print("PASS simultaneous MariaDB instances, data isolation, credential rotation and rollback")
    }
}
