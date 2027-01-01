import SwiftUI
import UIKit
import WidgetKit

private let kAppGroupID = "group.com.odddouglas.wloc"
private let kStateFileName = "widget_state.json"
private let kMapImageFileName = "widget_map.png"

private func wlocWidgetIsChinese() -> Bool {
    guard let lang = Locale.preferredLanguages.first else { return false }
    let lower = lang.lowercased()
    return lower.hasPrefix("zh-hans") || lower == "zh-cn" || lower == "zh-sg"
}

private func wlocWidgetText(_ en: String, _ zh: String) -> String {
    return wlocWidgetIsChinese() ? zh : en
}

struct WLOCWidgetState: Codable {
    var isSpoofing: Bool
    var isDrifted: Bool?
    var title: String
    var address: String
    var latitude: Double
    var longitude: Double
    var updatedAt: TimeInterval

    static var placeholder: WLOCWidgetState {
        WLOCWidgetState(
            isSpoofing: true,
            isDrifted: false,
            title: wlocWidgetText("Target Location", "目标位置"),
            address: wlocWidgetText("Open wloc to start spoofing", "打开 wloc 开始虚拟定位"),
            latitude: 22.544577,
            longitude: 113.941140,
            updatedAt: 0
        )
    }
}

struct WLOCWidgetEntry: TimelineEntry {
    let date: Date
    let state: WLOCWidgetState
    let mapImage: UIImage?
}

struct WLOCWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> WLOCWidgetEntry {
        WLOCWidgetEntry(date: Date(), state: .placeholder, mapImage: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (WLOCWidgetEntry) -> Void) {
        completion(loadCurrentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WLOCWidgetEntry>) -> Void) {
        let entry = loadCurrentEntry()
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private func loadCurrentEntry() -> WLOCWidgetEntry {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: kAppGroupID) else {
            return WLOCWidgetEntry(date: Date(), state: .placeholder, mapImage: nil)
        }
        let stateURL = container.appendingPathComponent(kStateFileName)
        let imageURL = container.appendingPathComponent(kMapImageFileName)

        var state = WLOCWidgetState.placeholder
        if let data = try? Data(contentsOf: stateURL),
           let decoded = try? JSONDecoder().decode(WLOCWidgetState.self, from: data) {
            state = decoded
        }

        var mapImage: UIImage?
        if let imgData = try? Data(contentsOf: imageURL) {
            mapImage = UIImage(data: imgData)
        }
        return WLOCWidgetEntry(date: Date(), state: state, mapImage: mapImage)
    }
}

private struct FallbackMapBackground: View {
    let isSpoofing: Bool
    let isDrifted: Bool

    private var gradientColors: [Color] {
        if isSpoofing && isDrifted {
            return [Color(red: 0.28, green: 0.16, blue: 0.04), Color(red: 0.14, green: 0.08, blue: 0.03)]
        }
        if isSpoofing {
            return [Color(red: 0.05, green: 0.22, blue: 0.16), Color(red: 0.04, green: 0.12, blue: 0.10)]
        }
        return [Color(red: 0.06, green: 0.16, blue: 0.30), Color(red: 0.04, green: 0.09, blue: 0.18)]
    }

    private var dotColor: Color {
        if isSpoofing && isDrifted {
            return Color(red: 1.0, green: 0.62, blue: 0.16)
        }
        return isSpoofing ? Color(red: 0.16, green: 0.84, blue: 0.48) : Color(red: 0.20, green: 0.56, blue: 1.0)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                gradient: Gradient(colors: gradientColors),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Canvas { ctx, size in
                let gridColor = Color.white.opacity(0.08)
                var path = Path()
                let step: CGFloat = 24
                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += step
                }
                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += step
                }
                ctx.stroke(path, with: .color(gridColor), lineWidth: 1)
            }
            Circle()
                .fill(dotColor)
                .frame(width: 14, height: 14)
                .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
                .offset(y: -18)
        }
    }
}

struct WLOCWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WLOCWidgetEntry

    private var isDriftedActive: Bool {
        entry.state.isSpoofing && (entry.state.isDrifted ?? false)
    }

    private var accentColor: Color {
        if isDriftedActive {
            return Color(red: 1.0, green: 0.62, blue: 0.16)
        }
        return entry.state.isSpoofing
            ? Color(red: 0.16, green: 0.84, blue: 0.48)
            : Color(red: 0.22, green: 0.58, blue: 1.0)
    }

    private var statusLabel: String {
        if isDriftedActive {
            return wlocWidgetText("Drifted", "已漂移")
        }
        return entry.state.isSpoofing
            ? wlocWidgetText("Spoofing", "已生效")
            : wlocWidgetText("Real GPS", "真实定位")
    }

    private var coordString: String {
        String(format: "%.4f, %.4f", entry.state.latitude, entry.state.longitude)
    }

    var body: some View {
        ZStack {
            if let mapImage = entry.mapImage {
                GeometryReader { geo in
                    Image(uiImage: mapImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            } else {
                FallbackMapBackground(isSpoofing: entry.state.isSpoofing, isDrifted: isDriftedActive)
            }

            LinearGradient(
                gradient: Gradient(colors: [
                    Color.black.opacity(0.18),
                    Color.clear,
                    Color.black.opacity(0.76)
                ]),
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 7, height: 7)
                    Text(statusLabel)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.black.opacity(0.58))
                        .overlay(Capsule().stroke(accentColor.opacity(0.75), lineWidth: 1))
                )

                Spacer()

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.state.title.isEmpty ? "wloc" : entry.state.title)
                        .font(.system(size: family == .systemSmall ? 14 : 16, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Text(entry.state.address.isEmpty ? coordString : entry.state.address)
                        .font(.system(size: family == .systemSmall ? 10.5 : 12, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.84))
                        .lineLimit(family == .systemSmall ? 2 : 1)

                    if family != .systemSmall {
                        Text(coordString)
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundColor(accentColor.opacity(0.95))
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(family == .systemSmall ? 11 : 14)

            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(accentColor.opacity(0.55), lineWidth: 1.5)
        }
        .applyWidgetBackground(accentColor: accentColor)
    }
}

private extension View {
    @ViewBuilder
    func applyWidgetBackground(accentColor: Color) -> some View {
        if #available(iOS 17.0, *) {
            self.containerBackground(for: .widget) {
                Color.black
            }
        } else {
            self
        }
    }
}

struct WLOCWidget: Widget {
    let kind: String = "com.odddouglas.wloc.widget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WLOCWidgetProvider()) { entry in
            WLOCWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(wlocWidgetText("wloc Location", "wloc 定位状态"))
        .description(wlocWidgetText("Shows a map thumbnail and whether GPS is spoofing or real.",
                                    "显示地图缩略图与当前定位状态（已生效 / 已漂移 / 真实定位）。"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct WLOCWidgetBundle: WidgetBundle {
    var body: some Widget {
        WLOCWidget()
    }
}
