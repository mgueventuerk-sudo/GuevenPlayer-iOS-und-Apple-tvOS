import SwiftUI
import Combine
import AVFoundation

struct GuideView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @State private var windowStart = GuideView.defaultWindowStart()
    @State private var selectedCategoryID: String?
    @State private var rows: [(channel: Channel, programs: [EpgProgram])] = []
    @State private var limit = 40
    @State private var info: String?
    @FocusState private var focusedProgramID: String?
    @Environment(\.accentPalette) private var accent
    #if os(tvOS)
    @Namespace private var guideFocus
    #endif

    private let windowHours: Double = 3
    private let hourWidth: CGFloat = 440
    private let rowHeight: CGFloat = 84
    private let channelWidth: CGFloat = 260

    private var windowEnd: Date { windowStart.addingTimeInterval(windowHours * 3600) }
    private var timelineWidth: CGFloat { hourWidth * CGFloat(windowHours) }

    private struct ReloadKey: Equatable {
        var category: String?
        var start: Date
        var limit: Int
        var epgCount: Int
        var channelCount: Int
    }

    static func defaultWindowStart() -> Date {
        let now = Date()
        let half = floor(now.timeIntervalSince1970 / 1800) * 1800
        return Date(timeIntervalSince1970: half - 1800)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            categoryChips
            if let info {
                Text(info).font(.callout.weight(.semibold)).foregroundStyle(accent.primary)
            }
            if rows.isEmpty {
                if store.loadFailure != nil && store.channels.isEmpty {
                    EmptyState(icon: "wifi.exclamationmark", title: "Laden fehlgeschlagen", message: "Die Mediathek konnte nicht geladen werden.",
                               actionTitle: "Erneut laden") { Task { await store.refreshActiveAccount() } }
                } else {
                EmptyState(icon: "calendar", title: "Kein Guide verfügbar", message: "Keine Sender in dieser Gruppe oder keine EPG-Daten. Lade EPG-Daten über den Zugang oder eine XMLTV-Adresse.")
                }
            } else {
                timeHeader
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(rows.enumerated()), id: \.element.channel.id) { index, row in
                            guideRow(row, number: index + 1)
                                .onAppear { if index >= rows.count - 5, limit < channelPool.count { limit += 40 } }
                        }
                    }
                    .padding(.bottom, 40)
                }
            }
        }
        .padding(.horizontal, PlatformLayout.isTV ? PlatformLayout.screenPadding : 48)
        .task(id: ReloadKey(category: selectedCategoryID, start: windowStart, limit: limit, epgCount: store.epgPrograms.count, channelCount: store.channels.count)) {
            reload()
        }
        .task(id: info) {
            guard info != nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            info = nil
        }
        #if os(tvOS)
        .focusScope(guideFocus)
        #endif
        .navigationTitle("TV-Guide")
        .tvHideNavigationBar()
    }

    private var channelPool: [Channel] {
        guard let id = selectedCategoryID else { return store.visibleChannels }
        return store.visibleChannels.filter { $0.categoryID == id }
    }

    private func reload() {
        rows = store.guideRows(channels: Array(channelPool.prefix(limit)), from: windowStart, to: windowEnd)
    }

    // MARK: Kopf

    private var focusedInfo: (channel: Channel, program: EpgProgram)? {
        guard let id = focusedProgramID else { return nil }
        for row in rows { if let p = row.programs.first(where: { $0.id == id }) { return (row.channel, p) } }
        return nil
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                if let f = focusedInfo {
                    Text(f.program.title).font(.title3.weight(.bold)).lineLimit(1)
                    Text("\(f.channel.name) · \(f.program.start.formatted(date: .omitted, time: .shortened))–\(f.program.end.formatted(date: .omitted, time: .shortened))")
                        .font(.callout).foregroundStyle(Color.dimText).lineLimit(1)
                    if let d = f.program.description, !d.isEmpty {
                        Text(d).font(.tvSmall).foregroundStyle(Color.dimText).lineLimit(2)
                    }
                } else {
                    Text(windowStart.formatted(date: .complete, time: .omitted)).font(.title3.weight(.bold))
                    Text("Programm wählen für Details").font(.callout).foregroundStyle(Color.dimText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                shiftButton("1 Tag", "chevron.left", label: "Vorheriger Tag") { shift(hours: -24) }
                shiftButton("1 Std", "chevron.left", label: "Eine Stunde zurück") { shift(hours: -1) }
                shiftButton("Jetzt", "clock", label: "Jetzt") { windowStart = GuideView.defaultWindowStart() }
                shiftButton("1 Std", "chevron.right", label: "Eine Stunde vor") { shift(hours: 1) }
                shiftButton("1 Tag", "chevron.right", label: "Nächster Tag") { shift(hours: 24) }
            }
            .tvFocusSection()
        }
        .frame(height: 170, alignment: .top)
    }

    private func shiftButton(_ title: String, _ icon: String, label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.callout.weight(.semibold)).lineLimit(1).fixedSize()
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityLabel(label)
    }

    private func shift(hours: Double) {
        windowStart = windowStart.addingTimeInterval(hours * 3600)
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                chip("Alle", id: nil)
                ForEach(store.liveCategories, id: \.id) { category in
                    chip(category.name, id: category.id)
                }
            }
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
        .tvFocusSection()
    }

    private func chip(_ title: String, id: String?) -> some View {
        Button {
            selectedCategoryID = id
            limit = 40
        } label: {
            Text(title)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .foregroundStyle(selectedCategoryID == id ? AnyShapeStyle(Color.black) : AnyShapeStyle(ForegroundStyle()))
                .background(selectedCategoryID == id ? accent.primary : Color.clear, in: Capsule())
        }
        .buttonStyle(TVRowButtonStyle())
    }

    // MARK: Raster

    private var timeHeader: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: channelWidth + 12, height: 26)
            ForEach(0..<Int(windowHours * 2), id: \.self) { slot in
                Text(windowStart.addingTimeInterval(Double(slot) * 1800).formatted(date: .omitted, time: .shortened))
                    .font(.tvSmall.weight(.semibold))
                    .foregroundStyle(Color.dimText)
                    .frame(width: hourWidth / 2, alignment: .leading)
            }
        }
    }

    private func guideRow(_ row: (channel: Channel, programs: [EpgProgram]), number: Int) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Text("\(number)").font(.tvSmall.monospacedDigit()).foregroundStyle(Color.dimText).frame(width: 30, alignment: .trailing)
                LogoImage(urlString: row.channel.logoURL, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.channel.name).font(.callout.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    BadgeRow(badges: row.channel.qualityBadges)
                }
            }
            .frame(width: channelWidth, height: rowHeight, alignment: .leading)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10).fill(Brand.panel.opacity(0.3)).frame(width: timelineWidth, height: rowHeight)
                if row.programs.isEmpty {
                    Text("–").font(.tvSmall).foregroundStyle(Color.dimText).padding(.leading, 14).frame(height: rowHeight)
                }
                ForEach(row.programs) { program in
                    programBlock(row.channel, program)
                }
                TimelineView(.everyMinute) { context in
                    if windowStart <= context.date, context.date < windowEnd {
                        Rectangle().fill(Brand.aurora).frame(width: 3, height: rowHeight)
                            .offset(x: xOffset(context.date))
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(width: timelineWidth, height: rowHeight)
        }
    }

    private func xOffset(_ date: Date) -> CGFloat {
        CGFloat(max(0, min(windowHours, date.timeIntervalSince(windowStart) / 3600))) * hourWidth
    }

    private func programBlock(_ channel: Channel, _ program: EpgProgram) -> some View {
        let start = max(program.start, windowStart)
        let end = min(program.end, windowEnd)
        let x = xOffset(start)
        let w = max(64, xOffset(end) - x - 4)
        return Button {
            open(channel, program)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(program.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text("\(program.start.formatted(date: .omitted, time: .shortened))–\(program.end.formatted(date: .omitted, time: .shortened))")
                    .font(.tvTiny).opacity(0.9)
            }
            .foregroundStyle(program.isLive ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .frame(width: w, height: rowHeight - 8, alignment: .leading)
            .background(program.isLive ? Color.red.opacity(0.78) : Brand.panelLight, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(GuevenCardButtonStyle())
        .focused($focusedProgramID, equals: program.id)
        .contextMenu {
            Button("Ansehen") { open(channel, program) }
            Button("Aufnehmen") {
                store.scheduleRecording(title: program.title, channelName: channel.name, sourceURL: channel.streamURL, start: program.start, end: program.end)
                info = "Aufnahme geplant: \(program.title)"
            }
        }
        .offset(x: x, y: 4)
    }

    private func open(_ channel: Channel, _ program: EpgProgram) {
        let now = Date()
        if program.isLive || program.start <= now && program.end > now {
            player.playLive(channel, store: store, zap: channelPool.map(\.id))
        } else if channel.hasArchive && program.end < now {
            player.play(PlaybackItem(id: program.id, title: program.title, subtitle: channel.name, streamURL: catchupURL(streamURL: channel.streamURL, start: program.start, end: program.end, type: channel.catchupType, source: channel.catchupSource), accountID: channel.accountID, contentKey: "catchup:\(program.id)", headers: channel.headers))
        } else if program.start > now {
            info = "Noch nicht gestartet: \(program.start.formatted(date: .omitted, time: .shortened)) Uhr"
        } else {
            info = "Kein Archiv für diesen Sender"
        }
    }
}
