import SwiftUI
import os.log

/// Observable node model for SwiftUI rendering.
/// Each node has a type, properties, children, and callback IDs.
class WatchUINode: ObservableObject, Identifiable {
    let id: Int32
    let nodeType: Int32

    @Published var text: String = ""
    @Published var hint: String = ""
    @Published var fieldLabel: String = ""
    @Published var fontSize: CGFloat?
    @Published var padding: CGFloat?
    @Published var width: CGFloat?
    @Published var inputType: Int32 = 0
    /// Callback IDs by event type (UI_EVENT_*).
    @Published var handlers: [Int32: Int32] = [:]
    @Published var textColor: String?
    @Published var backgroundColor: String?
    @Published var imageResource: String?
    @Published var imageFile: String?
    @Published var label: String?
    @Published var imageData: Data?
    @Published var scaleType: Int32 = 0
    @Published var mapLatitude: Double?
    @Published var mapLongitude: Double?
    @Published var mapZoom: Double?
    @Published var translateX: CGFloat = 0
    @Published var translateY: CGFloat = 0
    @Published var checked: Bool = false
    @Published var enabled: Bool = true
    @Published var hidden: Bool = false
    @Published var children: [WatchUINode] = []

    init(id: Int32, nodeType: Int32) {
        self.id = id
        self.nodeType = nodeType
    }

    /// Get the callback ID for an event, or -1.
    func callback(_ event: Int32) -> Int32 {
        return handlers[event] ?? -1
    }
}
