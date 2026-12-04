import Foundation
import Security
import SQLite3

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Kind: String, Codable { case existing, staticSite, wordpress }

enum Routing: String, Codable {
    case direct, shared
    static let sharedPort = 443
}

struct ProjectOptions: Codable, Equatable {
    var web: Runtime = .caddy
    var php: Runtime = .php
    var database: Runtime = .mariadb
    var routing: Routing = .direct
    var manageHosts = false

    static let newInstance = ProjectOptions(web: .bundledApache, php: .bundledPHP, database: .bundledMariaDB,
                                            routing: .shared, manageHosts: true)
}

struct ProjectDraft: Decodable {
    let name: String
    let folder: String
    let host: String
    let port: Int
    let kind: Kind
    let php: Bool
    var options: ProjectOptions? = nil
}

struct Project: Codable, Identifiable {
    let id: UUID
    let name: String
    let folder: String
    let host: String
    let port: Int
    let kind: Kind
    let php: Bool
    var database: DatabaseSettings?
    private let options: ProjectOptions?
    var archived: Bool?
    var configuration: ProjectOptions { options ?? ProjectOptions() }
    var httpsPort: Int { configuration.routing == .shared ? Routing.sharedPort : port }
    var routed: Bool { configuration.routing == .shared || configuration.web != .caddy }
    var supportsHostsMapping: Bool { !host.hasSuffix(".localhost") }
    var managedHostname: String? { configuration.manageHosts && supportsHostsMapping ? host : nil }
    var url: URL { URL(string: "https://\(host)" + (httpsPort == Routing.sharedPort ? "" : ":\(httpsPort)"))! }

    static func folderExists(at path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    init(_ draft: ProjectDraft, updating original: Project? = nil) throws {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = draft.host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let options = draft.options ?? original?.configuration ?? .newInstance
        guard !name.isEmpty, name.count <= 80 else { throw Failure("Enter an instance name of up to 80 characters.") }
        guard host.utf8.count <= 253, labels.count > 1, labels.last?.range(of: "^[a-z]", options: .regularExpression) != nil,
              labels.allSatisfy({ $0.range(of: "^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$", options: .regularExpression) != nil }) else {
            throw Failure("Enter a hostname such as my-site.test, without https:// or a port.")
        }
        let customPort = (1024...65535).contains(draft.port)
        guard options.routing == .shared || customPort else { throw Failure("Choose an HTTPS port between 1024 and 65535.") }
        let folder = URL(fileURLWithPath: draft.folder).resolvingSymlinksInPath().standardizedFileURL
        guard draft.folder.hasPrefix("/"), folder.path != "/",
              folder.path.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              Self.folderExists(at: folder.path) else {
            throw Failure("Choose an existing folder to serve.")
        }
        guard options.web.kind == .web, options.php.kind == .php, options.database.kind == .database else {
            throw Failure("Choose a web server, PHP version and database version.")
        }
        if let original {
            guard original.kind == draft.kind, original.kind != .wordpress || original.folder == folder.path else {
                throw Failure("A WordPress instance stays in the folder where it was installed.")
            }
            guard original.configuration.database == options.database else {
                throw Failure("The database version is fixed for an existing instance.")
            }
        }
        self.id = original?.id ?? UUID()
        self.name = name
        self.folder = folder.path
        self.host = host
        self.port = customPort ? draft.port : 8443
        self.kind = draft.kind
        self.php = (original == nil && draft.kind != .staticSite) || draft.kind == .wordpress || draft.php
        self.database = original.map(\.database) ?? .initial
        self.options = options
        self.archived = original?.archived
    }
}

struct DatabaseSettings: Equatable, Codable {
    let name: String
    let user: String
    static let initial = DatabaseSettings(name: "app", user: "root")
    static let initialPassword = "root"

    func validate() throws {
        guard name.range(of: "^[a-z][a-z0-9_]{0,62}$", options: .regularExpression) != nil,
              !["mysql", "performance_schema", "information_schema", "sys", "test"].contains(name) else {
            throw Failure("Use up to 63 lowercase letters, digits or underscores for the database name. Begin with a letter and avoid system names.")
        }
        guard user.range(of: "^[a-zA-Z][a-zA-Z0-9_]{0,31}$", options: .regularExpression) != nil,
              !user.lowercased().hasPrefix("ravp_"), user.lowercased() != "mariadb.sys" else {
            throw Failure("Use up to 32 letters, digits or underscores for the login. Begin with a letter and avoid the reserved ravp_ prefix.")
        }
    }

