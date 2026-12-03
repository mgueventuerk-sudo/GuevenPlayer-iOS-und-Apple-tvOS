import SwiftUI
import Combine
import AVFoundation

struct CategoryUnlockView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accentPalette) private var accent
    @Environment(\.dismiss) private var dismiss
    let category: MediaCategory
    let unlocked: () -> Void
    @State private var pin = ""
    @State private var failed = false
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockSeconds: Int {
        store.pinLockedUntil.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) } ?? 0
    }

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
                if lockSeconds > 0 {
                    Text("Zu viele Versuche. Erneut in \(lockSeconds) s.").font(.tvSmall).foregroundStyle(.orange)
                } else if failed { Text("PIN ist falsch").foregroundStyle(Brand.errorText) }
                Button("Entsperren") {
                    now = Date()
                    if store.unlock(with: pin) {
                        unlocked()
                        dismiss()
                    } else {
                        failed = true
                        pin = ""
                    }
                }
                .disabled(lockSeconds > 0)
                .buttonStyle(.borderedProminent)
                .tint(accent.primary)
                .foregroundStyle(.black)
            }
            .padding()
            .onReceive(tick) { now = $0 }
            .navigationTitle("Kategorie gesperrt")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } } }
        }
        .presentationDetents([.height(360)])
    }
}
