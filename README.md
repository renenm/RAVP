# RAVP

RAVP runs local PHP and WordPress sites on Apple Silicon Macs with macOS 14 or later. Each server instance has its own folder, HTTPS address and database.

## Install and start an instance

1. Open the DMG and drag **RAVP** into **Applications**.
2. Open RAVP and click **Choose Folder…**. RAVP suggests a name and a local address such as `https://my-site.test`.
3. Click **Add & Start**. Apache, PHP 8.4 and MariaDB 11.8 are included. macOS may ask for permission to register the local hostname and open HTTPS port 443.
4. Click **Open in Browser**. The first time, choose **Trust & Open** and approve the local HTTPS certificate in macOS.

When a PHP site has no index file, RAVP creates `index.php` with a welcome message, the instance address and PHP diagnostics. A folder with an existing index file serves that file. WordPress supplies its own index.

To set up WordPress, choose an empty folder and select **Install WordPress**. RAVP downloads WordPress from WordPress.org and configures the connection to the instance’s database.

## Manual updates

Quit RAVP, open the new DMG and drag the new RAVP into **Applications**. Choose **Replace**, then reopen the app. The instance catalog, database files and local HTTPS certificates are stored in `~/Library/Application Support/RAVP`. Database passwords stay in macOS Keychain, appearance stays in macOS preferences, and your served files stay in the folders you selected. A build signed with a different identity can trigger a new Keychain access prompt.

## Instance settings

Select an instance in the sidebar. Its menu opens **Instance Settings**, the logs and the archive action. Archived instances keep their files and database and can be restored from **Archive**.

The **Advanced** section shows **Standard HTTPS (443)** or lets you set a custom port. Standard HTTPS shares port 443 across instances and redirects HTTP on port 80 when available. RAVP registers managed hostnames with macOS automatically and preserves manual entries. Caddy handles local HTTPS in the background and forwards requests to the chosen web server. The PHP version shown in the app is the version that executes PHP requests.

Open **RAVP → Settings…** (`⌘,`) to choose **System**, **Light** or **Dark**.

## Component updates

Open **Settings → Components → Check for Updates** to load the official Homebrew Core catalog. Each row shows the installed version and its source. Open **Other Versions** under a component group to install a maintained series, then select the installed version in **Instance Settings**. RAVP prefers a versioned formula when Homebrew provides one.

Use **Update** to update one installed Homebrew component. **Use Homebrew** switches a bundled component to a compatible Homebrew package so it can also receive updates between app releases. Stop the instances using the component first. Caddy supplies HTTPS to every instance, so switching or updating it requires stopping all running instances. You can also install and update Homebrew formulae from the Terminal with the account that owns Homebrew.

RAVP accepts database updates within the current release series. To use a different MariaDB or MySQL series, create a separate instance and migrate the data. RAVP checks the installed database version against the version recorded for its data directory before starting the database.

Installing or updating a package requires write access to Homebrew and its lock directory. A read-only installation can still supply packages already present on disk. RAVP reports which account owns the blocked directory and logs Homebrew output for installation and update attempts.

## Database connection

| Setting | Default |
| --- | --- |
| Engine | Included MariaDB 11.8, with a separate process and data directory for each instance |
| Database | `app` |
| Username | `root` |
| Password | `root` |
| Connection | The instance’s Unix socket shown under **Database** |

Bundled PHP uses the instance’s database socket for local connections. Use **Edit Credentials…** to change the database name, user or password. A new database name copies the data and keeps the original schema as a backup. RAVP updates the connection for WordPress installed through the app. Update your connection settings in other apps after changing credentials.

## Build and verification

Install Node.js 24 and Apple’s Command Line Tools, then run `npm ci`. Building the app the first time downloads checksum-pinned sources and compiles the relocatable server components for macOS 14. Subsequent builds reuse the component archives in `build/`.

| Command | Result |
| --- | --- |
| `npm run dev` | Frontend preview in a browser |
| `npm run app` | Native app with included components in `build/RAVP.app` |
| `npm test` | Instance lifecycle, hosts file, SQLite, WordPress and installation feedback checks |
| `npm test -- --bundled` | Packaged Apache, PHP, MariaDB and HTTPS with a relocated bundle and persistent database |
| `npm test -- --mariadb --mysql --web` | Optional Homebrew database and shared HTTPS checks |
| `npm run release:local` | Drag-and-drop DMG, ZIP, component sources and SHA-256 checksums in `release/` |
| `npm run release:local -- --zip-only` | ZIP, component sources and SHA-256 checksums |

RAVP uses React in WKWebView with a Swift service manager. Apache, PHP and MariaDB are built using pinned [Nexus binaries build recipes](https://github.com/NexusLocal/binaries) with a macOS 14 deployment target. The build downloads [Caddy’s arm64 release](https://github.com/caddyserver/caddy/releases). Component licenses and source manifests are included in the bundle. Release artifacts include the Apache, PHP and MariaDB sources used in the build.

[CI](https://github.com/renenm/RAVP/actions/workflows/ci.yml) tests and packages the app on Apple Silicon. A matching `v<version>` tag triggers the [release workflow](https://github.com/renenm/RAVP/actions/workflows/release.yml), which prepares a draft release. Set the repository’s Apple signing and notary secrets to produce Developer ID signed and notarized packages. For local notarization, use `RAVP_SIGN_IDENTITY` with an `APPLE_NOTARY_PROFILE` configured in your Keychain.

RAVP source is available under the [MIT License](LICENSE).
