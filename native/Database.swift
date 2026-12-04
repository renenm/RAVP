import Foundation

protocol Credentials {
    func read(_ project: UUID, _ account: String) throws -> String?
    func write(_ value: String, _ project: UUID, _ account: String) throws
    func remove(_ project: UUID, _ account: String) throws
}

extension Passwords: Credentials {}

struct Database {
    let programs: Programs
    let secrets: any Credentials
    let project: Project
    let paths: ProjectPaths

    private var runtime: Runtime { project.configuration.database }
    private var admin: String { "ravp_admin" }
    private var server: String { executable(runtime.databaseServer) }
    private var dataDirectory: URL { paths.databaseDirectory(for: runtime) }

    private func executable(_ name: String) -> String { programs.executable(runtime, "bin/\(name)") }

    func password() throws -> String {
        if let password = try secrets.read(project.id, "login") { return password }
        throw Failure("The database credential is missing from Keychain.")
    }

    private func administratorPassword() throws -> String {
        if let password = try secrets.read(project.id, "admin") { return password }
        throw Failure("The database management credential is missing from Keychain.")
    }

    func start() throws -> Process {
        guard let settings = project.database else { throw Failure("This instance has no database.") }
        guard programs.has(runtime) else { throw Failure("Install \(runtime.label) first.") }
        guard paths.dbSocket.path.utf8.count < 104 else {
            throw Failure("The database socket path is too long for macOS.")
        }
        if !FileManager.default.fileExists(atPath: dataDirectory.path) {
            try initialize(settings)
        }
        try rememberRuntimeVersion()
        let process = try launch(data: dataDirectory)
        do {
            try ready(process, user: admin, password: administratorPassword())
            return process
        } catch {
            Command.stop(process)
            throw error
        }
    }

    func rememberRuntimeVersion() throws {
        guard FileManager.default.fileExists(atPath: dataDirectory.path) else { return }
        let file = paths.databaseVersion(for: runtime)
        let previous = (try? String(contentsOf: file, encoding: .utf8)).flatMap { PackageVersion($0) }
        guard let current = programs.version(runtime).flatMap({ PackageVersion($0) }) else {
            if previous != nil { throw Failure("RAVP could not verify the installed \(runtime.label) version for this database.") }
            return
        }
        if let previous {
            guard Runtime.releaseSeries(previous.release) == Runtime.releaseSeries(current.release), current >= previous else {
                throw Failure("This database uses \(runtime.family.name) \(previous.release). Install a compatible version from the same series before starting it.")
            }
        }
        if current != previous { try writePrivate(current.release, to: file) }
    }

    private func launch(data: URL) throws -> Process {
        let args = ["--no-defaults", "--basedir=\(programs.directory(runtime))", "--datadir=\(data.path)",
                    "--socket=\(paths.dbSocket.path)", "--pid-file=\(paths.dbPid.path)", "--tmpdir=\(paths.root.path)",
                    "--skip-networking", "--skip-log-bin", "--skip-general-log"]
        let mysql = runtime.isMySQL ? ["--mysqlx=OFF", "--persisted-globals-load=OFF"] : []
        return try Command.launch(server, args + mysql, log: paths.databaseLog(for: runtime))
    }

    private func ready(_ process: Process, user: String, password: String) throws {
        try Command.wait(for: process, message: "\(runtime.label) did not start. Open the instance logs for details.") {
            guard FileManager.default.fileExists(atPath: paths.dbSocket.path) else { return false }
            return (try? query("SELECT 1;", user: user, password: password)) != nil
        }
    }

