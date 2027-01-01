import CryptoKit
import Foundation
import Security

/// A version such as 27.1.300, which also names the folder it is in.
struct CoreVersion: Comparable, CustomStringConvertible, Sendable {
    private let numbers: [Int]
    let description: String
    var shown: String { shownVersion(description) }

    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { $0.allSatisfy { ("0"..."9").contains($0) } ? Int($0) : nil }
        guard parts.count == 3, numbers.count == 3 else { return nil }
        self.numbers = numbers
        description = text
    }

    static func == (a: Self, b: Self) -> Bool { a.numbers == b.numbers }
    static func < (a: Self, b: Self) -> Bool { a.numbers.lexicographicallyPrecedes(b.numbers) }
}

/// Which core the app runs on: the one it came with, or a newer one that was downloaded. The app can't change its own
/// files, so a downloaded core has a folder of its own, named after its version. The app is linked with the core, which
/// is therefore loaded before any line of ours runs; to use another, the app starts itself over in the same process,
/// with the system told to look in that folder first. Each start checks the core again, and one that keeps the app from
/// starting isn't tried twice.
enum CoreFiles {
    private static let library = "librise_core.dylib", manifest = "manifest.json", signature = "signature.sig"
    private static let searched = "DYLD_LIBRARY_PATH", chosen = "RISE_CORE_CHOSEN", before = "RISE_CORE_SEARCHED"
    #if arch(arm64)
    private static let system = "osx-arm64"
    #else
    private static let system = "osx-x64"
    #endif

    /// Where downloaded versions go. The core isn't asked for the app's folder, as it may not be the one to use yet.
    static let folder: String = {
        let own = environment("RISE_DATA_DIR") ?? environment("HOME").map { $0 + "/Library/Application Support/RiseMediaPlayer" }
        return (own ?? NSTemporaryDirectory() + "RiseMediaPlayer") + "/core"
    }()
    /// The version the app came with, as the script that builds the core wrote it down.
    static let builtIn = resource("core-version", "txt").flatMap { CoreVersion(String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
    /// The version that is loaded, and the one the next start loads.
    private(set) static var running = builtIn
    private(set) static var next = builtIn
    /// The version that was given up at this start, because the app didn't start with it before.
    private(set) static var failed: CoreVersion?
    private static var isTrying = false

    /// Whether this app can load a core it didn't come with. With the hardened runtime, macOS refuses libraries that
    /// weren't signed along with the app.
    static let canInstall: Bool = {
        guard builtIn != nil, resource("release-key", "der") != nil else { return false }
        var own: SecCode?, kept: SecStaticCode?, about: CFDictionary?
        guard SecCodeCopySelf([], &own) == errSecSuccess, let own, SecCodeCopyStaticCode(own, [], &kept) == errSecSuccess, let kept,
              SecCodeCopySigningInformation(kept, SecCSFlags(rawValue: kSecCSSigningInformation), &about) == errSecSuccess,
              let flags = (about as? [String: Any])?[kSecCodeInfoFlags as String] as? NSNumber else { return false }
        // Restricted, library validation, and the hardened runtime.
        return flags.uint32Value & (0x800 | 0x2000 | 0x10000) == 0
    }()

    // MARK: Starting

    /// Turns to the newest core there is. Call before anything is asked of the core; it may start the app over.
    static func load() {
        if let asked = environment(chosen) { return arrive(asked) }
        guard let builtIn, FileManager.default.fileExists(atPath: folder) else { return }
        let found = versions().filter { $0 > builtIn }.sorted(by: >)
        guard !found.isEmpty, canInstall else { return }
        failed = giveUpFailed()
        for version in found where version != failed {
            guard isGenuine(version) else { giveUp(version); continue }
            // Written first: loading it may be what ends the app.
            begin(version)
            if fits(version) { startOver(with: version) } else { giveUp(version) }
            tried()
        }
    }

    /// The app has been started over, and should have the core it asked for.
    private static func arrive(_ asked: String) {
        // Programs the app starts are to find their own libraries.
        if let old = environment(before) { setenv(searched, old, 1) } else { unsetenv(searched) }
        unsetenv(before)
        unsetenv(chosen)
        guard let version = CoreVersion(asked) else { return }
        isTrying = noted()?.process == getpid()
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        if let loaded = dlsym(everywhere, "rise_abi_version"), isIn(version, loaded), abi(loaded) == UInt32(RISE_ABI_VERSION) {
            running = version
            next = version
            // To quit before all has started is no failure.
            atexit { CoreFiles.tried() }
        } else {
            giveUp(version)
            tried()
        }
    }

    /// Replaces this program by itself, in the same process and with the same arguments. Only returns when it can't.
    private static func startOver(with version: CoreVersion) {
        guard let program = Bundle.main.executablePath else { return }
        let old = environment(searched)
        if let old { setenv(before, old, 1) }
        setenv(searched, folder + "/\(version)" + (old.map { ":" + $0 } ?? ""), 1)
        setenv(chosen, version.description, 1)
        execv(program, CommandLine.unsafeArgv)
        if let old { setenv(searched, old, 1) } else { unsetenv(searched) }
        unsetenv(before)
        unsetenv(chosen)
    }

    /// Says that the app has started, and deletes the versions nobody needs any more.
    static func started() {
        tried()
        guard let builtIn else { return }
        for version in versions() where version <= builtIn || (version != running && version != next) {
            let isOld = version <= max(builtIn, running ?? builtIn)
            if isOld || !FileManager.default.fileExists(atPath: path(version, manifest)) { try? FileManager.default.removeItem(atPath: path(version)) }
        }
    }

    // MARK: Choosing

    /// Has the next start load a version that was just downloaded, if that is what it is.
    static func use(_ version: String) -> Bool {
        guard canInstall, let version = CoreVersion(version), let builtIn, version > builtIn, isGenuine(version) else { return false }
        next = version
        return true
    }

    /// Has the next start load the core the app came with.
    static func useBuiltIn() {
        versions().forEach(giveUp)
        next = builtIn
    }

    // MARK: Versions

    private static func path(_ version: CoreVersion, _ file: String = "") -> String {
        folder + "/\(version)" + (file.isEmpty ? "" : "/" + file)
    }

    private static func versions() -> [CoreVersion] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).compactMap(CoreVersion.init)
    }

