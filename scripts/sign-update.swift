// Signs release zips so installed copies only accept updates made by the key's owner.
//   swift scripts/sign-update.swift keygen       create the private key (once) and print the public key
//   swift scripts/sign-update.swift public       print the public key
//   swift scripts/sign-update.swift sign FILE    write FILE.sig
// The private key stays outside the project. Losing it means installed copies can't be updated any more.
import CryptoKit
import Foundation

func fail(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }
let fm = FileManager.default
let keyFile = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ComBeGone Signing/update-signing-key")

func loadKey() -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOf: keyFile, encoding: .utf8),
          let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { fail("No usable signing key at \(keyFile.path)") }
    return key
}
let args = CommandLine.arguments.dropFirst()
switch args.first {
case "keygen":
    if fm.fileExists(atPath: keyFile.path) { fail("A key already exists; not replacing it.") }
    try fm.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let key = Curve25519.Signing.PrivateKey()
    guard fm.createFile(atPath: keyFile.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                        attributes: [.posixPermissions: 0o600]) else { fail("Couldn't save the key.") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard args.count == 2, let path = args.last else { fail("usage: sign FILE") }
    let signature = try loadKey().signature(for: Data(contentsOf: URL(fileURLWithPath: path)))
    try signature.base64EncodedString().write(toFile: path + ".sig", atomically: true, encoding: .utf8)
    print("signed \(path)")
default:
    fail("usage: keygen | public | sign FILE")
}
