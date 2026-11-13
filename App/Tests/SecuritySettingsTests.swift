import AppKit
import SwiftwardenCore
import XCTest

final class SecuritySettingsTests: AppTestCase {
    let password = "master-pw"
    let userKey = SymmetricCryptoKey.generate()

    func signIn() throws {
        let kdf = KdfConfig(type: 0, iterations: 5000)
        let mk = try KeyDerivation.masterKey(password: password, email: "a@b.c", kdf: kdf)
        let acc = StoredAccount(userId: "u-test", email: "a@b.c", env: .selfHosted("http://127.0.0.1:9"), kdf: kdf,
                                protectedUserKey: try KeyDerivation.protectUserKey(userKey, with: mk))
        model.account = acc
        Store.save(acc)
        model.service = VaultService(api: APIClient(env: acc.env, deviceId: "d"), keys: KeyRing(userKey: userKey))
        model.phase = .unlocked
    }

    func testEachLockTriggerFollowsItsSetting() {
        let defaults: [LockTrigger: Bool] = [.sleep: true, .screenLock: true, .screensaver: false, .userSwitch: true, .windowClosed: false]
        for t in LockTrigger.allCases {
            model.phase = .unlocked
            model.lock(on: t)
            XCTAssertEqual(model.phase == .locked, defaults[t], "default for \(t)")
            model.phase = .unlocked
            Prefs.d.set(!defaults[t]!, forKey: t.pref)
            model.lock(on: t)
            XCTAssertEqual(model.phase == .locked, !defaults[t]!, "changed setting for \(t)")
        }
    }

    func testClosingTheWindowLocksWhenAsked() {
        model.windowVisible = true
        model.phase = .unlocked
        model.windowVisible = false
        XCTAssertEqual(model.phase, .unlocked)
        model.windowVisible = true
        Prefs.d.set(true, forKey: Prefs.lockOnWindowClose)
        model.windowVisible = false
        XCTAssertEqual(model.phase, .locked)
        model.windowVisible = true
    }

    func testMasterPasswordEveryFewDaysPausesThePIN() async throws {
        try signIn()
        try await model.setPIN("4711", requireMasterOnRestart: false)
        Prefs.d.set(7, forKey: Prefs.requireMasterDays)
        XCTAssertFalse(model.masterPasswordDue, "no record yet: not due")
        Prefs.d.set(Date().addingTimeInterval(-6 * 86400), forKey: Prefs.lastMasterUnlock)
        XCTAssertFalse(model.masterPasswordDue)
        model.lock()
        try await model.unlock(pin: "4711")
        XCTAssertEqual(model.phase, .unlocked)

        Prefs.d.set(Date().addingTimeInterval(-8 * 86400), forKey: Prefs.lastMasterUnlock)
        XCTAssertTrue(model.masterPasswordDue)
        model.lock()
        await assertThrows(try await model.unlock(pin: "4711"))
        XCTAssertEqual(model.phase, .locked)
        XCTAssertEqual(model.pinAttemptsLeft, 5, "a paused PIN doesn't count as a wrong attempt")
        XCTAssertNotNil(model.unlockNotice)
        let bio = await model.unlockWithBiometrics()
        XCTAssertFalse(bio)

        try await model.unlock(password: password)
        XCTAssertFalse(model.masterPasswordDue)
        model.lock()
        try await model.unlock(pin: "4711")
        XCTAssertEqual(model.phase, .unlocked)
        Prefs.d.set(0, forKey: Prefs.requireMasterDays)
        Prefs.d.set(Date.distantPast, forKey: Prefs.lastMasterUnlock)
        XCTAssertFalse(model.masterPasswordDue)
    }

