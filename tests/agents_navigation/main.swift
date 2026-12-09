import Foundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private let now = Date(timeIntervalSince1970: 10_000)

private func chat(_ id: String, title: String = "Chat", age: TimeInterval = 0, unread: Bool = false,
                  interrupted: Bool = false, running: Bool = false) -> FloraChatInput {
    FloraChatInput(id: id, title: title, updatedAt: now.addingTimeInterval(-age),
                   unread: unread, interrupted: interrupted, running: running)
}

let chats = FloraChatProjection.rows([
    chat("old", title: "Old chat", age: 300),
    chat("fresh", title: "Fresh chat", age: 1, unread: true),
    chat("busy", title: "Busy chat", age: 60, running: true),
    chat("stopped", title: "  ", age: 120, interrupted: true),
])
expect(chats.map(\.id) == ["fresh", "busy", "stopped", "old"], "FLORA chats must list newest first")
expect(chats[0].unread && !chats[3].unread, "unread chats stay marked so they render bright")
expect(chats[1].status == .running, "a running turn shows as running")
expect(chats[2].status == .interrupted, "an interrupted turn shows as interrupted")
expect(chats[3].status == .updated(now.addingTimeInterval(-300)), "an idle chat shows when it last changed")
expect(chats[2].title == "New chat", "an untitled chat reads New chat")
expect(FloraChatProjection.rows((0..<80).map { chat("c\($0)", age: Double($0)) }).count == FloraChatProjection.limit,
       "the recent list is capped")

expect(PanelGeometry.size(for: .floraList).width == PanelGeometry.compactWidth
       && PanelGeometry.size(for: .inbox).width == PanelGeometry.compactWidth
       && PanelGeometry.size(for: .settings).width == PanelGeometry.compactWidth
       && PanelGeometry.size(for: .readAloud).width == PanelGeometry.compactWidth,
       "list, inbox, settings and read aloud share the compact width")
for route in [PanelRoute.floraList, .inbox, .settings, .readAloud] {
    let height = PanelGeometry.size(for: route).height
    expect((380...440).contains(height), "compact route \(route) must be 380-440 tall")
}
expect(PanelGeometry.size(for: .floraThread("a")) == PanelGeometry.expandedSize,
       "a thread opens to the expanded size")
expect(PanelRoute.floraThread("a").back(lastTab: .inbox) == .floraList, "Back from a thread returns to the FLORA list")
expect(PanelRoute.settings.back(lastTab: .inbox) == .inbox, "Back from Settings returns to the tab it came from")
expect(PanelRoute.advanced(.queue).back(lastTab: .floraList) == .settings, "Back from an Advanced page returns to Settings")
expect(PanelRoute.floraList.back(lastTab: .inbox) == nil && PanelRoute.inbox.isTab, "tab routes have no Back")

let expectedJobGroups: [AgentsAutomationState: AgentsAutomationGroup] = [
    .blocked: .needsAttention, .failed: .needsAttention,
    .running: .activeUpcoming, .queued: .activeUpcoming,
    .completed: .ready, .cancelled: .disabled, .disabled: .disabled,
]
expect(expectedJobGroups.count == AgentsAutomationState.allCases.count,
       "test must cover every automation state")
for (state, expected) in expectedJobGroups {
    let input = AgentsAutomationProjectionInput(
        id: state.rawValue, name: state.rawValue, assistantName: "FLORA",
        updatedAt: now, state: state)
    expect(AgentsAutomationProjection.group(for: input) == expected,
           "wrong group for \(state.rawValue)")
}
expect(AgentsAutomationProjection.group(for: AgentsAutomationProjectionInput(
    id: "off-failure", name: "Off failure", assistantName: "FLORA",
    updatedAt: now, state: .failed, isEnabled: false)) == .disabled,
       "explicit Disable must outrank a retained failure diagnostic")

print("agents navigation: ok")
