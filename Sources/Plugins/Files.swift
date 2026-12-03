import AppKit

/// Files and folders come from Burrow's index through a `Burrow find` process kept running, so Hop holds no index of its own.
final class FilesPlugin: Plugin, SearchProvider {
    private struct Answer {
        let items: [Item]
        let at = Date()
    }

    private var answers: [String: Answer] = [:]
    private var onScreen = ""
    private var asking: String?
    private let burrow = BurrowFind()

    func register(in hop: PluginRegistry) {
        hop.add(search: self)
    }

    // Main search asks for its recents first and the typed text last, so asking a turn later only sends what is on screen.
    func search(_ query: String) -> [Item] {
        onScreen = query
        guard query.count >= 2 else { return [] }
        if isStale(query) { DispatchQueue.main.async { [self] in askNext() } }
        return answers[query]?.items ?? []
    }

    private func isStale(_ query: String) -> Bool {
        answers[query].map { Date().timeIntervalSince($0.at) > 10 } ?? true
    }

    private func askNext() {
        let query = onScreen
        guard asking == nil, query.count >= 2, isStale(query) else { return }
        asking = query
        burrow.find(query) { [self] paths in
            asking = nil
            guard let paths else { return }
            if answers.count > 200 { answers = [:] }
            answers[query] = Answer(items: paths.compactMap(Self.item))
            if query == onScreen { NotificationCenter.default.post(name: .pageChanged, object: nil) }
            askNext()
        }
    }

    private static func item(for line: String) -> Item? {
        let isFolder = line.hasSuffix("/")
        let path = isFolder ? String(line.dropLast()) : line
        guard !path.hasSuffix(".app") else { return nil }
        let folder = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        return Item(title: (path as NSString).lastPathComponent, subtitle: folder, badge: isFolder ? "Folder" : "File",
                    action: isFolder ? "Open in Burrow" : "Open", section: "Files",
                    commandAction: "Show in Burrow", commandRun: { showInBurrow(path) },
                    icon: { fileIcon(path) }) {
            if isFolder { showInBurrow(path) } else { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        }
    }

    private static func showInBurrow(_ path: String) {
        var link = URLComponents(string: "burrow://open")!
        link.queryItems = [URLQueryItem(name: "path", value: path)]
        if let url = link.url { NSWorkspace.shared.open(url) }
    }
}

/// One `Burrow find` process answering a line at a time; everything but the callback runs off the main thread.
private final class BurrowFind {
    private let line = DispatchQueue(label: "burrow-find", qos: .userInitiated)
    private let answerTimeout: TimeInterval = 3
    private var process: Process?
    private var input: FileHandle?
    private var asked = 0
    private var unread = Data()
    private var lines: [String] = []
    private var done: (([String]?) -> Void)?

    /// `done` runs on the main queue with the matching paths, or nil when Burrow could not answer.
    func find(_ query: String, done: @escaping ([String]?) -> Void) {
        line.async { [self] in
            guard let input = input ?? start() else { return DispatchQueue.main.async { done(nil) } }
            self.done = done
            asked += 1
            let question = asked
            do { try input.write(contentsOf: Data((query + "\n").utf8)) } catch { return stop() }
            line.asyncAfter(deadline: .now() + answerTimeout) { [self] in
                guard question == asked, self.done != nil else { return }
                process?.terminate()
                stop()
            }
        }
    }

    private func start() -> FileHandle? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.burrow.files") else { return nil }
        let process = Process()
        let toBurrow = Pipe(), fromBurrow = Pipe()
        process.executableURL = app.appendingPathComponent("Contents/MacOS/Burrow")
        process.arguments = ["find"]
        process.standardInput = toBurrow
        process.standardOutput = fromBurrow
        process.standardError = FileHandle.nullDevice
        fromBurrow.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            line.async { if process === self.process { self.read(data) } }
        }
        process.terminationHandler = { [self] ended in line.async { if ended === self.process { self.stop() } } }
        guard (try? process.run()) != nil else { return nil }
        self.process = process
        _ = fcntl(toBurrow.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        input = toBurrow.fileHandleForWriting
        return input
    }

    private func read(_ data: Data) {
        unread.append(data)
        while let end = unread.firstIndex(of: UInt8(ascii: "\n")) {
            let text = String(decoding: unread[unread.startIndex..<end], as: UTF8.self)
            unread.removeSubrange(unread.startIndex...end)
            if text.isEmpty { answer(lines) } else { lines.append(text) }
        }
    }

    private func stop() {
        process = nil
        input = nil
        unread = Data()
        answer(nil)
    }

    private func answer(_ paths: [String]?) {
        lines = []
        guard let done else { return }
        self.done = nil
        DispatchQueue.main.async { done(paths) }
    }
}
