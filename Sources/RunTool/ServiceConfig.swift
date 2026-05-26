import Foundation

struct ServiceConfig: Codable, Identifiable {
    let id: String
    var name: String
    var command: String
    var cwd: String
    var group: String?
    var logFile: String?
    var stopCommand: String?
    var startOnLaunch: Bool
    var startDelay: Int

    init(id: String = UUID().uuidString, name: String, command: String, cwd: String,
         group: String? = nil, logFile: String? = nil, stopCommand: String? = nil,
         startOnLaunch: Bool = false, startDelay: Int = 0) {
        self.id = id
        self.name = name
        self.command = command
        self.cwd = cwd
        self.group = group?.isEmpty == false ? group : nil
        self.logFile = logFile?.isEmpty == false ? logFile : nil
        self.stopCommand = stopCommand?.isEmpty == false ? stopCommand : nil
        self.startOnLaunch = startOnLaunch
        self.startDelay = max(0, startDelay)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id            = try c.decode(String.self, forKey: .id)
        name          = try c.decode(String.self, forKey: .name)
        command       = try c.decode(String.self, forKey: .command)
        cwd           = try c.decode(String.self, forKey: .cwd)
        group         = try c.decodeIfPresent(String.self, forKey: .group)
        logFile       = try c.decodeIfPresent(String.self, forKey: .logFile)
        stopCommand   = try c.decodeIfPresent(String.self, forKey: .stopCommand)
        startOnLaunch = (try? c.decode(Bool.self, forKey: .startOnLaunch)) ?? false
        startDelay    = max(0, (try? c.decode(Int.self, forKey: .startDelay)) ?? 0)
    }
}
