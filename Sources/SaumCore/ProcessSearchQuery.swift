import Foundation

struct ProcessSearchQuery {
    private let text: String
    private let pid: Int32?

    init(_ text: String) {
        self.text = text
        pid = text.lowercased().hasPrefix("pid:") ? Int32(text.dropFirst(4)) : nil
    }

    func matches(_ entry: ProcessEntry) -> Bool {
        if let pid { return entry.pid == pid }
        if entry.name.localizedCaseInsensitiveContains(text) { return true }
        if let app = entry.appGroupName, app.localizedCaseInsensitiveContains(text) { return true }
        if let context = entry.contextDetail, context.localizedCaseInsensitiveContains(text) { return true }
        if entry.commandLine.localizedCaseInsensitiveContains(text) { return true }
        return String(entry.pid).contains(text)
    }

    func matchingPIDs(in entries: [ProcessEntry]) -> Set<Int32> {
        Set(entries.lazy.filter(matches).map(\.pid))
    }
}
