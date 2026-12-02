import Foundation

enum Prefs {
    static let timeoutMinutes = "vaultTimeoutMinutes"
    static let timeoutAction = "vaultTimeoutAction"
    static let lockOnSleep = "lockOnSleep"
    static let lockOnScreenLock = "lockOnScreenLock"
    static let biometricUnlock = "biometricUnlock"
    static let clearClipboard = "clearClipboardSeconds"
    static let showIcons = "showWebsiteIcons"
    static let autofillEnabled = "autofillEnabled"
    static let autofillSuggestions = "autofillSuggestions"
    static let fillMethod = "fillMethod"
    static let autoSubmit = "autofillSubmit"
    static let copyTotpAfterFill = "copyTotpAfterFill"
    static let hotkey = "autofillHotkey"
    static let menuBarIcon = "menuBarIcon"
    static let pinRequireMasterOnRestart = "pinRequireMasterOnRestart"
    static let defaultUriMatch = "defaultUriMatch"
    static let passwordOptions = "generatorPasswordOptions"
    static let passphraseOptions = "generatorPassphraseOptions"
    static let generatorType = "generatorType"
    static let usernameType = "generatorUsernameType"
    static let usernameEmail = "generatorUsernameEmail"
    static let usernameDomain = "generatorUsernameDomain"
    static let appearance = "appearance"
    static let lastServer = "lastServer"
    static let lastEmail = "lastEmail"
    static let detectCompromised = "detectCompromised"
    static let settingsTab = "settingsTab"
    static let lockOnScreensaver = "lockOnScreensaver"
    static let lockOnUserSwitch = "lockOnUserSwitch"
    static let lockOnWindowClose = "lockOnWindowClose"
    static let lockHotkey = "lockHotkey"
    static let requireMasterDays = "requireMasterDays"
    static let lastMasterUnlock = "lastMasterUnlock"
    static let autoPromptBiometric = "autoPromptBiometric"
    static let secretAuthMinutes = "secretAuthMinutes"
    static let authBeforeReveal = "authBeforeReveal"
    static let authBeforeFill = "authBeforeFill"
    static let hideFromCapture = "hideFromCapture"
    static let rememberEmail = "rememberEmail"
    static let syncMinutes = "syncMinutes"
    static let autofillTargets = "autofillTargets"
    static let autofillCards = "autofillCards"
    static let autofillIdentities = "autofillIdentities"
    static let autofillBlockHTTP = "autofillBlockHTTP"
    static let agentAccess = "agentAccess"
    static let agentFolder = "agentFolder"
    static let agentSessionHours = "agentSessionHours"
    static let agentAutoFolder = "agentAutoFolder"
    static let agentAutoSignIn = "agentAutoSignIn"
    static let agentAutoRun = "agentAutoRun"
    static let agentAskBeforeSave = "agentAskBeforeSave"
    static let agentShareSessions = "agentShareSessions"
    static let agentKeepOnLock = "agentKeepOnLock"
    static let agentRequireTouchID = "agentRequireTouchID"
    static let agentAllowReveal = "agentAllowReveal"

    static func register() {
        UserDefaults.standard.register(defaults: [
            timeoutMinutes: 15, timeoutAction: "lock", lockOnSleep: true, lockOnScreenLock: true, biometricUnlock: false,
            clearClipboard: 30, showIcons: true, autofillEnabled: true, autofillSuggestions: true, fillMethod: "type",
            autoSubmit: false, copyTotpAfterFill: true, hotkey: Flavor.isDev ? "optCmdL" : "cmdShiftL", menuBarIcon: true, pinRequireMasterOnRestart: false,
            defaultUriMatch: 0, detectCompromised: true, generatorType: "password", usernameType: "word", appearance: "system",
            lockOnScreensaver: false, lockOnUserSwitch: true, lockOnWindowClose: false, lockHotkey: "none", requireMasterDays: 0,
            autoPromptBiometric: true, secretAuthMinutes: 0, authBeforeReveal: true, authBeforeFill: false, hideFromCapture: false,
            rememberEmail: true, syncMinutes: 5, autofillTargets: "all", autofillCards: true, autofillIdentities: true, autofillBlockHTTP: false,
            agentAccess: false, agentSessionHours: 8, agentAutoSignIn: true, agentAutoRun: false, agentAskBeforeSave: true,
            agentShareSessions: false, agentKeepOnLock: false, agentRequireTouchID: true, agentAllowReveal: true,
        ])
    }

    static var d: UserDefaults { .standard }

    static func codable<T: Codable>(_ key: String, default v: T) -> T {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? v
    }

    static func setCodable(_ key: String, _ v: some Codable) {
        d.set(try? JSONEncoder().encode(v), forKey: key)
    }
}

