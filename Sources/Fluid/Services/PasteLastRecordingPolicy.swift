/// Decides what "Insert Last" does when a recording is active.
enum PasteLastRecordingPolicy {
    enum Trigger {
        case hotkey
        case overlayMenu
    }

    enum Decision: Equatable {
        case insert
        case stopRecordingThenInsert
        case skip
    }

    static func decision(trigger: Trigger, isRecording: Bool, isStopInFlight: Bool) -> Decision {
        // A normal stop already owns the recording and will deliver its transcript,
        // so inserting too would paste twice.
        guard !isStopInFlight else { return .skip }
        guard isRecording else { return .insert }
        switch trigger {
        // Re-pasting mid-recording from the hotkey would be surprising.
        case .hotkey:
            return .skip
        // The overlay menu is only reachable while the overlay shows a recording, so
        // skipping here would make the row a no-op. Match the menu's other history actions,
        // which discard the recording first.
        case .overlayMenu:
            return .stopRecordingThenInsert
        }
    }
}
