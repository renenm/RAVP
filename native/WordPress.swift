import Foundation

struct WordPress {
    let project: Project
    let paths: ProjectPaths

    func install(settings: DatabaseSettings, password: String) throws {
        let files = FileManager.default
        let destination = URL(fileURLWithPath: project.folder)
        guard try files.contentsOfDirectory(atPath: destination.path).allSatisfy({ $0 == ".DS_Store" }) else {
            throw Failure("Choose an empty document root for WordPress.")
        }
        let working = paths.root.appendingPathComponent("wordpress-download")
        try files.createDirectory(at: working, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: working) }
        let archive = working.appendingPathComponent("latest.tar.gz")
        let source = working.appendingPathComponent("source")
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
        let extracted = working.appendingPathComponent("wordpress")
        guard files.fileExists(atPath: extracted.appendingPathComponent("wp-settings.php").path),
              let entries = files.enumerator(at: extracted, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]) else {
            throw Failure("The WordPress archive is missing required files.")
        }
        for case let file as URL in entries {
            let resource = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            guard resource.isSymbolicLink == false, resource.isRegularFile == true || resource.isDirectory == true else {
                throw Failure("The WordPress archive contains an unexpected file type.")
            }
        }

        try writeSettings(settings, password: password)
        let config = """
            <?php
            require \(phpString(paths.wpConfig.path));
            if (!defined('ABSPATH')) define('ABSPATH', __DIR__ . '/');
            require ABSPATH . 'wp-settings.php';
            """
        try writePrivate(config, to: extracted.appendingPathComponent("wp-config.php"))
        var installed: [URL] = []
        do {
            for item in try files.contentsOfDirectory(at: extracted, includingPropertiesForKeys: nil) {
                let target = destination.appendingPathComponent(item.lastPathComponent)
                try files.moveItem(at: item, to: target)
                installed.append(target)
            }
        } catch {
            for target in installed.reversed() { try? files.removeItem(at: target) }
            throw error
        }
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

    private func phpString(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}