    private func initialize(_ settings: DatabaseSettings) throws {
        let working = try privateDirectory()
        defer { try? FileManager.default.removeItem(at: working) }
        let staged = working.appendingPathComponent(dataDirectory.lastPathComponent)
        let managementPassword = UUID().uuidString + UUID().uuidString
        let appPassword = DatabaseSettings.initialPassword
        // The MariaDB shell initializer splits --basedir and additional flags on spaces.
        let directory = URL(fileURLWithPath: programs.directory(runtime), isDirectory: true)
        let args = ["--no-defaults", "--basedir=\(runtime.isMySQL ? directory.path : ".")", "--datadir=\(staged.path)"]
        let script = programs.isBundled(runtime) ? "scripts/mariadb-install-db" : "bin/mariadb-install-db"
        let initializer = runtime.isMySQL ? server : programs.executable(runtime, script)
        let initialize = runtime.isMySQL ? ["--initialize-insecure", "--tmpdir=\(working.path)"] : [
            "--auth-root-authentication-method=normal", "--skip-test-db", "--skip-networking"
        ]
        let log = paths.databaseLog(for: runtime)
        if !FileManager.default.fileExists(atPath: log.path) { try writePrivate("", to: log) }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        try output.seekToEnd()
        try Command.run(initializer, args + initialize, timeout: 120, environment: ["TMPDIR": working.path], directory: directory,
                        output: output, errorOutput: output,
                        failure: "\(runtime.label) could not set up its data directory. Open the instance logs for details.")

        let process = try launch(data: staged)
        do {
            try ready(process, user: "root", password: "")
            try query("""
                CREATE USER \(account(admin)) IDENTIFIED BY \(literal(managementPassword));
                GRANT ALL PRIVILEGES ON *.* TO \(account(admin)) WITH GRANT OPTION;
                """, user: "root", password: "")
            try query("""
                DROP USER IF EXISTS 'root'@'localhost', 'root'@'127.0.0.1', 'root'@'::1';
                CREATE DATABASE `\(settings.name)` CHARACTER SET utf8mb4;
                \(create(settings, password: appPassword))
                """, user: admin, password: managementPassword)
            try query("SELECT 1;", user: settings.user, password: appPassword, database: settings.name)
            try secrets.write(managementPassword, project.id, "admin")
            try secrets.write(appPassword, project.id, "login")
            Command.stop(process)
            try FileManager.default.moveItem(at: staged, to: dataDirectory)
        } catch {
            Command.stop(process)
            try? secrets.remove(project.id, "login")
            try? secrets.remove(project.id, "admin")
            throw error
        }
    }

    func change(from current: DatabaseSettings, to next: DatabaseSettings, password: String?, save: (String) throws -> Void) throws {
        try next.validate()
        guard next.user != admin else { throw Failure("This login name is reserved by RAVP.") }
        let originalPassword = try self.password()
        let newPassword = password ?? originalPassword
        try DatabaseSettings.validatePassword(newPassword)
        let managementPassword = try administratorPassword()
        let moved = current.name != next.name
        let renamed = current.user != next.user
        if !moved && !renamed && originalPassword == newPassword { return }

        var createdDatabase = false
        var createdUser = false
        var grantedNewDatabase = false
        var changedPassword = false
        var lockedOldUser = false
        var revokedOldGrant = false
        do {
            if renamed {
                try query("ALTER USER \(account(current.user)) ACCOUNT LOCK;", user: admin, password: managementPassword)
                lockedOldUser = true
                try checkUsernameChange(current.user, adminPassword: managementPassword)
            }
            if moved {
                try query("CREATE DATABASE `\(next.name)` CHARACTER SET utf8mb4;", user: admin, password: managementPassword)
                createdDatabase = true
                try copy(from: current.name, to: next.name, adminPassword: managementPassword)
            }
            if renamed {
                try query("CREATE USER \(account(next.user)) IDENTIFIED BY \(literal(newPassword));",
                          user: admin, password: managementPassword)
                createdUser = true
                try query(grant(next), user: admin, password: managementPassword)
            } else {
                if moved {
                    try query(grant(next), user: admin, password: managementPassword)
                    grantedNewDatabase = true
                }
                if originalPassword != newPassword {
                    try setPassword(newPassword, user: next.user, adminPassword: managementPassword)
                    changedPassword = true
                }
            }
            try query("SELECT 1;", user: next.user, password: newPassword, database: next.name)
            if moved && !renamed {
                try query(revoke(current), user: admin, password: managementPassword)
                revokedOldGrant = true
            }
            try save(newPassword)
        } catch {
            do {
                if lockedOldUser {
                    try query("ALTER USER \(account(current.user)) ACCOUNT UNLOCK;", user: admin, password: managementPassword)
                }
                if revokedOldGrant { try query(grant(current), user: admin, password: managementPassword) }
                if createdUser {
                    try query("DROP USER \(account(next.user));", user: admin, password: managementPassword)
                }
                if changedPassword { try setPassword(originalPassword, user: current.user, adminPassword: managementPassword) }
                if grantedNewDatabase { try query(revoke(next), user: admin, password: managementPassword) }
                if createdDatabase {
                    try query("DROP DATABASE `\(next.name)`;", user: admin, password: managementPassword)
                }
            } catch {
                throw Failure("Database settings could not be rolled back completely. The original schema has been retained.")
            }
            throw error
        }
        if renamed {
            // The account is already locked. Delete it if possible so names can be reused.
            try? query("DROP USER \(account(current.user));", user: admin, password: managementPassword)
        }
    }

