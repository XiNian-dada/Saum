import Foundation

public enum SessionTabVisibility {
    public static func tabs<Tab: Hashable>(
        ordered: [Tab],
        configured: [Tab],
        temporarilyRevealed: Set<Tab>
    ) -> [Tab] {
        ordered.filter { configured.contains($0) || temporarilyRevealed.contains($0) }
    }
}
