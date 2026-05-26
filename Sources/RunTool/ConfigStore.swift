import Foundation

class ConfigStore {
    static let shared = ConfigStore()

    private let configURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".run-tool.json")
    }()

    func load() -> [ServiceConfig] {
        guard let data = try? Data(contentsOf: configURL),
              let configs = try? JSONDecoder().decode([ServiceConfig].self, from: data)
        else { return [] }
        return configs
    }

    func save(_ configs: [ServiceConfig]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        guard let data = try? encoder.encode(configs) else { return }
        try? data.write(to: configURL, options: .atomic)
    }
}
