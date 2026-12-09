import CoreGraphics

enum AdvancedSurface: String, CaseIterable {
    case assistants, automations, sources, queue, runtimes, dictation, readAloud, watcher, sync

    var title: String {
        switch self {
        case .assistants: return "Assistants & system agents"
        case .automations: return "Automations"
        case .sources: return "Data sources"
        case .queue: return "Next queue"
        case .runtimes: return "Runtimes & permissions"
        case .dictation: return "Dictation details"
        case .readAloud: return "Read aloud details"
        case .watcher: return "Workflow watcher"
        case .sync: return "Phone & cloud sync"
        }
    }
}

enum PanelRoute: Equatable {
    case floraList
    case floraThread(String)
    case inbox
    case settings
    case readAloud
    case advanced(AdvancedSurface)

    var isTab: Bool { self == .floraList || self == .inbox }

    var title: String {
        switch self {
        case .floraList: return "FLORA"
        case .inbox: return "Inbox"
        case .floraThread: return "FLORA"
        case .settings: return "Settings"
        case .readAloud: return "Read aloud"
        case .advanced(let surface): return surface.title
        }
    }

    func back(lastTab: PanelRoute) -> PanelRoute? {
        switch self {
        case .floraList, .inbox: return nil
        case .floraThread: return .floraList
        case .settings, .readAloud: return lastTab
        case .advanced: return .settings
        }
    }
}

enum PanelGeometry {
    static let compactWidth: CGFloat = 440
    static let expandedSize = CGSize(width: 560, height: 600)

    static func size(for route: PanelRoute) -> CGSize {
        switch route {
        case .floraList: return CGSize(width: compactWidth, height: 400)
        case .inbox: return CGSize(width: compactWidth, height: 420)
        case .settings: return CGSize(width: compactWidth, height: 440)
        case .readAloud: return CGSize(width: compactWidth, height: 380)
        case .floraThread, .advanced: return expandedSize
        }
    }
}
