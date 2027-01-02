import SwiftUI

/// Recursive SwiftUI renderer for the Haskell widget tree.
struct NodeView: View {
    @ObservedObject var node: WatchUINode

    var body: some View {
        let content = nodeContent
            .ifLet(node.fontSize) { view, size in
                view.font(.system(size: size))
            }
            .ifLet(node.padding) { view, pad in
                view.padding(pad)
            }
            .ifLet(node.width) { view, width in
                view.frame(width: width)
            }
            .ifLet(node.textColor.flatMap { Color(hex: $0) }) { view, color in
                view.foregroundColor(color)
            }
            .ifLet(node.backgroundColor.flatMap { Color(hex: $0) }) { view, color in
                view.background(color)
            }
            .offset(x: node.translateX, y: node.translateY)
            .ifLet(node.label) { view, label in
                view.accessibilityLabel(label)
            }
            // We can't use `hidden()`, because it has no argument. With an `if`, SwiftUI
            // creates new views, and lists start at the top.
            .opacity(node.hidden ? 0 : 1)
            .allowsHitTesting(!node.hidden)
            .accessibilityHidden(node.hidden)
        return content
    }

    @ViewBuilder
    private var nodeContent: some View {
        switch node.nodeType {
        case UI_NODE_TEXT:
            Text(node.text)
        case UI_NODE_BUTTON:
            Button(node.text) {
                HaskellBridge.onUIEvent(node.callback(UI_EVENT_CLICK))
            }
            .disabled(!node.enabled)
        case UI_NODE_COLUMN:
            VStack {
                ForEach(node.children) { child in
                    NodeView(node: child)
                }
            }
        case UI_NODE_ROW:
            HStack {
                ForEach(node.children) { child in
                    NodeView(node: child)
                }
            }
        case UI_NODE_TEXT_INPUT:
            TextInputNodeView(node: node)
        case UI_NODE_SWITCH:
            // Shows the state set by the app. Redraw to undo the flip.
            Toggle("", isOn: Binding(get: { node.checked }, set: { _ in
                node.objectWillChange.send()
                HaskellBridge.onUIEvent(node.callback(UI_EVENT_CLICK))
            }))
            .labelsHidden()
        case UI_NODE_SCROLL_VIEW:
            ScrollView {
                VStack {
                    ForEach(node.children) { child in
                        NodeView(node: child)
                    }
                }
            }
        case UI_NODE_IMAGE:
            ImageNodeView(node: node)
        case UI_NODE_MAP_VIEW:
            VStack {
                Text("Map")
                    .font(.caption2)
                Text(String(format: "%.4f, %.4f z%.1f",
                            node.mapLatitude ?? 0.0,
                            node.mapLongitude ?? 0.0,
                            node.mapZoom ?? 1.0))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        case UI_NODE_WEBVIEW:
            Text("WebView not available")
                .foregroundColor(.secondary)
        case UI_NODE_STACK:
            ZStack(alignment: .topLeading) {
                ForEach(node.children) { child in
                    NodeView(node: child)
                }
            }
        case UI_NODE_HORIZONTAL_SCROLL_VIEW:
            ScrollView(.horizontal) {
                HStack {
                    ForEach(node.children) { child in
                        NodeView(node: child)
                    }
                }
            }
        default:
            EmptyView()
        }
    }
}

/// Separate view for text input to manage local editing state.
struct TextInputNodeView: View {
    @ObservedObject var node: WatchUINode
    @State private var editingText: String = ""

    var body: some View {
        TextField(node.fieldLabel.isEmpty ? node.hint : node.fieldLabel, text: $editingText, onCommit: {
            HaskellBridge.onUITextChange(node.callback(UI_EVENT_TEXT_CHANGE), editingText)
        })
        .onAppear {
            editingText = node.text
        }
    }
}

/// SwiftUI renderer for Image nodes.
/// Supports resource name, raw data, and file path sources with configurable scale type.
struct ImageNodeView: View {
    @ObservedObject var node: WatchUINode

