import Foundation
import Darwin

enum WelcomePage {
    static func create(for project: Project) throws {
        guard project.php else { return }
        let files = FileManager.default
        let indexes: Set = ["index.php", "index.html", "index.htm", "index.txt"]
        let entries = try files.contentsOfDirectory(atPath: project.folder)
        guard !entries.contains(where: { indexes.contains($0.lowercased()) }) else { return }

        let index = URL(fileURLWithPath: project.folder).appendingPathComponent("index.php")
        let fd = open(index.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if fd < 0 && errno == EEXIST { return }
        guard fd >= 0 else { throw Failure("RAVP could not create the PHP welcome page at \(index.path). Check the folder permissions.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: Data(page(name: project.name).utf8))
            try file.close()
        } catch {
            try? files.removeItem(at: index)
            throw error
        }
    }

    private static func page(name: String) -> String {
        """
        <?php
        if (!in_array(parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH), ['/', '/index.php'], true)) {
            http_response_code(404);
            exit('Not found.');
        }

        $name = htmlspecialchars(base64_decode('\(Data(name.utf8).base64EncodedString())'), ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
        $host = htmlspecialchars($_SERVER['HTTP_HOST'] ?? 'localhost', ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
        $version = PHP_VERSION;
        $sapi = PHP_SAPI;
        $welcome = <<<HTML
        <header style="box-sizing:border-box;max-width:934px;margin:24px auto;padding:18px 22px;background:#eff8f2;color:#173b29;border:1px solid #b1dbbf;border-radius:10px;font:16px/1.5 system-ui,sans-serif">
          <strong>Server created successfully</strong>
          <div>$name · $host · PHP $version ($sapi)</div>
          <div>Replace this index.php with your website when it is ready.</div>
        </header>
        HTML;

        if (function_exists('phpinfo')) {
            ob_start();
            phpinfo(INFO_GENERAL | INFO_MODULES);
            $info = ob_get_clean();
            echo preg_replace_callback('~<body[^>]*>~i', static fn($body) => $body[0] . $welcome, $info, 1);
        } else {
            echo '<!doctype html><meta charset="utf-8"><title>RAVP</title>' . $welcome;
        }
        """ + "\n"
    }
}

struct Route {
    let project: Project
    let paths: ProjectPaths
    var backend: Int?

    func site(httpsPort: Int?) -> String {
        let content: String
        if let backend {
            content = "reverse_proxy 127.0.0.1:\(backend)"
        } else {
            let socket = caddyQuote("unix/" + paths.phpSocket.path)
            let php = project.php ? """
                @htmlDirectory {
                  file {path}/index.html
                  not path */
                }
                route {
                  redir @htmlDirectory ./{http.request.orig_uri.path.file_escaped}/{orig_?query} 308
                  php_fastcgi \(socket) {
                    try_files {path} {path}/index.php {path}/index.html index.php
                    env SERVER_PORT \(project.httpsPort)
                  }
                }
                """ : "@php path_regexp php (?i)[.]php(?:/|$)\nrespond @php 404"
            content = "root * \(caddyQuote(project.folder))\n\(php)\nfile_server"
        }
        return """
            \(httpsPort.map { "https://\(project.host):\($0)" } ?? project.url.absoluteString) {
              bind 127.0.0.1
              tls internal
              @private path_regexp hidden (?i)(^|/)([.]|wp-config[.]php(?:/|$))
              respond @private 404
              \(content)
            }
            """
    }

    func redirect(httpPort: Int) -> String {
        """
        http://\(project.host):\(httpPort) {
          bind 127.0.0.1
          redir \(project.url.absoluteString){uri} 308
        }
        """
    }
}

func caddyConfiguration(_ routes: [Route], admin: String = "off", httpsPort: Int? = nil, httpPort: Int? = nil) -> String {
    let options = """
        {
          admin \(admin)
          persist_config off
          skip_install_trust
          auto_https disable_redirects
          \(httpsPort != nil ? "servers {\n  protocols h1 h2\n}" : "")
        }
        """
    let ordered = routes.sorted { $0.project.host < $1.project.host }
    let sites = ordered.map { $0.site(httpsPort: httpsPort) }
    let redirects = httpPort.map { port in ordered.map { $0.redirect(httpPort: port) } } ?? []
    return ([options] + sites + redirects).joined(separator: "\n\n") + "\n"
}

func caddyEnvironment(_ root: URL) -> [String: String] {
    ["XDG_DATA_HOME": root.appendingPathComponent("caddy-data").path,
     "XDG_CONFIG_HOME": root.appendingPathComponent("caddy-config").path]
}

func clearSocket(_ url: URL) throws {
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
        if errno == ENOENT { return }
        throw Failure("Unable to inspect the socket at \(url.path).")
    }
    guard info.st_mode & S_IFMT == S_IFSOCK else { throw Failure("The socket path is blocked at \(url.path).") }
    try FileManager.default.removeItem(at: url)
}

final class Router {
    let root: URL
    let programs: Programs
    private let authorizeStandardPorts: StandardPorts.Authorize
    private var process: Process?
    private var forwarder: Process?
    private var ports: (https: Int, http: Int?)?

