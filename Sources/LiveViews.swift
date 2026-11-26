import SwiftUI
import AVFoundation

struct LiveView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @State private var selectedCategoryID: String?
    @State private var searchText = ""
    @State private var showFavoritesOnly = false
    @State private var showMosaic = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                NavigationSplitView {
                    List(selection: $selectedCategoryID) {
                        Button { showFavoritesOnly.toggle() } label: {
                            Label("Favoriten", systemImage: showFavoritesOnly ? "heart.fill" : "heart")
                                .foregroundStyle(showFavoritesOnly ? .red : .primary)
                        }
                        ForEach(store.liveCategories) { category in
                            Label(category.name, systemImage: category.locked ? "lock" : "folder")
                                .tag(category.id)
                        }
                    }
                    .navigationTitle("Live-TV")
                } detail: {
                    channelList
                }
            } else {
                NavigationStack {
                    VStack(spacing: 0) {
                        CategoryChips(categories: store.liveCategories, selectedID: $selectedCategoryID, favoritesOnly: $showFavoritesOnly)
                        channelList
                    }
                }
            }
        }
        .categoryLockGate(selectedCategoryID: $selectedCategoryID)
        .fullScreenCover(isPresented: $showMosaic) {
            MosaicView()
                .environmentObject(store)
                .environmentObject(player)
        }
    }

    private var channelList: some View {
        List(filteredChannels) { channel in
            ChannelRow(channel: channel)
                .contentShape(Rectangle())
                .onTapGesture { play(channel) }
                .compatibleSwipeActions {
                    Button {
                        store.toggleFavorite(channel: channel)
                    } label: {
                        Image(systemName: channel.favorite ? "heart.slash" : "heart.fill")
                    }
                    .tint(.red)
                }
                .contextMenu { channelMenu(channel) }
        }
        .searchable(text: $searchText, prompt: "Sender suchen")
        .navigationTitle(selectedCategoryName)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack {
                    Button { showMosaic = true } label: { Image(systemName: "square.grid.2x2") }
                        .accessibilityLabel("Live-Mosaik öffnen")
                    Button { Task { await store.refreshActiveAccount() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(store.isImporting)
                }
            }
        }
        .overlay {
            if filteredChannels.isEmpty {
                EmptyState(icon: "tv", title: "Keine Sender", message: store.accounts.isEmpty ? "Richte zuerst einen Zugang ein." : "Für diese Auswahl gibt es keine Sender.")
            }
        }
    }

    private var selectedCategoryName: String {
        if showFavoritesOnly { return "Favoriten" }
        return store.categories.first(where: { $0.id == selectedCategoryID })?.name ?? "Alle Sender"
    }

    private var filteredChannels: [Channel] {
        var rows = store.visibleChannels
        if showFavoritesOnly { rows = rows.filter(\.favorite) }
        if let selectedCategoryID { rows = rows.filter { $0.categoryID == selectedCategoryID } }
        if !searchText.isEmpty {
            let q = searchText.normalizedSearchText
            rows = rows.filter { $0.name.normalizedSearchText.contains(q) || store.categoryName(for: $0.categoryID).normalizedSearchText.contains(q) }
        }
        return rows
    }

    @ViewBuilder
    private func channelMenu(_ channel: Channel) -> some View {
        Button(channel.favorite ? "Favorit entfernen" : "Als Favorit markieren") {
            store.toggleFavorite(channel: channel)
        }
        if let now = store.nowNext(for: channel).now {
            Button("Erinnerung für aktuelle Sendung") {
                Task { await store.scheduleReminder(title: "\(now.title) – \(channel.name)", channelID: channel.id, date: now.start) }
            }
        }
        if channel.hasArchive {
            NavigationLink("Archiv / Catch-up") { CatchupView(channel: channel) }
        }
        let variants = store.variants(for: channel)
        if variants.count > 1 {
            Menu("Qualität wählen") {
                ForEach(variants) { variant in
                    Button(variant.name) { play(variant) }
                }
            }
        }
        Button("Aufnahme planen") {
            store.scheduleRecording(
                title: channel.name,
                channelName: channel.name,
                sourceURL: channel.streamURL,
                start: Date().addingTimeInterval(300),
                end: Date().addingTimeInterval(3900)
            )
        }
    }

    private func play(_ channel: Channel) {
        store.markChannelWatched(channel)
        player.play(store.playbackItem(for: channel))
    }
}

struct ChannelRow: View {
    @EnvironmentObject private var store: AppStore
    let channel: Channel

