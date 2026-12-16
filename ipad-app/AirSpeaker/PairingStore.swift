import Foundation

struct PairedServer: Codable, Identifiable, Equatable {
    var id: String { ip }
    var name: String
    var ip: String
    var udpPort: UInt16
}

final class PairingStore: ObservableObject {
    @Published var pairedServers: [PairedServer] = []
    @Published var autoConnectPaired: Bool = true {
        didSet { UserDefaults.standard.set(autoConnectPaired, forKey: autoConnectKey) }
    }

    private let storageKey = "airspeaker.paired.servers.v1"
    private let autoConnectKey = "airspeaker.autoconnect.v1"

    init() {
        if UserDefaults.standard.object(forKey: autoConnectKey) != nil {
            autoConnectPaired = UserDefaults.standard.bool(forKey: autoConnectKey)
        }
        load()
    }

    func pair(name: String, ip: String, udpPort: UInt16 = 5555) {
        let item = PairedServer(name: name, ip: ip, udpPort: udpPort)
        if let idx = pairedServers.firstIndex(where: { $0.ip == ip }) {
            pairedServers[idx] = item
        } else {
            pairedServers.insert(item, at: 0)
        }
        save()
    }

    func unpair(ip: String) {
        pairedServers.removeAll { $0.ip == ip }
        save()
    }

    func isPaired(ip: String) -> Bool {
        pairedServers.contains { $0.ip == ip }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([PairedServer].self, from: data) else {
            return
        }
        pairedServers = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(pairedServers) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
