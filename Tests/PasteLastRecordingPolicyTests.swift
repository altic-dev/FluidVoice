@main
enum PasteLastRecordingPolicyTests {
    static func main() {
        let cases: [(name: String, trigger: PasteLastRecordingPolicy.Trigger, isRecording: Bool, expected: PasteLastRecordingPolicy.Decision)] = [
            ("overlay menu while recording stops the recording and inserts", .overlayMenu, true, .stopRecordingThenInsert),
            ("overlay menu while idle inserts", .overlayMenu, false, .insert),
            ("hotkey while recording is ignored", .hotkey, true, .skip),
            ("hotkey while idle inserts", .hotkey, false, .insert),
        ]
        for test in cases {
            let decision = PasteLastRecordingPolicy.decision(trigger: test.trigger, isRecording: test.isRecording)
            precondition(decision == test.expected, "\(test.name): expected \(test.expected), got \(decision)")
        }
        print("PASS: paste last recording policy")
    }
}