    /// The library may be in use, so it stays until the next start. Without its manifest it isn't loaded again.
    private static func giveUp(_ version: CoreVersion) { try? FileManager.default.removeItem(atPath: path(version, manifest)) }

    /// Whether a folder holds what was released as that version for this app and nothing else, as the core checks it
    /// when it installs one.
    private static func isGenuine(_ version: CoreVersion) -> Bool {
        struct About: Decodable { var id, version, system, entry: String; var abi: UInt32; var files: [String: String] }
        let inside = (try? FileManager.default.contentsOfDirectory(atPath: path(version))) ?? []
        guard Set(inside).subtracting([".DS_Store"]) == [library, manifest, signature],
              let words = FileManager.default.contents(atPath: path(version, manifest)),
              let signed = FileManager.default.contents(atPath: path(version, signature)),
              // The key comes with the kind of key it is, which the system wants to be told instead.
              let whole = resource("release-key", "der"), whole.count == 294,
              let key = SecKeyCreateWithData(whole.dropFirst(24) as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, words as CFData, signed as CFData, nil),
              let about = try? JSONDecoder().decode(About.self, from: words),
              about.id == "rise-core", about.version == version.description, about.system == system, about.entry == library,
              about.abi == UInt32(RISE_ABI_VERSION),
              let content = try? Data(contentsOf: URL(fileURLWithPath: path(version, library)), options: .mappedIfSafe)
        else { return false }
        return about.files[library]?.lowercased() == SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the library loads, and speaks to this app. It is loaded beside the one in use, which the app goes on with.
    private static func fits(_ version: CoreVersion) -> Bool {
        guard let opened = dlopen(path(version, library), RTLD_NOW | RTLD_LOCAL), let asked = dlsym(opened, "rise_abi_version") else { return false }
        return isIn(version, asked) && abi(asked) == UInt32(RISE_ABI_VERSION)
    }

    private static func abi(_ function: UnsafeMutableRawPointer) -> UInt32 {
        unsafeBitCast(function, to: (@convention(c) () -> UInt32).self)()
    }

    private static func isIn(_ version: CoreVersion, _ function: UnsafeMutableRawPointer) -> Bool {
        var found = Dl_info()
        guard dladdr(function, &found) != 0, let name = found.dli_fname, let real = realpath(name, nil) else { return false }
        defer { free(real) }
        guard let wanted = realpath(path(version, library), nil) else { return false }
        defer { free(wanted) }
        return strcmp(real, wanted) == 0
    }

    // MARK: The note of what is being tried

    private static var note: String { folder + "/starting" }

    private static func noted() -> (version: CoreVersion, process: pid_t)? {
        let words = FileManager.default.contents(atPath: note).map { String(decoding: $0, as: UTF8.self).split(separator: " ") } ?? []
        guard words.count == 2, let version = CoreVersion(String(words[0])), let process = pid_t(words[1]) else { return nil }
        return (version, process)
    }

    /// Gives up the version that an earlier start tried and never got past. That start is over when its process is.
    private static func giveUpFailed() -> CoreVersion? {
        guard FileManager.default.fileExists(atPath: note) else { return nil }
        let noted = noted()
        if let noted, noted.process != getpid(), isOurs(noted.process) { return nil }
        if let noted { giveUp(noted.version) }
        try? FileManager.default.removeItem(atPath: note)
        return noted?.version
    }

    /// Whether a process is another copy of this app.
    private static func isOurs(_ process: pid_t) -> Bool {
        var name = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(process, &name, UInt32(name.count)) > 0 else { return false }
        return Bundle.main.executableURL?.resolvingSymlinksInPath().path == URL(fileURLWithPath: String(cString: name)).resolvingSymlinksInPath().path
    }

    private static func begin(_ version: CoreVersion) {
        // Another copy of the app that is starting has said so already.
        guard !FileManager.default.fileExists(atPath: note) else { return }
        isTrying = FileManager.default.createFile(atPath: note, contents: Data("\(version) \(getpid())".utf8))
    }

    private static func tried() {
        guard isTrying else { return }
        isTrying = false
        try? FileManager.default.removeItem(atPath: note)
    }

    private static func environment(_ name: String) -> String? { getenv(name).map { String(cString: $0) } }

    private static func resource(_ name: String, _ kind: String) -> Data? {
        Bundle.main.url(forResource: name, withExtension: kind).flatMap { try? Data(contentsOf: $0) }
    }
}
