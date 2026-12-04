import Foundation

struct PackageVersion: Codable, Comparable {
    let release: String
    let revision: Int

    init?(_ value: String, revision: Int = 0) {
        guard value.range(of: #"\A[0-9]+(?:\.[0-9]+)+(?:_[0-9]+)?\z"#, options: .regularExpression) != nil else { return nil }
        let parts = value.split(separator: "_")
        release = String(parts[0])
        self.revision = parts.count == 2 ? Int(parts[1]) ?? 0 : revision
    }

    static func < (lhs: PackageVersion, rhs: PackageVersion) -> Bool {
        let order = lhs.release.compare(rhs.release, options: .numeric)
        return order == .orderedSame ? lhs.revision < rhs.revision : order == .orderedAscending
    }
}

struct HomebrewCatalog: Codable {
    struct Package: Codable {
        let formula: Runtime
        let version: PackageVersion
        let retired: Bool
    }

    private struct Formula: Decodable {
        struct Versions: Decodable { let stable: String? }
        let name: String
        let tap: String?
        let aliases: [String]
        let versions: Versions
        let revision: Int
        let deprecated: Bool
        let disabled: Bool
    }

    let checkedAt: Date
    let packages: [Package]

    static func parse(_ data: Data) throws -> HomebrewCatalog {
        let formulas = try JSONDecoder().decode([Formula].self, from: data)
        var packages = [Runtime: Package]()
        var aliases = [Package]()
        for item in formulas where item.tap == "homebrew/core" {
            guard let formula = Runtime(rawValue: item.name), formula.isFormula,
                  let stable = item.versions.stable, let version = PackageVersion(stable, revision: item.revision) else { continue }
            let retired = item.deprecated || item.disabled
            packages[formula] = Package(formula: formula, version: version, retired: retired)
            // Homebrew uses a series alias for the primary formula until the next series takes its place.
            for name in item.aliases {
                guard let alias = Runtime(rawValue: name), alias.family == formula.family,
                      let series = alias.series, series == Runtime.releaseSeries(version.release) else { continue }
                aliases.append(Package(formula: alias, version: version, retired: retired))
            }
        }
        for alias in aliases where packages[alias.formula] == nil { packages[alias.formula] = alias }
        guard !packages.isEmpty else { throw Failure("Homebrew returned an empty component catalog.") }
        return HomebrewCatalog(checkedAt: Date(), packages: packages.values.sorted { $0.formula.rawValue < $1.formula.rawValue })
    }

    static func fetch(working: URL) throws -> HomebrewCatalog {
        let file = working.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Command.run("/usr/bin/curl", ["--disable", "--fail", "--silent", "--show-error", "--compressed", "--proto", "=https",
                                         "--connect-timeout", "8", "--max-time", "30", "--max-filesize", "100000000",
                                         "--output", file.path, "https://formulae.brew.sh/api/formula.json"], timeout: 35,
                        failure: "RAVP could not refresh the Homebrew catalog. Check the connection and try again.")
        do { return try parse(Data(contentsOf: file)) }
        catch { throw Failure("RAVP could not read the component catalog from Homebrew.") }
    }
}

struct RuntimeOption: Encodable {
    struct Change: Encodable {
        enum Action: String, Encodable { case install, update, switchSource }
        let action: Action
        let formula: Runtime
        let target: PackageVersion
        let reason: String?
        let needsHomebrewWrite: Bool
    }

    let id: String
    let name: String
    let kind: RuntimeKind
    let version: String?
    let installed: Bool
    let bundled: Bool
    let formula: Runtime?
    let latest: String?
    let retired: Bool
    let change: Change?

    init(_ runtime: Runtime, programs: Programs, packages: [Runtime: HomebrewCatalog.Package], active: Set<Runtime>) {
        id = runtime.rawValue
        name = runtime.label
        kind = runtime.kind
        installed = programs.has(runtime)
        version = installed ? programs.version(runtime) : nil
        let source = programs.homebrewFormula(for: runtime)
        bundled = source == nil
        formula = source ?? programs.replacement(for: runtime)
        let package = formula.flatMap { packages[$0] }
        latest = package?.version.release
        retired = package?.retired == true || (source != nil && package == nil && !packages.isEmpty)
        guard let formula else { change = nil; return }
        let isActive = active.contains(runtime) || active.contains { programs.homebrewFormula(for: $0) == formula }
        let stopMessage = isActive ? "Stop the instances using this component first." : nil
        let brewVersion = programs.hasHomebrewFormula(formula) ? programs.homebrewVersion(formula) : nil

        if bundled {
            let available = package.flatMap { $0.retired ? nil : $0.version }
            guard let current = programs.version(runtime).flatMap({ PackageVersion($0) }),
                  let target = [brewVersion, available].compactMap({ $0 }).max(), target >= current else {
                change = nil
                return
            }
            change = Change(action: .switchSource, formula: formula, target: target, reason: stopMessage, needsHomebrewWrite: brewVersion != target)
        } else if let package, !package.retired, !installed || brewVersion.map({ $0 < package.version }) == true {
            let otherSeries = runtime.kind == .database && brewVersion.map {
                Runtime.releaseSeries($0.release) != Runtime.releaseSeries(package.version.release)
            } == true
            let reason = otherSeries ? "This update changes the database series. Use a separate instance for that series and migrate its data." : stopMessage
            change = Change(action: installed ? .update : .install, formula: formula, target: package.version, reason: reason, needsHomebrewWrite: true)
        } else {
            change = nil
        }
    }
}