    init(root: URL, programs: Programs, authorizeStandardPorts: @escaping StandardPorts.Authorize) {
        self.root = root
        self.programs = programs
        self.authorizeStandardPorts = authorizeStandardPorts
    }

    var isRunning: Bool { process?.isRunning == true && forwarder?.isRunning == true }
    private var socket: URL { root.appendingPathComponent("admin.sock") }
    private var address: String { "unix/" + socket.path }

    func apply(_ routes: [Route]) throws {
        guard !routes.isEmpty else { stop(); return }
        guard socket.path.utf8.count < 104 else { throw Failure("The router’s socket path is too long for macOS.") }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !isRunning { stop() }
        let upstream = try ports ?? choosePorts()
        let config = root.appendingPathComponent("Caddyfile")
        try writePrivate(caddyConfiguration(routes, admin: caddyQuote(address), httpsPort: upstream.https, httpPort: upstream.http), to: config)
        let caddy = programs.executable(.caddy, "bin/caddy")
        let args = ["--adapter", "caddyfile", "--config", config.path]
        let environment = caddyEnvironment(root)
        if isRunning {
            try Command.run(caddy, ["reload", "--address", address] + args, environment: environment,
                            failure: "Caddy could not update the local routes.")
            return
        }
        try clearSocket(socket)
        let log = root.appendingPathComponent("caddy.log")
        let child = try Command.launch(caddy, ["run"] + args, log: log, environment: environment)
        do {
            try Command.wait(for: child, message: "The HTTPS router did not start. See the router log at \(log.path).") {
                FileManager.default.fileExists(atPath: socket.path) && canConnect(to: upstream.https)
            }
            let relay = try StandardPorts.launch(httpsPort: upstream.https, httpPort: upstream.http,
                                                 socket: root.appendingPathComponent("ports.sock"),
                                                 log: root.appendingPathComponent("ports.log"), authorize: authorizeStandardPorts)
            forwarder = relay
            try Command.wait(for: relay, message: "The standard HTTPS listener did not start.") { canConnect(to: Routing.sharedPort) }
            process = child
            ports = upstream
        } catch {
            stop()
            Command.stop(child)
            throw error
        }
    }

    private func choosePorts() throws -> (https: Int, http: Int?) {
        let https = try ephemeralLoopbackPort()
        guard !canConnect(to: 80) else { return (https, nil) }
        var http = try ephemeralLoopbackPort()
        while http == https { http = try ephemeralLoopbackPort() }
        return (https, http)
    }

    func stop() {
        if let forwarder { Command.stop(forwarder) }
        if let process { Command.stop(process) }
        forwarder = nil
        process = nil
        ports = nil
    }
}

struct WebBackend {
    let project: Project
    let paths: ProjectPaths
    let programs: Programs
    let port: Int

    func start() throws -> Process {
        let files = FileManager.default
        let site = paths.root.appendingPathComponent("site")
        if (try? files.destinationOfSymbolicLink(atPath: site.path)) != nil { try files.removeItem(at: site) }
        try files.createSymbolicLink(atPath: site.path, withDestinationPath: project.folder)
        let runtime = project.configuration.web
        let config = paths.root.appendingPathComponent(runtime == .nginx ? "nginx.conf" : "httpd.conf")
        let log = paths.root.appendingPathComponent(runtime.rawValue + ".log")
        let args: [String]
        if runtime == .nginx {
            try writePrivate(nginx(site, log: log), to: config)
            args = ["-p", paths.root.path, "-e", log.path, "-c", config.path]
        } else {
            try writePrivate(apache(site, log: log), to: config)
            args = ["-DFOREGROUND", "-f", config.path]
        }
        let process = try Command.launch(programs.executable(runtime, "bin/\(runtime.webExecutable)"), args, log: log)
        do {
            try Command.wait(for: process, message: "\(runtime.label) did not start. Open the instance logs for details.") {
                canConnect(to: port)
            }
            return process
        } catch {
            Command.stop(process)
            throw error
        }
    }