    static func validatePassword(_ password: String) throws {
        guard !password.isEmpty, password.utf8.count <= 255,
              password.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw Failure("Use a password of 1–255 UTF-8 bytes without control characters.")
        }
    }
}

struct ProjectPaths {
    let root: URL
    var dbData: URL { databaseDirectory(for: .mariadb) }
    func databaseDirectory(for runtime: Runtime) -> URL {
        root.appendingPathComponent(runtime.isMySQL ? "mysql" : "mariadb", isDirectory: true)
    }
    var dbSocket: URL { root.appendingPathComponent("db.sock") }
    var dbPid: URL { root.appendingPathComponent("db.pid") }
    func databaseLog(for runtime: Runtime) -> URL {
        root.appendingPathComponent(runtime.isMySQL ? "mysql.log" : "mariadb.log")
    }
    func databaseVersion(for runtime: Runtime) -> URL {
        root.appendingPathComponent(runtime.isMySQL ? "mysql-version" : "mariadb-version")
    }
    var phpConfig: URL { root.appendingPathComponent("php-fpm.conf") }
    var phpSocket: URL { root.appendingPathComponent("php.sock") }
    var phpLog: URL { root.appendingPathComponent("php.log") }
    var webConfig: URL { root.appendingPathComponent("Caddyfile") }
    var webLog: URL { root.appendingPathComponent("caddy.log") }
    var wpConfig: URL { root.appendingPathComponent("wordpress-settings.php") }

    func prepare() throws {
        guard dbSocket.path.utf8.count < 104, phpSocket.path.utf8.count < 104 else {
            throw Failure("The macOS account’s home directory is too long for a Unix socket.")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
}

final class ProjectStore {
    private let db: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let connection else {
            if let connection { sqlite3_close(connection) }
            throw Failure("Unable to open the project catalog.")
        }
        db = connection
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try execute("CREATE TABLE IF NOT EXISTS projects (id TEXT PRIMARY KEY, config BLOB NOT NULL)")
        } catch {
            sqlite3_close(db)
            throw error
        }
    }

    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure("Unable to update the project catalog.") }
    }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure("Unable to prepare a project catalog operation.")
        }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    func list() throws -> [Project] {
        try statement("SELECT config FROM projects ORDER BY rowid") { statement in
            var projects = [Project]()
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE: return projects
                case SQLITE_ROW:
                    guard let blob = sqlite3_column_blob(statement, 0) else { throw Failure("A saved project is invalid.") }
                    let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 0)))
                    projects.append(try JSONDecoder().decode(Project.self, from: data))
                default: throw Failure("Unable to read the project catalog.")
                }
            }
        }
    }

    func save(_ project: Project) throws {
        let data = try JSONEncoder().encode(project)
        try statement("INSERT INTO projects VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET config=excluded.config") { statement in
            sqlite3_bind_text(statement, 1, project.id.uuidString, -1, transient)
            _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure("Unable to save the project.") }
        }
    }

    func delete(_ project: Project) throws {
        try statement("DELETE FROM projects WHERE id=?") { statement in
            sqlite3_bind_text(statement, 1, project.id.uuidString, -1, transient)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure("Unable to remove the project.") }
        }
    }
}

struct Passwords {
    private func query(_ project: UUID, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.ravp.local.database",
         kSecAttrAccount as String: "\(project.uuidString):\(account)"]
    }

    func read(_ project: UUID, _ account: String) throws -> String? {
        var options = query(project, account)
        options[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(options as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, let value = String(data: bytes, encoding: .utf8) else {
            throw Failure("Unable to read a credential from Keychain (\(status)).")
        }
        return value
    }

    func write(_ value: String, _ project: UUID, _ account: String) throws {
        let options = query(project, account)
        let data = Data(value.utf8)
        let update = SecItemUpdate(options as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw Failure("Unable to update a credential in Keychain (\(update)).") }
        var item = options
        item[kSecValueData as String] = data
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure("Unable to save a credential in Keychain (\(added)).") }
    }

    func remove(_ project: UUID, _ account: String) throws {
        let status = SecItemDelete(query(project, account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure("Unable to remove a credential from Keychain (\(status)).")
        }
    }
}

func writePrivate(_ text: String, to url: URL) throws {
    try Data(text.utf8).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}
