```text
  ____       _    __     __  ____
 |  _ \     / \   \ \   / / |  _ \
 | |_) |   / _ \   \ \ / /  | |_) |
 |  _ <   / ___ \   \ V /   |  __/
 |_| \_\ /_/   \_\   \_/    |_|
```

# RAVP

**A modern and elegant PHP development environment, built exclusively for Apple Silicon.**

Manage local PHP and WordPress sites from one macOS window. Each project has its own document root, local HTTPS address and isolated MariaDB or MySQL server.

**Early development** · macOS 14+ · Apple M-series · arm64

## Quick start

1. Install [Homebrew](https://brew.sh) for Apple Silicon. To build RAVP, install Node.js 24 and Apple’s Command Line Tools.
2. Run `npm ci` and `npm run app`, then open `build/RAVP.app`.
3. Install Caddy and your preferred database in **Runtimes**. Install Apache or Nginx to use it as the web server and choose a PHP-FPM version for PHP or WordPress.
4. Create a project, select its document root and runtimes, then click **Start project**.
5. Click **Trust local certificate**, approve the macOS prompt if shown, and click **Open site**.

For WordPress, choose an empty folder. RAVP downloads the latest release from [WordPress.org](https://wordpress.org/download/) and fills in the database settings so you can complete WordPress setup in the browser.

## One database per project

| Setting | Default |
| --- | --- |
| Engine | MariaDB by default, with a separate server process and persistent data directory |
| Database name | `app` |
| Login | `root` |
| Password | `root` |
| Connection | The project’s private Unix socket, shown in **Database** |

These credentials are defaults for local development. The login has privileges on its project’s schema. Both database engines use private Unix sockets. Each project uses the database engine and Homebrew version selected at creation. In **Database → Edit settings**, you can replace the schema name, login and password. A different schema name copies the data and retains the original schema as a backup. RAVP updates the connection for WordPress sites created through the app. For projects you brought into RAVP, update their connection settings after changing database credentials.

## Projects and local addresses

New projects open at addresses like `https://my-site.local`. The shared listener uses standard HTTPS on loopback. On the first project start, macOS asks for permission to open the standard ports. When the HTTP port is available, a bare hostname redirects to HTTPS. Choose **Custom port** for an address such as `https://my-site.local:52852`. Existing custom ports are kept. Caddy handles HTTPS and forwards Apache and Nginx traffic to local backend listeners. One trusted RAVP certificate authority covers the routed projects.

Use the suggested `.local` hostname or enter your own domain, such as `my-site.tld`. **Manage this hostname in macOS** maps the name to loopback after you create, edit, archive or restore the project. macOS requests administrator approval when the hosts file needs to change. **Sync local hosts** retries synchronization and preserves manual entries. `.localhost` works with the browser’s built-in loopback resolution.

**Edit project** changes its name, address, web server and PHP runtime. The document root is editable for existing and static sites. **Archive project** stops a project and frees its address while retaining its files, database and credentials. Use **Archive** to edit or restore archived projects.

## Build and verification

| Command | Result |
| --- | --- |
| `npm run dev` | Frontend preview in a browser |
| `npm run app` | Native arm64 app in `build/RAVP.app` |
| `npm test` | Project lifecycle, hosts file, SQLite and offline WordPress tests |
| `npm test -- --mariadb` | Two isolated Homebrew MariaDB instances with credential changes and rollback |
| `npm test -- --mysql` | The same database integration checks with Homebrew `mysql@8.4` |
| `npm test -- --web` | Shared HTTPS and PHP through Caddy, Apache and Nginx |
| `npm run release:local` | DMG, ZIP and SHA-256 checksums in `release/` |
| `npm run release:local -- --zip-only` | ZIP and SHA-256 checksum |

RAVP embeds the React interface in WKWebView. The packaged app runs without a Node server or container. Swift manages native Homebrew runtimes, the SQLite project catalog and Keychain entries.

[CI](https://github.com/renenm/RAVP/actions/workflows/ci.yml) builds on a standard Apple Silicon runner and uploads a temporary artifact. A matching `v<version>` tag triggers the [release workflow](https://github.com/renenm/RAVP/actions/workflows/release.yml), which prepares a draft release. Ad hoc packages are identified as such. Set the repository’s Apple signing and notary secrets to produce Developer ID signed and notarized packages. For local notarization, use `RAVP_SIGN_IDENTITY` with an `APPLE_NOTARY_PROFILE` configured in your Keychain.

## Runtime provider

RAVP uses the Homebrew installations of Caddy, Apache and Nginx. The runtime chooser includes the default Homebrew PHP, MariaDB and MySQL formulae and their supported versioned formulae. Database formulae are installed without globally linking their commands or initializing a shared database directory.

RAVP is for local development. Sites and application-backed services stay on loopback or use private Unix sockets. Generated certificates, Keychain credentials, database data, user projects and build output belong outside the public source tree. Homebrew supplies separately licensed runtimes.

The project source is available under the [MIT License](LICENSE).