    private func checkUsernameChange(_ user: String, adminPassword: String) throws {
        // The account is locked against new connections. Existing sessions could still create objects.
        let statement = """
            SELECT 'Close its active database connections and try again.'
            FROM information_schema.PROCESSLIST WHERE CAST(USER AS BINARY) = \(literal(user)) LIMIT 1;

            SELECT CONCAT(object_kind, ' ', schema_name, '.', object_name,
                          ' uses this account as its DEFINER. Update the SQL definition before retrying.')
            FROM (
                SELECT 'View' AS object_kind, TABLE_SCHEMA AS schema_name, TABLE_NAME AS object_name, DEFINER
                FROM information_schema.VIEWS
                UNION ALL SELECT 'Routine', ROUTINE_SCHEMA, ROUTINE_NAME, DEFINER FROM information_schema.ROUTINES
                UNION ALL SELECT 'Trigger', TRIGGER_SCHEMA, TRIGGER_NAME, DEFINER FROM information_schema.TRIGGERS
                UNION ALL SELECT 'Event', EVENT_SCHEMA, EVENT_NAME, DEFINER FROM information_schema.EVENTS
            ) AS dependencies
            WHERE CAST(SUBSTRING_INDEX(DEFINER, '@', 1) AS BINARY) = \(literal(user))
              AND LOWER(SUBSTRING(DEFINER, \(user.count + 1))) = '@localhost'
            LIMIT 1;
            """
        let output = Pipe()
        try query(statement, user: admin, password: adminPassword, output: output.fileHandleForWriting)
        try output.fileHandleForWriting.close()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if let message = result.split(whereSeparator: \.isNewline).first {
            throw Failure("Cannot change the username \(user). \(message)")
        }
    }

    private func setPassword(_ password: String, user: String, adminPassword: String) throws {
        try query("ALTER USER \(account(user)) IDENTIFIED BY \(literal(password));", user: admin, password: adminPassword)
    }

    private func create(_ settings: DatabaseSettings, password: String) -> String {
        "CREATE USER \(account(settings.user)) IDENTIFIED BY \(literal(password)); " + grant(settings)
    }

    private func account(_ user: String) -> String { "'\(user)'@'localhost'" }
    private func literal(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "''") + "'" }

    private func grant(_ settings: DatabaseSettings) -> String {
        "GRANT ALL PRIVILEGES ON `\(settings.name.replacingOccurrences(of: "_", with: "\\_"))`.* TO \(account(settings.user));"
    }

    private func revoke(_ settings: DatabaseSettings) -> String {
        "REVOKE ALL PRIVILEGES ON `\(settings.name.replacingOccurrences(of: "_", with: "\\_"))`.* FROM \(account(settings.user));"
    }

    private func privateDirectory() throws -> URL {
        let working = paths.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return working
    }

    func query(_ statement: String, user: String, password: String, database: String? = nil, output: FileHandle? = nil) throws {
        try withClient(user: user, password: password) { working, options in
            let sql = working.appendingPathComponent("query")
            try writePrivate("SET SESSION sql_mode=CONCAT_WS(',', NULLIF(@@sql_mode, ''), 'NO_BACKSLASH_ESCAPES');\n" + statement, to: sql)
            let input = try FileHandle(forReadingFrom: sql)
            try FileManager.default.removeItem(at: sql)
            defer { try? input.close() }
            let args = options + ["--batch", "--skip-column-names"] + (database.map { [$0] } ?? [])
            try Command.run(executable(runtime.databaseClient), args,
                            input: input, output: output, failure: "\(runtime.label) rejected the operation.")
        }
    }

    private func copy(from current: String, to next: String, adminPassword: String) throws {
        try withClient(user: admin, password: adminPassword) { working, options in
            let dump = working.appendingPathComponent("dump")
            try writePrivate("", to: dump)
            let output = try FileHandle(forWritingTo: dump)
            defer { try? output.close() }
            let mysql = runtime.isMySQL ? ["--set-gtid-purged=OFF", "--no-tablespaces"] : []
            try Command.run(executable(runtime.databaseDump),
                            options + mysql + ["--single-transaction", "--hex-blob", "--routines", "--events", current],
                            timeout: 180, output: output, failure: "\(runtime.label) could not back up the original schema.")
            let input = try FileHandle(forReadingFrom: dump)
            defer { try? input.close() }
            try Command.run(executable(runtime.databaseClient), options + [next],
                            timeout: 180, input: input, failure: "\(runtime.label) could not restore the schema under the new name.")
        }
    }

    private func withClient<T>(user: String, password: String, run: (URL, [String]) throws -> T) throws -> T {
        let working = try privateDirectory()
        defer { try? FileManager.default.removeItem(at: working) }
        let config = working.appendingPathComponent("client.cnf")
        let escaped = password.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        try writePrivate("[client]\npassword=\"\(escaped)\"\n", to: config)
        return try run(working, ["--defaults-file=\(config.path)", "--protocol=socket", "--socket=\(paths.dbSocket.path)",
                                 "--user=\(user)", "--default-character-set=utf8mb4"])
    }
}