    var body: some View {
        if let resourceName = node.imageResource {
            imageWithScaleType(Image(resourceName))
        } else if let data = node.imageData, let uiImage = UIImage(data: data) {
            imageWithScaleType(Image(uiImage: uiImage))
        } else if let filePath = node.imageFile, let uiImage = UIImage(contentsOfFile: filePath) {
            imageWithScaleType(Image(uiImage: uiImage))
        } else {
            Text("Image not found")
                .foregroundColor(.secondary)
                .font(.caption)
        }
    }

    @ViewBuilder
    private func imageWithScaleType(_ image: Image) -> some View {
        switch node.scaleType {
        case UI_SCALE_FILL:
            image.resizable().scaledToFill()
        case UI_SCALE_NONE:
            image
        default:
            image.resizable().scaledToFit()
        }
    }
}

/// ContentView wraps the Haskell-driven node tree.
struct ContentView: View {
    @ObservedObject var state = WatchUIBridgeState.shared

    var body: some View {
        Group {
            if let root = state.rootNode {
                NodeView(node: root)
            } else {
                Text("Loading...")
            }
        }
        .onAppear {
            HaskellBridge.renderUI()

            // CI auto-test: simulate button tap 3s after the initial render.
            if CommandLine.arguments.contains("--autotest") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    HaskellBridge.onUIEvent(0)
                }
            }

            // CI auto-test: simulate typing in a TextInput.
            // Fires onUITextChange with callbackId 0 (the first onChange handle)
            // to verify the re-render pipeline updates the dependent Text widget.
            if CommandLine.arguments.contains("--autotest-textinput") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    HaskellBridge.onUITextChange(0, "hello")
                }
            }

            // CI auto-test: exercise both "+" and "-" buttons.
            if CommandLine.arguments.contains("--autotest-buttons") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    HaskellBridge.onUIEvent(0)  // + -> Counter: 1
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    HaskellBridge.onUIEvent(0)  // + -> Counter: 2
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                    HaskellBridge.onUIEvent(1)  // - -> Counter: 1
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                    HaskellBridge.onUIEvent(1)  // - -> Counter: 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 11) {
                    HaskellBridge.onUIEvent(1)  // - -> Counter: -1
                }
            }
        }
    }
}

/// Conditional modifier helper.
extension View {
    @ViewBuilder
    func ifLet<T, Content: View>(_ value: T?, transform: (Self, T) -> Content) -> some View {
        if let value = value {
            transform(self, value)
        } else {
            self
        }
    }
}

/// Parse hex color strings (#RGB, #RRGGBB, or #AARRGGBB) into SwiftUI Color.
extension Color {
    init?(hex: String) {
        guard hex.hasPrefix("#") else { return nil }
        let digits = String(hex.dropFirst())
        guard let raw = UInt64(digits, radix: 16) else { return nil }

        let red: Double
        let green: Double
        let blue: Double
        let opacity: Double

        switch digits.count {
        case 3:
            let r = Double((raw >> 8) & 0xF) * 0x11
            let g = Double((raw >> 4) & 0xF) * 0x11
            let b = Double(raw & 0xF) * 0x11
            red = r / 255.0; green = g / 255.0; blue = b / 255.0; opacity = 1.0
        case 6:
            red = Double((raw >> 16) & 0xFF) / 255.0
            green = Double((raw >> 8) & 0xFF) / 255.0
            blue = Double(raw & 0xFF) / 255.0
            opacity = 1.0
        case 8:
            opacity = Double((raw >> 24) & 0xFF) / 255.0
            red = Double((raw >> 16) & 0xFF) / 255.0
            green = Double((raw >> 8) & 0xFF) / 255.0
            blue = Double(raw & 0xFF) / 255.0
        default:
            return nil
        }
        self.init(red: red, green: green, blue: blue, opacity: opacity)
    }
}
