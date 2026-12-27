import Foundation

@MainActor
enum UIBenchMode: String, Codable, Sendable {
    case background
    case interactive

    enum ParseError: LocalizedError {
        case duplicate
        case unknown(String)

        var errorDescription: String? {
            switch self {
            case .duplicate:
                return "--ui-bench-mode= may be specified only once"
            case .unknown(let value):
                return "Unknown --ui-bench-mode=\(value). Expected background or interactive"
            }
        }
    }

    static func parse(arguments: [String]) throws -> UIBenchMode {
        let values = arguments.compactMap { argument -> String? in
            guard argument.hasPrefix("--ui-bench-mode=") else { return nil }
            return String(argument.dropFirst("--ui-bench-mode=".count))
        }
        guard values.count <= 1 else { throw ParseError.duplicate }
        guard let value = values.first else { return .background }
        guard let mode = UIBenchMode(rawValue: value) else { throw ParseError.unknown(value) }
        return mode
    }
}
