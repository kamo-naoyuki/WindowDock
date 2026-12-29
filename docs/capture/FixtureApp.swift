import AppKit
import SwiftUI

/// A stand-in application for the README screenshots, so that they never show anyone's real windows.
/// Usage: FixtureApp <kind> <window title>...   opens one window per title
///        FixtureApp --icon <kind> <file.png>   writes the application's icon
@main
enum FixtureApp {
    @MainActor
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--icon", arguments.count == 3, let kind = Kind(rawValue: arguments[1]) {
            let renderer = ImageRenderer(content: Icon(kind: kind))
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: URL(fileURLWithPath: arguments[2]))
            return
        }
        guard let kind = arguments.first.flatMap(Kind.init(rawValue:)) else { throw CocoaError(.fileReadUnknown) }
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        application.appearance = NSAppearance(named: .aqua)
        var windows: [NSWindow] = []
        for (index, title) in arguments.dropFirst().enumerated() {
            let window = NSWindow(
                contentRect: NSRect(x: 200 + index * 30, y: 200, width: 760, height: 520),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.title = title
            window.minSize = NSSize(width: 200, height: 150)
            let host = NSHostingView(rootView: Page(kind: kind, title: title))
            host.sizingOptions = []
            window.contentView = host
            window.orderFrontRegardless()
            windows.append(window)
        }
        withExtendedLifetime(windows) { application.run() }
    }
}

enum Kind: String {
    case browser, notes, slides, chat, editor

    var symbol: String {
        switch self {
        case .browser: "globe"
        case .notes: "note.text"
        case .slides: "chart.bar.fill"
        case .chat: "bubble.left.and.bubble.right.fill"
        case .editor: "chevron.left.forwardslash.chevron.right"
        }
    }

    var color: Color {
        switch self {
        case .browser: Color(red: 0.16, green: 0.48, blue: 0.95)
        case .notes: Color(red: 0.95, green: 0.68, blue: 0.12)
        case .slides: Color(red: 0.93, green: 0.38, blue: 0.22)
        case .chat: Color(red: 0.18, green: 0.68, blue: 0.40)
        case .editor: Color(red: 0.45, green: 0.32, blue: 0.85)
        }
    }
}

private struct Icon: View {
    let kind: Kind

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: 400, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 840, height: 840)
            .background(kind.color.gradient, in: RoundedRectangle(cornerRadius: 190))
            .frame(width: 1024, height: 1024)
    }
}

