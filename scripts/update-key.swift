import CryptoKit
import Darwin
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
let generate = arguments.first == "--generate"
guard arguments.count == (generate ? 2 : 1), let path = arguments.last else {
    FileHandle.standardError.write(Data("Укажите файл ключа и при необходимости --generate.\n".utf8))
    exit(1)
}

let url = URL(fileURLWithPath: path)
if generate && !FileManager.default.fileExists(atPath: path) {
    umask(0o077)
    let key = Curve25519.Signing.PrivateKey()
    do {
        try Data(key.rawRepresentation.base64EncodedString().utf8).write(to: url, options: .withoutOverwriting)
    } catch CocoaError.fileWriteFileExists {
        // Another build generated the key first.
    }
}
let contents = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
guard let bytes = Data(base64Encoded: contents), [32, 64].contains(bytes.count) else {
    FileHandle.standardError.write(Data("Некорректный закрытый ключ Sparkle.\n".utf8))
    exit(1)
}
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: bytes.prefix(32))
print(key.publicKey.rawRepresentation.base64EncodedString())
