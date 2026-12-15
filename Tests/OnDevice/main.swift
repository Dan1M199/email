import Foundation
import FoundationModels

@main @MainActor
struct Check {
    static func main() async {
        let writer = OnDeviceWriter.shared
        precondition(!writer.canRewrite(""), "Empty drafts go to the backend")
        precondition(!writer.canRewrite("   \n "), "Blank drafts go to the backend")
        precondition(!writer.canRewrite(String(repeating: "word ", count: 500)), "Long drafts go to the backend")
        print("Gating: 3 checks passed")

        let draft = """
            Hi Priya,

            Thanks so much for sending the deck over. I had a look through it this morning and I think the \
            pipeline numbers on slide 6 need another pass before Thursday. Could we move our call to 3 PM on \
            Thursday instead of 2 PM so I have time to go through them properly?

            Thanks,
            Dan
            """
        guard writer.canRewrite(draft) else {
            print("Model unavailable here (\(SystemLanguageModel.default.availability)); rewrite skipped")
            return
        }
        writer.prewarm()
        var last = ""
        var snapshots = 0
        do {
            for try await text in writer.rewrite(draft, style: .shorter) {
                last = text
                snapshots += 1
            }
        } catch {
            print("Rewrite threw (the app would fall back to the backend): \(error)")
            return
        }
        precondition(!last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Rewrite is empty")
        precondition(last.contains("3"), "Rewrite kept the new time")
        print("Rewrite: \(snapshots) snapshots, \(draft.count) → \(last.count) characters\n---\n\(last)\n---")
    }
}