private struct Page: View {
    let kind: Kind
    let title: String

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(kind == .editor ? Color(red: 0.12, green: 0.12, blue: 0.17) : .white)
            .environment(\.colorScheme, kind == .editor ? .dark : .light)
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .browser: browser
        case .notes: notes
        case .slides: slides
        case .chat: chat
        case .editor: editor
        }
    }

    private var isHotels: Bool { title.contains("Hotel") }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "chevron.left")
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                Text(isHotels ? "hotels.example" : "travel.example/kyoto")
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .background(.black.opacity(0.06), in: Capsule())
                Image(systemName: "square.and.arrow.up")
            }
            .foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            if isHotels { hotels } else { guide }
        }
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 16) {
            scenery.frame(height: 210)
            VStack(alignment: .leading, spacing: 12) {
                Text("Three days in Kyoto").font(.system(size: 30, weight: .bold, design: .serif))
                Text("Start early in the bamboo grove, follow the river to the old town, and save the last "
                    + "evening for the lantern-lit lanes.").font(.title3).foregroundStyle(.secondary)
                ForEach(["Day 1 — Arashiyama and the river", "Day 2 — Temples in the east", "Day 3 — Market and tea"],
                        id: \.self) { Label($0, systemImage: "mappin.circle.fill").font(.title3) }
            }.padding(.horizontal, 28)
        }
    }

    private var scenery: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.99, green: 0.72, blue: 0.52), Color(red: 0.98, green: 0.90, blue: 0.76)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Circle().fill(.white.opacity(0.85)).frame(width: 70).position(x: size.width * 0.72, y: 62)
                hill(size, base: 0.62, swing: 0.16, phase: 0).fill(Color(red: 0.55, green: 0.55, blue: 0.70))
                hill(size, base: 0.76, swing: 0.12, phase: 2).fill(Color(red: 0.32, green: 0.44, blue: 0.55))
                hill(size, base: 0.90, swing: 0.07, phase: 4).fill(Color(red: 0.16, green: 0.32, blue: 0.36))
            }
        }.clipped()
    }

    private func hill(_ size: CGSize, base: CGFloat, swing: CGFloat, phase: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: size.height))
            for x in stride(from: 0, through: size.width + 8, by: 8) {
                let wave = sin(x / size.width * 6 + phase) * swing
                path.addLine(to: CGPoint(x: x, y: size.height * (base + wave)))
            }
            path.addLine(to: CGPoint(x: size.width + 8, y: size.height))
        }
    }

    private var hotels: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Hotels near the river").font(.title.bold())
            ForEach(Array(["Riverside Inn", "Maple House", "Garden Hotel", "Station View"].enumerated()),
                    id: \.offset) {
                index, name in
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(hue: 0.52 + Double(index) * 0.11, saturation: 0.4, brightness: 0.85).gradient)
                        .frame(width: 110, height: 74)
                        .overlay(Image(systemName: "bed.double.fill").font(.title).foregroundStyle(.white))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.title3.weight(.semibold))
                        Text(String(repeating: "★", count: 5 - index % 2)).foregroundStyle(.orange)
                        Text("\(6 + index * 3) min walk to the station").foregroundStyle(.secondary)
                    }
                }
            }
        }.padding(24)
    }

    private var notes: some View {
        let isMeeting = title.contains("Meeting")
        let lines = isMeeting
            ? ["Agree on the travel dates", "Share the budget by Friday", "Book the group dinner", "Next call: Tuesday"]
            : [
                "Passport and tickets",
                "Rail pass",
                "Camera and charger",
                "Umbrella",
                "Walking shoes",
                "Gifts for the hosts"
            ]
        return VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 28, weight: .bold))
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(spacing: 10) {
                    Image(systemName: index < 2 ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(index < 2 ? kind.color : .gray)
                    Text(line).strikethrough(index < 2).foregroundStyle(index < 2 ? .secondary : .primary)
                }.font(.title2)
            }
        }
        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 1, green: 0.98, blue: 0.91))
    }

    private var slides: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Trip budget").font(.system(size: 34, weight: .bold))
            HStack(alignment: .bottom, spacing: 24) {
                ForEach(Array(zip(["Rail", "Hotel", "Food", "Tickets"], [0.55, 1.0, 0.7, 0.3])),
                        id: \.0) { name, share in
                    VStack(spacing: 8) {
                        GeometryReader { geometry in
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 6).fill(kind.color.opacity(0.45 + share * 0.5))
                                    .frame(height: geometry.size.height * share)
                            }
                        }
                        Text(name).font(.title3)
                    }
                }
            }
        }
        .padding(32).background(.white, in: RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .padding(26).background(Color(white: 0.93))
    }

    private var chat: some View {
        let messages = [
            (false, "Did you find a place to stay?"), (true, "Yes, Maple House. Ten minutes from the station."),
            (false, "Perfect! I'll book the train."), (true, "Great, I'm finishing the budget slide now."),
            (false, "See you at the airport 👋"),
        ]
        return VStack(spacing: 12) {
            ForEach(messages, id: \.1) { mine, text in
                Text(text).font(.title3)
                    .foregroundStyle(mine ? .white : .primary)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(mine ? kind.color : Color(white: 0.91), in: RoundedRectangle(cornerRadius: 17))
                    .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            }
        }.padding(22)
    }

    private var editor: some View {
        let code = """
        struct Trip {
            var city: String
            var days: Int
            var stops: [Stop]
        }

        let trip = Trip(
            city: "Kyoto",
            days: 3,
            stops: [.bamboo, .temple, .market]
        )

        for stop in trip.stops {
            print(stop.name)
        }
        """
        return HStack(alignment: .top, spacing: 18) {
            Text((1 ... 15).map(String.init).joined(separator: "\n")).foregroundStyle(.gray)
            Text(code).foregroundStyle(Color(red: 0.78, green: 0.84, blue: 1))
        }
        .font(.system(size: 16, design: .monospaced)).lineSpacing(6).padding(22)
    }
}
