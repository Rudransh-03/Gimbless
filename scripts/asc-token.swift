// Prints a 15-minute App Store Connect API JWT (ES256).
// Usage: swift scripts/asc-token.swift <KEY_ID> <ISSUER_ID> <path/to/AuthKey_XXXX.p8>
import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count == 4 else { FileHandle.standardError.write("usage: asc-token KEY_ID ISSUER_ID KEY_PATH\n".data(using: .utf8)!); exit(2) }
let pem = try String(contentsOfFile: args[3], encoding: .utf8)
let key = try P256.Signing.PrivateKey(pemRepresentation: pem)

func b64url(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
let now = Int(Date().timeIntervalSince1970)
let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": args[1], "typ": "JWT"])
let payload = try JSONSerialization.data(withJSONObject: ["iss": args[2], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"])
let input = b64url(header) + "." + b64url(payload)
let sig = try key.signature(for: Data(input.utf8)).rawRepresentation
print(input + "." + b64url(sig))
