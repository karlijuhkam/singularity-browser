import Foundation

/// A small local site that keeps a page busy, for the tests that check a favorite's page keeps
/// running while no window shows it. Run with the system Python (as the other fixture servers
/// are), bound to 127.0.0.1 only; it ends with the test process, or at `stop()`.
/// - `/ticker`: a page whose script pushes `Date.now()` into `window.ticks` once a second
///   (`setInterval`) and opens a WebSocket to `/ws`, pushing `Date.now()` into `window.messages`
///   for every message it gets.
/// - `/ws`: answers the WebSocket upgrade by hand (no library), then sends one small text frame
///   ("m") a second until the socket closes.
struct SocketFixtureServer {
    let process: Process
    let port: Int

    func url(_ path: String, host: String = "127.0.0.1") -> URL {
        URL(string: "http://\(host):\(port)\(path)")!
    }

    static func start() throws -> SocketFixtureServer {
        let script = ##"""
        import http.server, os, threading, time, base64, hashlib
        PARENT = os.getppid()
        def watch():
            while os.getppid() == PARENT: time.sleep(0.2)
            os._exit(0)
        threading.Thread(target=watch, daemon=True).start()
        PAGE = b"""<!doctype html><title>Ticker</title><p>ticker</p><script>
        window.ticks = []; window.messages = []; window.socketState = "opening";
        setInterval(function () { window.ticks.push(Date.now()); }, 1000);
        var socket = new WebSocket("ws://" + location.host + "/ws");
        socket.onopen = function () { window.socketState = "open"; };
        socket.onclose = function () { window.socketState = "closed"; };
        socket.onerror = function () { window.socketState = "error"; };
        socket.onmessage = function () { window.messages.push(Date.now()); };
        </script>"""
        class H(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"
            def do_GET(self):
                if self.path == "/ticker":
                    self.send_response(200)
                    self.send_header("Content-Type", "text/html; charset=utf-8")
                    self.send_header("Content-Length", str(len(PAGE)))
                    self.end_headers()
                    self.wfile.write(PAGE)
                elif self.path == "/ws":
                    key = self.headers.get("Sec-WebSocket-Key", "")
                    accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
                    self.send_response(101)
                    self.send_header("Upgrade", "websocket")
                    self.send_header("Connection", "Upgrade")
                    self.send_header("Sec-WebSocket-Accept", accept)
                    self.end_headers()
                    self.wfile.flush()
                    try:
                        while True:
                            self.wfile.write(bytes([0x81, 1]) + b"m")
                            self.wfile.flush()
                            time.sleep(1)
                    except Exception:
                        pass
                    self.close_connection = True
                else:
                    data = b"not found"
                    self.send_response(404)
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
            def log_message(self, *a): pass
        s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        s.daemon_threads = True
        print(s.server_address[1], flush=True)
        s.serve_forever()
        """##
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script]
        let line = try startFixtureServer(process)
        guard let port = Int(line.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            process.terminate()
            throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "the socket fixture server didn't start"])
        }
        return SocketFixtureServer(process: process, port: port)
    }

    func stop() { process.terminate() }
}