    var body: some View {
        HStack(spacing: 12) {
            LogoImage(urlString: channel.logoURL, size: 62)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(channel.name).font(.headline).lineLimit(1)
                    if channel.favorite { Image(systemName: "heart.fill").foregroundStyle(.red).font(.caption) }
                    if channel.hasArchive { Image(systemName: "clock.arrow.circlepath").foregroundStyle(.blue).font(.caption) }
                }
                let nowNext = store.nowNext(for: channel)
                if let now = nowNext.now {
                    Text(now.title).font(.subheadline).lineLimit(1)
                    ProgressBar(fraction: progress(now))
                    if let next = nowNext.next {
                        Text("Danach: \(next.title)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Text(store.categoryName(for: channel.categoryID))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            BadgeRow(badges: channel.name.qualityBadges)
        }
        .padding(.vertical, 4)
    }

    private func progress(_ program: EpgProgram) -> Double {
        let total = program.end.timeIntervalSince(program.start)
        guard total > 0 else { return 0 }
        return Date().timeIntervalSince(program.start) / total
    }
}

struct CatchupView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    let channel: Channel

    var body: some View {
        List(programs) { program in
            Button {
                play(program)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(program.title).font(.headline)
                    Text("\(program.start.formatted(date: .abbreviated, time: .shortened)) – \(program.end.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let description = program.description {
                        Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
        .navigationTitle("Archiv: \(channel.name)")
        .overlay {
            if programs.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath", title: "Kein Archiv geladen", message: "Sobald EPG-Daten vorhanden sind, erscheinen hier Sendungen der letzten \(channel.catchupDays) Tage.")
            }
        }
    }

    private var programs: [EpgProgram] {
        let earliest = Date().addingTimeInterval(-TimeInterval(channel.catchupDays) * 86_400)
        return store.epgPrograms.filter {
            ($0.channelKey == channel.epgKey || $0.channelKey.normalizedMatchKey == channel.epgKey.normalizedMatchKey) &&
            $0.end >= earliest && $0.start <= Date()
        }.sorted { $0.start > $1.start }
    }

    private func play(_ program: EpgProgram) {
        let url = catchupURL(streamURL: channel.streamURL, start: program.start, end: program.end, type: channel.catchupType, source: channel.catchupSource)
        player.play(PlaybackItem(
            id: "\(channel.id)-catchup-\(program.id)",
            title: program.title,
            subtitle: channel.name,
            streamURL: url,
            accountID: channel.accountID,
            contentKey: "catchup:\(program.id)",
            startPosition: 0,
            isLive: false,
            headers: channel.headers
        ))
    }
}

struct GuideView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.guevenReduceEffects) private var reduceEffects
    @EnvironmentObject private var player: PlaybackManager
    @State private var selectedDate = Date()
    private let hourWidth: CGFloat = 145
    private let rowHeight: CGFloat = 76
    private let channelWidth: CGFloat = 136

    var body: some View {
        VStack(spacing: 0) {
            #if os(tvOS)
            HStack {
                Button("Vorheriger Tag") { selectedDate = Calendar.current.date(byAdding: .day, value: -1, to: selectedDate) ?? selectedDate }
                Text(selectedDate.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                Button("Nächster Tag") { selectedDate = Calendar.current.date(byAdding: .day, value: 1, to: selectedDate) ?? selectedDate }
            }
            .padding()
            #else
            DatePicker("Tag", selection: $selectedDate, displayedComponents: .date)
                .datePickerStyle(.compact)
                .labelsHidden()
                .padding()
            #endif
            if rows.isEmpty {
                EmptyState(icon: "calendar", title: "Kein Guide verfügbar", message: "Lade EPG-Daten über den Zugang oder eine XMLTV-Adresse.")
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 0) {
                        channelColumn
                        timelineScroller
                    }
                }
            }
        }
        .navigationTitle("TV-Guide")
        .toolbar {
            Button("EPG laden") {
                Task {
                    do { try await store.importEPGFromActiveXtream() }
                    catch { store.lastError = error.localizedDescription }
                }
            }
            .accessibilityLabel("EPG laden")
        }
    }

