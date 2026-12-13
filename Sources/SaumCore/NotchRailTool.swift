public enum NotchRailTool: String, Codable, CaseIterable, Sendable {
    case mirror, screenshot, shelf, keepAwake, timer, cleaning

    public static let defaults: [Self] = [.screenshot, .shelf, .timer]

    public static func normalized(_ tools: [Self]) -> [Self] {
        var result: [Self] = []
        for tool in tools where !result.contains(tool) {
            result.append(tool)
            if result.count == 4 { break }
        }
        for tool in defaults where result.count < 3 && !result.contains(tool) {
            result.append(tool)
        }
        return result
    }
}
