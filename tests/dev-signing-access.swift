import Foundation
import Security

// Inspect only the disposable keychain passed by dev-signing.sh. Tests never authorize a UI prompt.
func require(_ condition: Bool, _ message: String) {
    guard condition else {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

require(SecKeychainSetUserInteractionAllowed(false) == errSecSuccess, "Could not disable Keychain UI")
var keychain: SecKeychain?
require(SecKeychainOpen(CommandLine.arguments[1], &keychain) == errSecSuccess, "Could not open test keychain")
let query: [CFString: Any] = [
    kSecMatchSearchList: [keychain!], kSecClass: kSecClassKey,
    kSecAttrKeyClass: kSecAttrKeyClassPrivate, kSecReturnRef: true,
]
var item: CFTypeRef?
require(SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, "Missing test private key")
let key = item as! SecKey
let attributes = SecKeyCopyAttributes(key) as NSDictionary?
require(attributes?[kSecAttrIsExtractable] as? Bool == false, "Private key must be non-extractable")

var error: Unmanaged<CFError>?
let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("fixture".utf8) as CFData, &error)
let status = error.map { CFErrorGetCode($0.takeRetainedValue()) }
require(
    signature == nil && (status == Int(errSecInteractionNotAllowed) || status == Int(errSecAuthFailed)),
    "Expected Keychain to deny signing without consent")
