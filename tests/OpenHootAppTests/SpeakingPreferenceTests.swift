import OpenHootInterface
import Testing

struct SpeakingPreferenceTests {
    @Test func choicesOverrideThePreviousAllFieldsSwitch() {
        typealias Display = AppPreferences.SpeakingDisplay
        #expect(Display(choice: nil, liveText: false) == .voice)
        #expect(Display(choice: nil, liveText: true) == .bottom)
        #expect(Display(choice: "unknown", liveText: false) == .voice)
        #expect(Display(choice: "cursor", liveText: false) == .voice)
        #expect(Display(choice: "cursor", liveText: true) == .voice)
        for choice in Display.allCases {
            for previous in [true, false] {
                #expect(Display(choice: choice.rawValue, liveText: previous) == choice)
            }
        }
    }
}
