import Foundation

struct WordPress {
    let project: Project
    let paths: ProjectPaths

    func install(settings: DatabaseSettings, password: String,
                 download: (URL) throws -> Void = WordPress.downloadArchive, save: () throws -> Void) throws {
        let files = FileManager.default
        let destination = URL(fileURLWithPath: project.folder)
        guard try files.contentsOfDirectory(atPath: destination.path).allSatisfy({ $0 == ".DS_Store" }) else {
            throw Failure("Choose an empty document root for WordPress.")
        }
        let working = paths.root.appendingPathComponent("wordpress-download")
        try files.createDirectory(at: working, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: working) }
        let archive = working.appendingPathComponent("latest.tar.gz")
        try download(archive)
        let extracted = try extract(archive, in: working)

        let config = """
            <?php
            require \(phpString(paths.wpConfig.path));
            if (!defined('ABSPATH')) define('ABSPATH', __DIR__ . '/');
            require ABSPATH . 'wp-settings.php';
            """
        try writePrivate(config, to: extracted.appendingPathComponent("wp-config.php"))
        var installed: [URL] = []
        do {
            try writeSettings(settings, password: password)
            for item in try files.contentsOfDirectory(at: extracted, includingPropertiesForKeys: nil) {
                let target = destination.appendingPathComponent(item.lastPathComponent)
                try files.moveItem(at: item, to: target)
                installed.append(target)
            }
            try save()
        } catch {
            for target in installed.reversed() { try? files.removeItem(at: target) }
            try? files.removeItem(at: paths.wpConfig)
            throw error
        }
    }

    private static func downloadArchive(_ archive: URL) throws {
        let source = archive.deletingLastPathComponent().appendingPathComponent("source")
        try writePrivate("", to: source)
        let endpoint = try FileHandle(forWritingTo: source)
        defer { try? endpoint.close() }
        try Command.run("/usr/bin/curl", [
            "--disable", "--fail", "--silent", "--show-error", "--proto", "=https",
            "--location", "--max-redirs", "3", "--proto-redir", "=https",
            "--connect-timeout", "15", "--max-time", "180", "--max-filesize", "75000000",
            "--write-out", "%{url_effective}", "--output", archive.path, "https://wordpress.org/latest.tar.gz"
        ], timeout: 185, output: endpoint, failure: "RAVP could not download WordPress from wordpress.org.")
        let effective = try String(contentsOf: source, encoding: .utf8)
        guard let url = URL(string: effective), url.scheme == "https",
              let host = url.host, ["wordpress.org", "www.wordpress.org", "downloads.wordpress.org"].contains(host) else {
            throw Failure("WordPress redirected the download to an unrecognized source.")
        }
    }

    private func extract(_ archive: URL, in working: URL) throws -> URL {
        let files = FileManager.default
        let unpacked = working.appendingPathComponent("unpacked", isDirectory: true)
        try files.createDirectory(at: unpacked, withIntermediateDirectories: false)
        try Command.run("/usr/bin/tar", [
            "-xzf", archive.path, "--no-same-owner", "--no-same-permissions", "--no-mac-metadata",
            "--keep-old-files", "-C", unpacked.path
        ], timeout: 60, failure: "RAVP could not extract the WordPress archive.")

        let wordpress = unpacked.appendingPathComponent("wordpress", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let folder = try? wordpress.resourceValues(forKeys: keys)
        let settings = try? wordpress.appendingPathComponent("wp-settings.php").resourceValues(forKeys: keys)
        guard folder?.isDirectory == true, folder?.isSymbolicLink == false, settings?.isRegularFile == true else {
            throw Failure("The WordPress archive is missing required files.")
        }

        var readError: Error?
        guard let entries = files.enumerator(at: wordpress, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
            readError = error
            return false
        }) else { throw Failure("RAVP could not read the extracted WordPress files.") }
        for case let file as URL in entries {
            let resource = try file.resourceValues(forKeys: keys)
            guard resource.isSymbolicLink == false, resource.isRegularFile == true || resource.isDirectory == true else {
                throw Failure("The WordPress archive contains an unexpected file type.")
            }
        }
        if let readError { throw readError }
        return wordpress
    }

    func writeSettings(_ settings: DatabaseSettings, password: String) throws {
        let existing = (try? String(contentsOf: paths.wpConfig, encoding: .utf8)) ?? ""
        let existingKeys = existing.split(separator: "\n").filter { $0.hasPrefix("define('AUTH_") || $0.hasPrefix("define('SECURE_AUTH_") ||
            $0.hasPrefix("define('LOGGED_IN_") || $0.hasPrefix("define('NONCE_") }
        let keys = existingKeys.count == 8 ? existingKeys.map(String.init) : [
            "AUTH_KEY", "SECURE_AUTH_KEY", "LOGGED_IN_KEY", "NONCE_KEY",
            "AUTH_SALT", "SECURE_AUTH_SALT", "LOGGED_IN_SALT", "NONCE_SALT"
        ].map { "define('\($0)', '\(UUID().uuidString)\(UUID().uuidString)');" }
        let definitions = [
            ("DB_NAME", settings.name), ("DB_USER", settings.user), ("DB_PASSWORD", password),
            ("DB_HOST", "localhost:\(paths.dbSocket.path)"), ("DB_CHARSET", "utf8mb4"), ("DB_COLLATE", ""),
            ("WP_HOME", project.url.absoluteString), ("WP_SITEURL", project.url.absoluteString)
        ].map { "define('\($0.0)', \(phpString($0.1)));" }
        try writePrivate((["<?php", "$table_prefix = 'wp_';"] + definitions + keys).joined(separator: "\n") + "\n",
                         to: paths.wpConfig)
    }

    func writeAddress() throws {
        let existing = try String(contentsOf: paths.wpConfig, encoding: .utf8)
        let address = phpString(project.url.absoluteString)
        let updated = existing.components(separatedBy: "\n").map { line in
            for name in ["WP_HOME", "WP_SITEURL"] where line.hasPrefix("define('\(name)',") {
                return "define('\(name)', \(address));"
            }
            return line
        }.joined(separator: "\n")
        if updated != existing { try writePrivate(updated, to: paths.wpConfig) }
    }

    private func phpString(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}
