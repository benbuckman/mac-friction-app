import SwiftUI

/// Says that Settings are locked, and until when. They lock from 1 hour before a block until
/// its dimming ends, so the dimming can't be turned down or the calendar switched to dodge it.
struct LockBanner: View {
    @ObservedObject var engine: BlockEngine

    var body: some View {
        if let until = engine.lockedUntil {
            Label("Locked until \(until.formatted(date: .omitted, time: .shortened)), during a block and the hour before it.",
                  systemImage: "lock.fill")
                .font(.callout.bold())
                .foregroundStyle(.orange)
        }
    }
}