    func testTouchIDBeforePasswordsHonorsItsInterval() {
        let reveal = Prefs.authBeforeReveal, fill = Prefs.authBeforeFill
        XCTAssertFalse(model.secretAuthDue(reveal), "off by default")
        Prefs.d.set(-1, forKey: Prefs.secretAuthMinutes)
        XCTAssertTrue(model.secretAuthDue(reveal))
        XCTAssertFalse(model.secretAuthDue(fill), "filling is a separate choice")
        model.lastSecretAuth = Date()
        XCTAssertTrue(model.secretAuthDue(reveal), "every time means every time")
        Prefs.d.set(5, forKey: Prefs.secretAuthMinutes)
        XCTAssertFalse(model.secretAuthDue(reveal))
        model.lastSecretAuth = Date().addingTimeInterval(-301)
        XCTAssertTrue(model.secretAuthDue(reveal))
        Prefs.d.set(true, forKey: fill)
        XCTAssertTrue(model.secretAuthDue(fill))

        var plain = item("p", "Plain", pw: "x")
        XCTAssertTrue(model.needsConfirmation(plain))
        model.lastSecretAuth = Date()
        XCTAssertFalse(model.needsConfirmation(plain))
        plain.reprompt = 1
        XCTAssertTrue(model.needsConfirmation(plain), "re-prompt items still want the master password")
        model.phase = .unlocked
        model.lock()
        XCTAssertNil(model.lastSecretAuth, "locking forgets the last Touch ID")
    }

    func testSyncInterval() {
        let now = Date()
        model.lastAutoSync = now.addingTimeInterval(-200)
        XCTAssertFalse(model.autoSyncDue(now))
        model.lastAutoSync = now.addingTimeInterval(-300)
        XCTAssertTrue(model.autoSyncDue(now))
        Prefs.d.set(60, forKey: Prefs.syncMinutes)
        XCTAssertFalse(model.autoSyncDue(now))
        Prefs.d.set(0, forKey: Prefs.syncMinutes)
        model.lastAutoSync = .distantPast
        XCTAssertFalse(model.autoSyncDue(now))
    }

    func testAutofillCanSkipWebsitesOrApps() {
        let safari = "com.apple.Safari", finder = "com.apple.finder"
        XCTAssertTrue(AutofillPolicy.allows(safari) && AutofillPolicy.allows(finder))
        Prefs.d.set("apps", forKey: Prefs.autofillTargets)
        XCTAssertFalse(AutofillPolicy.allows(safari))
        XCTAssertTrue(AutofillPolicy.allows(finder))
        XCTAssertTrue(AutofillPolicy.allowsApp(safari), "agent sign-in has its own switch")
        Prefs.d.set("websites", forKey: Prefs.autofillTargets)
        XCTAssertTrue(AutofillPolicy.allows(safari))
        XCTAssertFalse(AutofillPolicy.allows(finder))
        AutofillPolicy.scope = .except
        AutofillPolicy.denied = [AppEntry(bundleId: safari, name: "Safari")]
        XCTAssertFalse(AutofillPolicy.allows(safari), "both rules apply")
    }

    func testCardIdentityAndHTTPRules() {
        XCTAssertTrue(AutofillController.kindAllowed(.cardNumber))
        Prefs.d.set(false, forKey: Prefs.autofillCards)
        XCTAssertFalse(AutofillController.kindAllowed(.cardNumber))
        XCTAssertTrue(AutofillController.kindAllowed(.postalCode))
        Prefs.d.set(false, forKey: Prefs.autofillIdentities)
        XCTAssertFalse(AutofillController.kindAllowed(.postalCode))
        XCTAssertTrue(AutofillController.kindAllowed(.password))

        let login = item("l", "Site", pw: "x")
        XCTAssertFalse(AutofillController.blockedAsInsecure(login, url: "http://example.com/login"), "off by default")
        Prefs.d.set(true, forKey: Prefs.autofillBlockHTTP)
        XCTAssertTrue(AutofillController.blockedAsInsecure(login, url: "http://example.com/login"))
        XCTAssertFalse(AutofillController.blockedAsInsecure(login, url: "https://example.com/login"))
        XCTAssertFalse(AutofillController.blockedAsInsecure(login, url: "http://localhost:3000"))
        XCTAssertFalse(AutofillController.blockedAsInsecure(login, url: nil), "native apps have no page address")
        XCTAssertFalse(AutofillController.blockedAsInsecure(item("c", "Card", type: .card), url: "http://shop.example"))
    }
}
