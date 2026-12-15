import CryptoKit
import Foundation

// Verify the archive against the distribution key trusted by earlier clients.
let arguments = CommandLine.arguments
guard arguments.count == 4, let key = Data(base64Encoded: arguments[1]),
    let signature = Data(base64Encoded: arguments[2]),
    let archive = FileManager.default.contents(atPath: arguments[3])
else {
    FileHandle.standardError.write(
        Data("Usage: verify-update-signature.swift <public-key> <signature> <archive>\n".utf8))
    exit(2)
}
guard let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
    publicKey.isValidSignature(signature, for: archive)
else {
    FileHandle.standardError.write(
        Data("Update signature does not match the release public key\n".utf8))
    exit(1)
}
print("Update signature matches the release public key")
