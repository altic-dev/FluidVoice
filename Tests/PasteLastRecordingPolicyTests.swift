@main
enum PasteLastRecordingPolicyTests {
    private struct Case {
        let name: String
        let trigger: PasteLastRecordingPolicy.Trigger
        let isRecording: Bool
        let isStopInFlight: Bool
        let expected: PasteLastRecordingPolicy.Decision
    }

    static func main() {
        let cases: [Case] = [
            .init(name: "overlay menu while recording stops the recording and inserts", trigger: .overlayMenu, isRecording: true, isStopInFlight: false, expected: .stopRecordingThenInsert),
            .init(name: "overlay menu while idle inserts", trigger: .overlayMenu, isRecording: false, isStopInFlight: false, expected: .insert),
            .init(name: "hotkey while recording is ignored", trigger: .hotkey, isRecording: true, isStopInFlight: false, expected: .skip),
            .init(name: "hotkey while idle inserts", trigger: .hotkey, isRecording: false, isStopInFlight: false, expected: .insert),
            .init(name: "overlay menu during an in-flight stop is ignored", trigger: .overlayMenu, isRecording: true, isStopInFlight: true, expected: .skip),
            .init(name: "overlay menu after capture ended but before delivery is ignored", trigger: .overlayMenu, isRecording: false, isStopInFlight: true, expected: .skip),
            .init(name: "hotkey after capture ended but before delivery is ignored", trigger: .hotkey, isRecording: false, isStopInFlight: true, expected: .skip),
        ]
        for test in cases {
            let decision = PasteLastRecordingPolicy.decision(
                trigger: test.trigger,
                isRecording: test.isRecording,
                isStopInFlight: test.isStopInFlight
            )
            precondition(decision == test.expected, "\(test.name): expected \(test.expected), got \(decision)")
        }
        print("PASS: paste last recording policy")
    }
}
