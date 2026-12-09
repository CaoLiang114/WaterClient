import Foundation
import Combine

@MainActor final class DiagnosticLog: ObservableObject {
    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let text: String
    }
    @Published private(set) var entries: [Entry] = []
    func add(_ text: String) {
        entries.append(Entry(text: text))
        if entries.count > 4000 { entries.removeFirst(entries.count - 4000) }
    }
    var exportText: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return entries.map { "\(formatter.string(from: $0.date)) \($0.text)" }.joined(separator: "\n")
    }
}
