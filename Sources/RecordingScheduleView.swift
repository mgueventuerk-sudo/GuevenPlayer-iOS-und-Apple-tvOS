import SwiftUI
import Combine
import AVFoundation

struct RecordingScheduleView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let channel: Channel
    @State private var startOffsetMinutes = 5
    @State private var durationMinutes = 60

    private var startDate: Date { Date().addingTimeInterval(TimeInterval(startOffsetMinutes * 60)) }
    private var endDate: Date { startDate.addingTimeInterval(TimeInterval(durationMinutes * 60)) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Sender") {
                    Text(channel.name)
                }
                Section("Zeitplan") {
                    CompatibleStepper("Start in \(startOffsetMinutes) Minuten", value: $startOffsetMinutes, in: 1...(7 * 24 * 60), step: 5)
                    CompatibleStepper("Dauer: \(durationMinutes) Minuten", value: $durationMinutes, in: 5...360, step: 5)
                    Text("\(startDate.formatted(date: .abbreviated, time: .shortened)) – \(endDate.formatted(date: .omitted, time: .shortened))")
                        .font(.tvSmall)
                        .foregroundStyle(Color.dimText)
                }
            }
            .navigationTitle("Aufnahme planen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Planen") {
                        store.scheduleRecording(title: channel.name, channelName: channel.name, sourceURL: channel.streamURL, start: startDate, end: endDate)
                        dismiss()
                    }
                }
            }
        }
    }
}
