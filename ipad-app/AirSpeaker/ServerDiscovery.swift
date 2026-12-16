import Foundation
import Darwin

struct DiscoveredServer: Identifiable, Hashable {
    var id: String { ip }
    let name: String
    let ip: String
    let udpPort: UInt16
    var lastSeen: Date
}

private struct DiscoveryBeacon: Decodable {
    let magic: String
    let name: String
    let ip: String
    let udpPort: UInt16
}

/// Listens on UDP port 5556 for LAN discovery beacons broadcast by WinAirAudio.
final class ServerDiscovery: ObservableObject {
    @Published var servers: [DiscoveredServer] = []

    private var socketFD: Int32 = -1
    private var running = false
    private let queue = DispatchQueue(label: "airspeaker.discovery", qos: .utility)

    func start() {
        guard !running else { return }
        running = true

        queue.async { [weak self] in
            self?.listenLoop()
        }
    }

    func stop() {
        running = false
        if socketFD >= 0 {
            close(socketFD)
            socketFD = -1
        }
    }

    deinit {
        stop()
    }

    private func listenLoop() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        socketFD = fd

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(5556).bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        guard bindResult == 0 else {
            close(fd)
            socketFD = -1
            return
        }

        var buffer = [UInt8](repeating: 0, count: 1024)
        let decoder = JSONDecoder()

        while running {
            let bytesRead = recv(fd, &buffer, buffer.count, 0)
            if bytesRead > 0 {
                let data = Data(buffer[0..<bytesRead])
                if let beacon = try? decoder.decode(DiscoveryBeacon.self, from: data),
                   beacon.magic == "WAA_DISCOVER" {
                    let item = DiscoveredServer(
                        name: beacon.name,
                        ip: beacon.ip,
                        udpPort: beacon.udpPort,
                        lastSeen: Date()
                    )
                    DispatchQueue.main.async {
                        if let idx = self.servers.firstIndex(where: { $0.ip == item.ip }) {
                            self.servers[idx] = item
                        } else {
                            self.servers.append(item)
                        }
                    }
                }
            }

            // Prune stale servers older than 6 seconds
            let cutoff = Date().addingTimeInterval(-6)
            DispatchQueue.main.async {
                self.servers.removeAll { $0.lastSeen < cutoff }
            }
        }
    }
}
