import AppKit
import Security
import Sparkle

final class AutomaticUpdateDriver: SPUStandardUserDriver {
    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(.install)
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(.install)
    }

    override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        fputs("Sparkle: \(error)\n", stderr)
        acknowledgement()
        exit(1)
    }
}

func requireSuccess(_ status: OSStatus, _ operation: String) {
    guard status == errSecSuccess else {
        fputs("\(operation): OSStatus \(status)\n", stderr)
        exit(1)
    }
}

let bundle = Bundle.main
let keychainPath = bundle.object(forInfoDictionaryKey: "TestKeychainPath") as! String
let markerPath = bundle.object(forInfoDictionaryKey: "TestMarkerPath") as! String
let readOnly = CommandLine.arguments.contains("--read-only")
let marker = URL(fileURLWithPath: markerPath)
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrAccount as String: "update-probe",
    kSecAttrService as String: bundle.bundleIdentifier!,
]
let expected = Data("synthetic TableScribe token".utf8)

// A successful read must come from the original ACL. A prompt fails the test.
requireSuccess(SecKeychainSetUserInteractionAllowed(false), "disable Keychain prompts")
var reference: SecKeychain?
requireSuccess(SecKeychainOpen(keychainPath, &reference), "open test Keychain")
let keychain = reference!

if bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "2" || readOnly {
    var attributes: [String: Any] = query
    attributes[kSecMatchSearchList as String] = [keychain]
    attributes[kSecReturnData as String] = true
    attributes[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(attributes as CFDictionary, &result)
    if readOnly {
        // The negative control uses an ad-hoc signature and must not read the item.
        exit(status == errSecInteractionNotAllowed || status == errSecAuthFailed ? 0 : 1)
    }
    requireSuccess(status, "read the original item")
    guard result as? Data == expected else { exit(1) }
    try Data("read without prompting".utf8).write(to: marker, options: .atomic)
    exit(0)
}

var item: [String: Any] = query
item[kSecUseKeychain as String] = keychain
item[kSecValueData as String] = expected
item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
requireSuccess(SecItemAdd(item as CFDictionary, nil), "create the test item")
let application = NSApplication.shared
let driver = AutomaticUpdateDriver(hostBundle: bundle, delegate: nil)
let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: nil)
try updater.start()
updater.checkForUpdates()
application.run()