    private var channelColumn: some View {
        VStack(spacing: 0) {
            Text("Sender")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: channelWidth, height: 28, alignment: .leading)
                .padding(.leading, 8)
            ForEach(rows, id: \.channel.id) { row in
                HStack(spacing: 7) {
                    LogoImage(urlString: row.channel.logoURL, size: 40)
                    Text(row.channel.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.78)
                }
                .frame(width: channelWidth, height: rowHeight, alignment: .leading)
                .padding(.horizontal, 6)
                .background(Brand.panel)
                .overlay(alignment: .trailing) {
                    Rectangle().fill(.primary.opacity(0.08)).frame(width: 1)
                }
            }
        }
    }

    private var timelineScroller: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        timelineHeader
                        ForEach(rows, id: \.channel.id) { row in
                            timelineRow(row.channel, row.programs)
                        }
                    }
                    if Calendar.current.isDateInToday(selectedDate) {
                        Rectangle()
                            .fill(Color.red)
                            .frame(width: 2, height: 28 + rowHeight * CGFloat(rows.count))
                            .offset(x: xOffset(for: Date()))
                    }
                }
            }
            .onAppear { scrollToRelevantHour(proxy) }
            .onChange(of: selectedDate) { _, _ in scrollToRelevantHour(proxy) }
        }
    }

    private var rows: [(channel: Channel, programs: [EpgProgram])] {
        store.guideRows(for: selectedDate)
    }

    private var dayStart: Date { Calendar.current.startOfDay(for: selectedDate) }
    private var dayEnd: Date { Calendar.current.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400) }

    private var timelineHeader: some View {
        HStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text("\(hour):00")
                    .font(.caption2.weight(.semibold))
                    .frame(width: hourWidth, height: 28, alignment: .leading)
                    .padding(.leading, 5)
                    .foregroundStyle(.secondary)
                    .id("hour-\(hour)")
            }
        }
        .frame(width: hourWidth * 24, alignment: .leading)
        .background(Brand.panel)
    }

    private func timelineRow(_ channel: Channel, _ programs: [EpgProgram]) -> some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Brand.panel.opacity(0.28))
                .frame(width: hourWidth * 24, height: rowHeight)
            Rectangle()
                .fill(.primary.opacity(0.06))
                .frame(width: hourWidth * 24, height: 1)
                .offset(y: rowHeight - 1)
            ForEach(programs) { program in
                programBlock(channel: channel, program: program)
            }
        }
        .frame(width: hourWidth * 24, height: rowHeight)
    }

    private func programBlock(channel: Channel, program: EpgProgram) -> some View {
        Button {
            if program.isLive {
                player.play(store.playbackItem(for: channel))
            } else if channel.hasArchive && program.end < Date() {
                player.play(PlaybackItem(id: program.id, title: program.title, subtitle: channel.name, streamURL: catchupURL(streamURL: channel.streamURL, start: program.start, end: program.end, type: channel.catchupType, source: channel.catchupSource), accountID: channel.accountID, contentKey: "catchup:\(program.id)", headers: channel.headers))
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(program.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                Text("\(program.start.formatted(date: .omitted, time: .shortened))–\(program.end.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .opacity(0.76)
            }
            .foregroundStyle(program.isLive ? Color.white : Color.primary)
            .padding(7)
            .frame(width: width(for: program), height: rowHeight - 8, alignment: .topLeading)
            .background(program.isLive ? Color.red.opacity(0.78) : Brand.panelLight, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(GuevenCardButtonStyle())
        .offset(x: xOffset(for: clampedStart(program)), y: 4)
    }

    private func clampedStart(_ program: EpgProgram) -> Date {
        max(program.start, dayStart)
    }

    private func xOffset(for date: Date) -> CGFloat {
        min(max(CGFloat(date.timeIntervalSince(dayStart) / 3600), 0), 24) * hourWidth
    }

    private func width(for program: EpgProgram) -> CGFloat {
        let start = clampedStart(program)
        let end = min(program.end, dayEnd)
        return max(72, CGFloat(end.timeIntervalSince(start) / 3600) * hourWidth - 5)
    }

    private func scrollToRelevantHour(_ proxy: ScrollViewProxy) {
        let hour: Int
        if Calendar.current.isDateInToday(selectedDate) {
            hour = max(0, Calendar.current.component(.hour, from: Date()) - 1)
        } else {
            hour = 18
        }
        DispatchQueue.main.async {
            if reduceEffects {
                proxy.scrollTo("hour-\(hour)", anchor: .leading)
            } else {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo("hour-\(hour)", anchor: .leading)
                }
            }
        }
    }
}

struct CategoryUnlockView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @Environment(\.dismiss) private var dismiss
    let category: MediaCategory
    let unlocked: () -> Void
    @State private var pin = ""
    @State private var failed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(accent.gradient)
                Text("„\(category.name)“ ist gesperrt")
                    .font(.title3.weight(.bold))
                SecureField("PIN", text: $pin)
                    .keyboardType(.numberPad)
                    .compatibleRoundedTextField()
                    .frame(maxWidth: 240)
                if failed { Text("PIN ist falsch").foregroundStyle(.red) }
                Button("Entsperren") {
                    if store.unlock(with: pin) {
                        unlocked()
                        dismiss()
                    } else {
                        failed = true
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(accent.primary)
                .foregroundStyle(.black)
            }
            .padding()
            .navigationTitle("Kategorie gesperrt")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        }
        .presentationDetents([.height(360)])
    }
}


