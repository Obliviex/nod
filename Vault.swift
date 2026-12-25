import CryptoKit
import Foundation
import LocalAuthentication
import OpenDirectory

struct Person: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var on = true
    /// Fingerprints of the face (512 numbers each). Never pictures.
    var samples: [[Float]]
    /// Which face model made them. Numbers from different models can't be compared.
    var model: String? = Person.current
    static let current = "auraface-1"
    var outdated: Bool { model != Person.current }
}

struct Problem: LocalizedError { let text: String; var errorDescription: String? { text } }

/// Faces and the Mac password, locked with a random key. That key is itself locked by one that lives in the
/// Mac's Secure Enclave, which only answers after Touch ID or the Mac's password.
@MainActor
final class Vault: ObservableObject {
    @Published private(set) var isOpen = false
    @Published private(set) var people: [Person] = []
    @Published private(set) var hasPassword = false
    private(set) var lastUsed = Date()
    private var key: SymmetricKey?
    private let folder: URL

    private struct Lock: Codable { let enclaveKey, publicKey, sealedKey: Data }
    private var lockFile: URL { folder.appendingPathComponent("lock.json") }
    private var peopleFile: URL { folder.appendingPathComponent("people.sealed") }
    private var passwordFile: URL { folder.appendingPathComponent("password.sealed") }
    var exists: Bool { FileManager.default.fileExists(atPath: lockFile.path) }

    init(folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Nod")) {
        self.folder = folder
        hasPassword = FileManager.default.fileExists(atPath: passwordFile.path)
    }

    private static func wrapping(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("nod vault".utf8), outputByteCount: 32)
    }

    /// Makes an empty vault. `guarded: false` is only for tests, which can't answer Touch ID.
    func create(guarded: Bool = true) throws {
        guard SecureEnclave.isAvailable else { throw Problem(text: "This Mac has no Secure Enclave, which Nod needs to keep your password safe.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, guarded ? [.privateKeyUsage, .userPresence] : [.privateKeyUsage], nil)
        else { throw Problem(text: "Couldn't set up the lock.") }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let once = P256.KeyAgreement.PrivateKey()
        let fresh = SymmetricKey(size: .bits256)
        let sealed = try AES.GCM.seal(fresh.withUnsafeBytes { Data($0) }, using: Vault.wrapping(try once.sharedSecretFromKeyAgreement(with: enclave.publicKey))).combined!
        try write(JSONEncoder().encode(Lock(enclaveKey: enclave.dataRepresentation, publicKey: once.publicKey.x963Representation, sealedKey: sealed)), to: lockFile)
        key = fresh
        people = []
        isOpen = true
        used()
    }

    /// Asks for Touch ID, or the Mac's password.
    func open(_ reason: String) async throws {
        let lock = try JSONDecoder().decode(Lock.self, from: Data(contentsOf: lockFile))
        let context = LAContext()
        context.localizedReason = reason
        // the question waits for an answer, so not on the main thread
        let opened = try await Task.detached {
            let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: lock.enclaveKey, authenticationContext: context)
            let secret = try enclave.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: lock.publicKey))
            return SymmetricKey(data: try AES.GCM.open(AES.GCM.SealedBox(combined: lock.sealedKey), using: await Vault.wrapping(secret)))
        }.value
        key = opened
        people = FileManager.default.fileExists(atPath: peopleFile.path)
            ? try JSONDecoder().decode([Person].self, from: unseal(peopleFile)) : []
        isOpen = true
        used()
    }

    func close() { key = nil; people = []; isOpen = false }
    func used() { lastUsed = Date() }

    func save(_ list: [Person]) throws {
        try seal(JSONEncoder().encode(list), to: peopleFile)
        people = list
    }

    func setPassword(_ password: String) throws {
        try seal(Data(password.utf8), to: passwordFile)
        hasPassword = true
    }
    /// Only read at the moment it is typed, and never kept.
    func password() throws -> Data { try unseal(passwordFile) }
    func removePassword() throws {
        try FileManager.default.removeItem(at: passwordFile)
        hasPassword = false
    }

    func deleteEverything() throws {
        close()
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        hasPassword = false
    }

    private func seal(_ data: Data, to file: URL) throws {
        guard let key else { throw Problem(text: "Nod is locked.") }
        // the name is part of the seal, so one file can't stand in for another
        try write(AES.GCM.seal(data, using: key, authenticating: Data(file.lastPathComponent.utf8)).combined!, to: file)
    }
    private func unseal(_ file: URL) throws -> Data {
        guard let key else { throw Problem(text: "Nod is locked.") }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: Data(contentsOf: file)), using: key, authenticating: Data(file.lastPathComponent.utf8))
    }
    private func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Whether this really is the password of the person using the Mac, so a typo never reaches the lock screen.
    nonisolated static func isMacPassword(_ password: String) -> Bool {
        guard !password.isEmpty, let node = try? ODNode(session: .default(), type: ODNodeType(kODNodeTypeLocalNodes)),
              let me = try? node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil) else { return false }
        return (try? me.verifyPassword(password)) != nil
    }
}
