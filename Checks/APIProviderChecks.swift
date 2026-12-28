import Foundation
import OnlookSwitchCore

func checkAPIProvider() throws {
    for address in ["http://example.com", "https://user@host", "http://localhost.example.com", "https://host/?key=123", "https://host/v1/responses", "https://host/#fragment"] {
        precondition((try? APIEndpoint(address: address, key: "test", localOnly: false)) == nil)
    }
    precondition((try? APIEndpoint(address: "https://example.com", key: "test", localOnly: true)) == nil)
    precondition((try? APIEndpoint(address: "https://example.com", key: "a\nb", localOnly: false)) == nil)
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let endpoint = try APIEndpoint(address: "http://127.0.0.1:55546/", key: "synthetic-secret", localOnly: true)
    precondition(endpoint.url.absoluteString == "http://127.0.0.1:55546/v1")
    precondition((try? endpoint.install(model: "x\"\nfoo", under: root)) == nil)
    let instance = try endpoint.install(model: "test-model", under: root)
    let saved = APIProfile.saved(in: root)
    precondition(saved.count == 1 && saved[0].id == instance.id)
    _ = try saved[0].validated()
    let auth = instance.home.appending(path: "auth.json")
    let original = try Data(contentsOf: auth)
    for invalid in ["{}", "broken", #"{"OPENAI_API_KEY":""}"#, #"{"OPENAI_API_KEY":"synthetic","tokens":{}}"#] {
        try Data(invalid.utf8).write(to: auth)
        precondition((try? instance.validated()) == nil)
    }
    try original.write(to: auth)
    _ = try instance.validated()
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: auth.path)
    precondition((try? instance.validated()) == nil)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: auth.path)
    let config = instance.home.appending(path: "config.toml")
    let text = try String(contentsOf: config, encoding: .utf8)
    precondition(!text.contains("synthetic-secret"))
    try Data("changed".utf8).write(to: config)
    precondition((try? instance.validated()) == nil)
    print("API profile checks passed")
}