struct MosaicView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var player: PlaybackManager
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: [String] = []
    @State private var audioChannelID: String?

    private var candidates: [Channel] {
        let favorites = store.visibleChannels.filter(\.favorite)
        let rest = store.visibleChannels.filter { !$0.favorite }
        return Array((favorites + rest).prefix(24))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                HStack {
                    Button { dismiss() } label: { Label("Zurück", systemImage: "chevron.left") }
                    Spacer()
                    Text("Live-Mosaik").font(.headline)
                    Spacer()
                    Text("\(selectedIDs.count) Sender").foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(selectedIDs, id: \.self) { id in
                        if let channel = store.visibleChannels.first(where: { $0.id == id }) {
                            MosaicChannelTile(channel: channel,
                                              channels: candidates,
                                              isAudio: audioChannelID == channel.id,
                                              selectChannel: { replacement in replace(id, with: replacement.id) },
                                              toggleAudio: { audioChannelID = audioChannelID == channel.id ? nil : channel.id },
                                              openFullscreen: { player.play(store.playbackItem(for: channel)); dismiss() })
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
        .onAppear {
            if selectedIDs.isEmpty {
                selectedIDs = Array(candidates.prefix(4).map(\.id))
                audioChannelID = selectedIDs.first
            }
        }
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
    }

    private func replace(_ oldID: String, with newID: String) {
        guard let index = selectedIDs.firstIndex(of: oldID), !selectedIDs.contains(newID) else { return }
        selectedIDs[index] = newID
    }
}

struct MosaicChannelTile: View {
    @EnvironmentObject private var store: AppStore
    let channel: Channel
    let channels: [Channel]
    let isAudio: Bool
    let selectChannel: (Channel) -> Void
    let toggleAudio: () -> Void
    let openFullscreen: () -> Void
    @State private var tilePlayer: AVPlayer?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            PlayerSurface(player: tilePlayer, gravity: .resizeAspectFill)
                .aspectRatio(16/9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(isAudio ? Brand.yellow : .white.opacity(0.12), lineWidth: isAudio ? 3 : 1))
            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .allowsHitTesting(false)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name).font(.caption.weight(.bold)).lineLimit(1)
                    if let now = store.nowNext(for: channel).now {
                        Text(now.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Menu {
                    ForEach(channels) { option in
                        Button(option.name) { selectChannel(option) }
                    }
                } label: { Image(systemName: "rectangle.grid.1x2") }
                    .accessibilityLabel("Sender für Mosaik-Kachel wählen")
                Button(action: toggleAudio) {
                    Image(systemName: isAudio ? "speaker.wave.2.fill" : "speaker.slash")
                }
                .accessibilityLabel(isAudio ? "Ton dieser Kachel stummschalten" : "Ton dieser Kachel aktivieren")
                Button(action: openFullscreen) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right.rectangle")
                }
                .accessibilityLabel("Vollbild öffnen")
            }
            .padding(10)
            .foregroundStyle(.white)
        }
        .task(id: channel.id) {
            tilePlayer?.pause()
            tilePlayer = nil
            guard let source = store.playbackURL(for: channel.streamURL, accountID: channel.accountID) else { return }
            let headers = channel.headers.merging(source.headers) { current, _ in current }
            let options = headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
            let item = AVPlayerItem(asset: AVURLAsset(url: source.url, options: options))
            item.preferredForwardBufferDuration = 2
            let avPlayer = AVPlayer(playerItem: item)
            avPlayer.automaticallyWaitsToMinimizeStalling = true
            avPlayer.isMuted = !isAudio
            avPlayer.play()
            tilePlayer = avPlayer
        }
        .onChange(of: isAudio) { _, value in tilePlayer?.isMuted = !value }
        .onDisappear {
            tilePlayer?.pause()
            tilePlayer = nil
        }
    }
}
