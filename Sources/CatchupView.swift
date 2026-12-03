import SwiftUI
import Combine
import AVFoundation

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
                        .font(.tvSmall)
                        .foregroundStyle(Color.dimText)
                    if let description = program.description {
                        Text(description).font(.tvSmall).foregroundStyle(Color.dimText).lineLimit(2)
                    }
                }
            }
        }
        .navigationTitle("Archiv: \(channel.name)")
        .tvHideNavigationBar()
        .overlay {
            if programs.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath", title: "Kein Archiv geladen", message: "Sobald EPG-Daten vorhanden sind, erscheinen hier Sendungen der letzten \(channel.catchupDays) Tage.")
            }
        }
    }

    private var programs: [EpgProgram] {
        let earliest = Date().addingTimeInterval(-TimeInterval(channel.catchupDays) * 86_400)
        return store.programs(for: channel)
            .filter { $0.end >= earliest && $0.start <= Date() }
            .sorted { $0.start > $1.start }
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
