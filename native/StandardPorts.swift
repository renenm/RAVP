import Foundation
import Darwin

enum StandardPorts {
    typealias Authorize = (URL, Bool) throws -> Void

    static func authorize(_ socket: URL, http: Bool) throws {
        try Administrator.run("/usr/bin/ruby", arguments(socket, http: http),
                              failure: "macOS did not grant access to HTTPS port 443. Check whether another local server is using it.")
    }

    static func arguments(_ socket: URL, http: Bool) -> [String] {
        ["-e", bind, "--", socket.path, String(getuid()), http ? "1" : "0"]
    }

    static func launch(_ caddy: String, _ arguments: [String], socket: URL, log: URL, environment: [String: String],
                       http: Bool, authorize: Authorize) throws -> Process {
        try clearSocket(socket)
        let process = try Command.launch("/usr/bin/ruby", ["-e", receive, "--", socket.path, http ? "1" : "0", caddy] + arguments,
                                         log: log, environment: environment)
        do {
            try Command.wait(for: process, message: "Could not prepare the standard HTTPS listener.") {
                FileManager.default.fileExists(atPath: socket.path)
            }
            try authorize(socket, http)
            return process
        } catch {
            Command.stop(process)
            try? clearSocket(socket)
            throw error
        }
    }

    // The privileged interpreter only binds loopback sockets and passes their descriptors to this user.
    static let bind = #"""
        require 'socket'
        path, owner, http = ARGV
        UNIXSocket.open(path) do |receiver|
          abort 'Unexpected RAVP process owner' unless receiver.getpeereid.first == Integer(owner)
          TCPServer.open('127.0.0.1', 443) do |https|
            if http == '1'
              TCPServer.open('127.0.0.1', 80) do |redirect|
                receiver.send_io(https)
                receiver.send_io(redirect)
              end
            else
              receiver.send_io(https)
            end
          end
        end
        """#

    // This process starts as the app user. Exec preserves its PID and passes the listeners to Caddy.
    private static let receive = #"""
        require 'socket'
        path, http, *command = ARGV
        sockets = {}
        begin
          UNIXServer.open(path) do |server|
            abort 'Timed out waiting for macOS authorization' unless IO.select([server], nil, nil, 125)
            sender = server.accept
            begin
              abort 'Unexpected listener sender' unless [0, Process.uid].include?(sender.getpeereid.first)
              sockets[3] = sender.recv_io
              sockets[4] = sender.recv_io if http == '1'
            ensure
              sender.close
            end
          end
        ensure
          File.unlink(path) if File.socket?(path)
        end
        exec(*command, sockets)
        """#
}
