import XCTest
@testable import CoreModels

/// Covers the per-profile "show preview while scrubbing" toggle on
/// `PlaybackSettings`: it defaults to ON, round-trips per profile, and an older
/// payload written before the field existed still decodes to ON.
final class ScrubPreviewSettingsTests: XCTestCase {

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "ScrubPreviewSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    func testDefaultIsPreviewOn() {
        XCTAssertTrue(PlaybackSettings.default.scrubPreviewEnabled,
                      "The preview window is on by default")
    }

    func testRoundTripsFlag() {
        let (defaults, _) = makeDefaults()
        let store = PlaybackSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.scrubPreviewEnabled = false
        store.save(settings)
        XCTAssertFalse(store.load().scrubPreviewEnabled)
        XCTAssertTrue(store.load().volumeBrightnessGestures, "Unrelated fields stay intact")
    }

    func testLegacyPayloadWithoutFieldDecodesToOn() throws {
        let (defaults, _) = makeDefaults()
        let key = SettingsKey.scoped("com.plozz.playbackSettings", namespace: nil)
        let legacy = try JSONSerialization.data(
            withJSONObject: ["skipIntros": "on", "volumeBrightnessGestures": false]
        )
        defaults.set(legacy, forKey: key)

        let store = PlaybackSettingsStore(defaults: defaults)
        let loaded = store.load()
        XCTAssertEqual(loaded.skipIntros, .on)
        XCTAssertFalse(loaded.volumeBrightnessGestures, "Existing fields still decode")
        XCTAssertTrue(loaded.scrubPreviewEnabled,
                      "A missing field must default to ON so upgrades keep the preview")
    }

    func testPerProfileNamespacingIsIndependent() {
        let (defaults, _) = makeDefaults()
        let primary = PlaybackSettingsStore(defaults: defaults, namespace: nil)
        let guest = PlaybackSettingsStore(defaults: defaults, namespace: "guest-profile")

        var off = PlaybackSettings.default
        off.scrubPreviewEnabled = false
        guest.save(off)

        XCTAssertFalse(guest.load().scrubPreviewEnabled)
        XCTAssertTrue(primary.load().scrubPreviewEnabled)
    }
}
