import Foundation
import Darwin

enum StandardPorts {
    typealias Authorize = (URL, Int, Int?, URL) throws -> Void

    static func authorize(_ socket: URL, httpsPort: Int, httpPort: Int?, log: URL) throws {
        try Administrator.run("/usr/bin/ruby", arguments(socket, httpsPort: httpsPort, httpPort: httpPort, log: log),
                              failure: "macOS did not grant access to HTTPS port 443. Check whether another local server is using it.")
    }

    static func arguments(_ socket: URL, httpsPort: Int, httpPort: Int?, log: URL) -> [String] {
        ["-e", bind, "--", socket.path, String(getuid()), String(getgid()), log.path, String(httpsPort)] +
            (httpPort.map { [String($0)] } ?? [])
    }

    static func launch(httpsPort: Int, httpPort: Int?, socket: URL, log: URL, authorize: Authorize) throws -> Process {
        try clearSocket(socket)
        let process = try Command.launch("/usr/bin/ruby", ["-e", holdLease, "--", socket.path], log: log)
        do {
            try Command.wait(for: process, message: "Could not prepare the standard HTTPS listener.") {
                FileManager.default.fileExists(atPath: socket.path)
            }
            try authorize(socket, httpsPort, httpPort, log)
            return process
        } catch {
            Command.stop(process)
            try? clearSocket(socket)
            throw error
        }
    }

    // The relay keeps this connection open. Closing it releases both public ports, including after an app crash.
    private static let holdLease = #"""
        require 'socket'
        path = ARGV.fetch(0)
        parent = Process.ppid
        begin
          UNIXServer.open(path) do |server|
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 125
            until IO.select([server], nil, nil, 1)
              exit if Process.ppid != parent || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            end
            relay = server.accept
            begin
              abort 'Unexpected listener owner' unless relay.getpeereid.first == Process.uid
              File.unlink(path)
              relay.write('1')
              until IO.select([relay], nil, nil, 1)
                exit if Process.ppid != parent
              end
            ensure
              relay.close
            end
          end
        ensure
          File.unlink(path) if File.socket?(path)
        end
        """#

    // Bind only loopback as administrator, then discard privileges before opening user files or accepting requests.
    static let bind = #"""
        require 'socket'
        path, owner, group, log, https, http = ARGV
        uid, gid = Integer(owner), Integer(group)
        abort 'Invalid RAVP process owner' if uid <= 0 || gid <= 0
        destinations = { TCPServer.new('127.0.0.1', 443) => Integer(https) }
        destinations[TCPServer.new('127.0.0.1', 80)] = Integer(http) if http
        if Process.euid == 0
          Process.groups = []
          Process::GID.change_privilege(gid)
          Process::UID.change_privilege(uid)
        end
        abort 'Could not drop listener privileges' unless [Process.uid, Process.euid] == [uid, uid] && [Process.gid, Process.egid] == [gid, gid]
        lease = UNIXSocket.new(path)
        abort 'Unexpected RAVP process owner' unless lease.getpeereid.first == uid && lease.read(1) == '1'

        def copy(source, destination)
          loop do
            destination.write(source.readpartial(16384))
          end
        rescue IOError, SystemCallError
        ensure
          begin
            destination.shutdown(Socket::SHUT_WR)
          rescue IOError, SystemCallError
          end
        end

        fork do
          Process.setsid
          STDIN.reopen('/dev/null')
          STDOUT.reopen('/dev/null', 'w')
          STDERR.reopen(log, 'a')
          listeners = destinations.keys + [lease]
          workers = ThreadGroup.new
          loop do
            ready = IO.select(listeners).first
            break if ready.include?(lease)
            ready.each do |listener|
              client = listener.accept_nonblock(exception: false)
              next if client == :wait_readable
              if workers.list.length >= 128
                client.close
                next
              end
              workers.add(Thread.new(client, destinations.fetch(listener)) do |stream, port|
                begin
                  Socket.tcp('127.0.0.1', port, connect_timeout: 3) do |upstream|
                    upload = Thread.new { copy(stream, upstream) }
                    copy(upstream, stream)
                    upload.join
                  end
                rescue IOError, SystemCallError
                ensure
                  stream.close
                end
              end)
            end
          end
        end
        """#
}