    private func nginx(_ site: URL, log: URL) -> String {
        let etc = programs.prefix + "/etc/nginx"
        let temp = ["client_body", "proxy", "fastcgi", "uwsgi", "scgi"].map { name in
            "\(name)_temp_path \(caddyQuote(paths.root.appendingPathComponent(name + "-temp").path));"
        }
        let fallback = project.php ? "/index.php?$query_string" : "=404"
        let php = project.php ? """
            try_files $uri =404;
            include \(caddyQuote(etc + "/fastcgi_params"));
            fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
            fastcgi_param HTTPS on;
            fastcgi_param SERVER_PORT \(project.httpsPort);
            fastcgi_pass \(caddyQuote("unix:" + paths.phpSocket.path));
            """ : "return 404;"
        return """
            daemon off;
            worker_processes 1;
            pid \(caddyQuote(paths.root.appendingPathComponent("nginx.pid").path));
            lock_file \(caddyQuote(paths.root.appendingPathComponent("nginx.lock").path));
            error_log \(caddyQuote(log.path));
            events { worker_connections 128; }
            http {
              include \(caddyQuote(etc + "/mime.types"));
              access_log off;
              \(temp.joined(separator: "\n"))
              server {
                listen 127.0.0.1:\(port);
                server_name \(project.host);
                root \(caddyQuote(site.path));
                index \(project.php ? "index.php " : "")index.html;
                location ~* "(^|/)([.]|wp-config[.]php(?:/|$))" { return 404; }
                location ~* "[.]php(?:/|$)" { \(php) }
                location / { try_files $uri $uri/ \(fallback); }
              }
            }
            """
    }

    private func apache(_ site: URL, log: URL) -> String {
        let runtime = project.configuration.web
        let directory = programs.directory(runtime)
        let bundled = programs.isBundled(runtime)
        let moduleDirectory = bundled ? "\(directory)/modules" : "\(directory)/lib/httpd/modules"
        let mime = bundled ? "\(directory)/conf/mime.types" : "\(programs.prefix)/etc/httpd/mime.types"
        let modules = ["mpm_event", "unixd", "authz_core", "dir", "mime", "alias", "proxy", "proxy_fcgi"]
            .compactMap { name -> String? in
                let path = "\(moduleDirectory)/mod_\(name).so"
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                return "LoadModule \(name)_module \(caddyQuote(path))"
            }
        let php = project.php ? """
            ProxyFCGISetEnvIf "true" HTTPS "on"
            ProxyFCGISetEnvIf "true" SERVER_PORT "\(project.httpsPort)"
            <FilesMatch "(?i)[.]php$">
              SetHandler \(caddyQuote("proxy:unix:\(paths.phpSocket.path)|fcgi://localhost/"))
            </FilesMatch>
            """ : """
            RedirectMatch 404 "(?i)[.]php(?:/|$)"
            """
        return """
            ServerRoot \(caddyQuote(directory))
            DefaultRuntimeDir \(caddyQuote(paths.root.path))
            \(modules.joined(separator: "\n"))
            ServerName https://\(project.host):\(project.httpsPort)
            UseCanonicalName On
            Listen 127.0.0.1:\(port)
            PidFile \(caddyQuote(paths.root.appendingPathComponent("httpd.pid").path))
            ErrorLog \(caddyQuote(log.path))
            TypesConfig \(caddyQuote(mime))
            StartServers 1
            DocumentRoot \(caddyQuote(site.path))
            <Directory />
              Require all denied
            </Directory>
            <Directory \(caddyQuote(site.path))>
              Options FollowSymLinks
              AllowOverride None
              Require all granted
              DirectoryIndex \(project.php ? "index.php " : "")index.html
              \(project.php ? "FallbackResource /index.php" : "")
            </Directory>
            RedirectMatch 404 "(?i)(^|/)([.]|wp-config[.]php(?:/|$))"
            \(php)
            """
    }
}
