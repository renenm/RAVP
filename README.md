```text
  ____       _    __     __  ____
 |  _ \     / \   \ \   / / |  _ \
 | |_) |   / _ \   \ \ / /  | |_) |
 |  _ <   / ___ \   \ V /   |  __/
 |_| \_\ /_/   \_\   \_/    |_|
```

# RAVP

**A modern and elegant PHP development environment, built exclusively for Apple Silicon.**

Manage local PHP and WordPress sites from one macOS window. Each project has its own document root, HTTPS listener and its own MariaDB server.

**Early development** · macOS 14+ · Apple M-series · arm64

## Quick start

1. Install [Homebrew](https://brew.sh) for Apple Silicon. To build RAVP, install Node.js 24 and Apple’s Command Line Tools.
2. Run `npm ci` and `npm run app`, then open `build/RAVP.app`.
3. Install Caddy and MariaDB in **Runtimes**. Install PHP-FPM to run PHP or WordPress.
4. Create a project, select its document root, then click **Start project**.
5. Click **Trust local certificate**, approve the macOS prompt if shown, and click **Open site**.

For WordPress, choose an empty folder. RAVP downloads the latest release from [WordPress.org](https://wordpress.org/download/) and fills in the database settings so you can complete WordPress setup in the browser.

## One database per project

| Setting | Default |
| --- | --- |
| Engine | MariaDB, with a separate server process and persistent data directory |
| Database name | `app` |
| Login | `root` |
| Password | `root` |
| Connection | The project’s private Unix socket, shown in **Database** |

These credentials are defaults for local development. The login has privileges on its project’s schema. MariaDB is socket-only. In **Database → Edit settings**, you can replace the schema name, login and password. A different schema name copies the data and retains the original schema as a backup. RAVP updates the connection for WordPress sites created through the app. For projects you brought into RAVP, update their connection settings after changing database credentials.

## Build and verification

| Command | Result |
| --- | --- |
| `npm run dev` | Frontend preview in a browser |
| `npm run app` | Native arm64 app in `build/RAVP.app` |
| `npm test` | Project validation, SQLite and offline WordPress installation tests |
| `npm test -- --mariadb` | Real two-instance integration tests with Homebrew MariaDB |
| `npm run release:local` | DMG, ZIP and SHA-256 checksums in `release/` |
| `npm run release:local -- --zip-only` | ZIP and SHA-256 checksum |

RAVP embeds the React interface in WKWebView. The packaged app runs without a Node server or container. Swift manages native Homebrew runtimes, the SQLite project catalog and Keychain entries.

[CI](https://github.com/renenm/RAVP/actions/workflows/ci.yml) builds on a standard Apple Silicon runner and uploads a temporary artifact. A matching `v<version>` tag triggers the [release workflow](https://github.com/renenm/RAVP/actions/workflows/release.yml), which prepares a draft release. Ad hoc packages are identified as such. Set the repository’s Apple signing and notary secrets to produce Developer ID signed and notarized packages. For local notarization, use `RAVP_SIGN_IDENTITY` with an `APPLE_NOTARY_PROFILE` configured in your Keychain.

## Current scope

Caddy serves each project directly. HTTPS starts at port 8443, and `.localhost` is the suggested hostname suffix. Custom `.test` names need a local hosts entry. The current runtime provider uses the installed Homebrew versions of Caddy, PHP and MariaDB. Apache, Nginx, MySQL, selectable runtime versions, centralized routing and automated hosts management are planned.

RAVP is for local development. Sites and application-backed services stay on loopback or use private Unix sockets. Generated certificates, Keychain credentials, database data, user projects and build output belong outside the public source tree. Homebrew supplies separately licensed runtimes.

The project source is available under the [MIT License](LICENSE).
