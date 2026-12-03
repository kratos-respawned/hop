import AppKit
import CoreImage
import UniformTypeIdentifiers

final class SharePlugin: Plugin, Page, LinkOpener {
    let name = "Share Files"
    let linkName = "share"
    let icon = tile("wifi", Theme.accent)
    let placeholder = "Search sharing"
    let actionName = "Start"
    var hasPreview: Bool { true }
    private var server: ShareServer?
    private var address = ""
    private var transfers: [Transfer] = []
    private var notice = ""
    private var qr: (link: String, image: NSImage?) = ("", nil)
    private let inbox = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Hop Inbox")
    private let shelfCopies = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Hop/Shelf")
    private let shelf: ShelfPlugin

    init(shelf: ShelfPlugin) {
        self.shelf = shelf
    }

    func register(in hop: PluginRegistry) {
        hop.add(page: self)
        hop.add(link: self)
        SecureLink.followNetwork()
    }

    /// hop://share opens this page with the shelf offered first; sharing still waits for the user to press Enter.
    func page(for link: URLComponents) -> Page? { self }

    private var link: String {
        guard let server, server.port != 0 else { return "" }
        return server.secure.map { "https://\($0.host):\(server.port)/\(server.code)/" } ?? "http://\(address):\(server.port)/\(server.code)/"
    }

    func search(_ query: String) -> [Item] {
        let rows = (server.map(runningRows) ?? startRows) + transferRows
        return rows.filter { query.isEmpty || fuzzyScore(query, $0.title) != nil }
    }

    private var startRows: [Item] {
        let notice = notice.isEmpty ? [] : [Item(title: notice, preview: .rich(text([notice])), section: "Start sharing", icon: { tile("info.circle.fill", Theme.accent) })]
        return notice + shelfRow + [
            Item(title: "Receive files", subtitle: "Phones and laptops send files into Downloads/Hop Inbox", action: "Start",
                 preview: .rich(text(["Receive files", "Devices on your Wi-Fi send files into Downloads/Hop Inbox. They can't see anything on this Mac."])),
                 section: "Start sharing", opens: self, icon: { tile("square.and.arrow.down.fill", Theme.accent) },
                 run: { [self] in start(.receive, in: inbox) }),
            Item(title: "Share a folder", subtitle: "Others can browse and download, not change anything", action: "Choose Folder",
                 preview: .rich(text(["Share a folder", "Devices on your Wi-Fi can browse the folder you pick and download from it. They can't add, change or delete anything."])),
                 section: "Start sharing", icon: { tile("folder.fill", Theme.accent) }, run: { [self] in chooseFolder(.share) }),
            Item(title: "Share and receive in a folder", subtitle: "Others can browse, download and add files", action: "Choose Folder",
                 preview: .rich(text(["Share and receive in a folder", "Devices on your Wi-Fi can browse the folder you pick, download from it and add files to it. They can't change or delete anything."])),
                 section: "Start sharing", icon: { tile("arrow.up.arrow.down", Theme.accent) }, run: { [self] in chooseFolder(.both) }),
        ]
    }

    private var shelfRow: [Item] {
        let files = shelf.files.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !files.isEmpty else { return [] }
        let count = files.count == 1 ? "1 file" : "\(files.count) files"
        return [Item(title: "Share the AirDrop shelf", subtitle: "\(count), others can download them, not change anything", action: "Share",
                     preview: .rich(text(["Share the AirDrop shelf", "Devices on your Wi-Fi can download the \(count) on the shelf. They can't see anything else on this Mac."])),
                     section: "Start sharing", opens: self, icon: { tile("square.and.arrow.up.on.square.fill", Theme.accent) },
                     run: { [self] in shareShelf(files) })]
    }

    // The server shares one folder and refuses links that lead outside it, so the shelf goes in as clones,
    // which take no extra space on APFS.
    private func shareShelf(_ files: [URL]) {
        let folder = shelfCopies
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var taken = Set<String>()
            for file in files {
                let name = Self.freeName(file.lastPathComponent, taken: &taken)
                let copy = folder.appendingPathComponent(name)
                if clonefile(file.path, copy.path, 0) != 0 { try? FileManager.default.copyItem(at: file, to: copy) }
            }
            DispatchQueue.main.async { [self] in
                if server != nil { stop() }
                start(.share, in: folder)
            }
        }
    }

    private static func freeName(_ name: String, taken: inout Set<String>) -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = name, number = 2
        while taken.contains(candidate) {
            candidate = base + " \(number)" + (ext.isEmpty ? "" : "." + ext)
            number += 1
        }
        taken.insert(candidate)
        return candidate
    }

    private func runningRows(_ server: ShareServer) -> [Item] {
        let folder = server.root.lastPathComponent
        let title = switch server.mode {
        case .receive: "Receiving into Hop Inbox"
        case .share: "Sharing \(folder)"
        case .both: "Sharing and receiving in \(folder)"
        }
        guard !link.isEmpty else { return [Item(title: "Starting…", section: "Sharing now", icon: { tile("wifi", Theme.accent) })] }
        let preview = Preview.rich(linkPreview(server))
        return [
            Item(title: title, subtitle: link, badge: "Live", action: "Copy Link", preview: preview, section: "Sharing now", opens: self,
                 icon: { tile("wifi", Theme.accent) }, run: { [self] in
                     NSPasteboard.general.clearContents()
                     NSPasteboard.general.setString(link, forType: .string)
                 }),
            Item(title: "Stop sharing", subtitle: "The link stops working right away", action: "Stop", preview: preview, section: "Sharing now",
                 opens: self, icon: { tile("stop.fill", Theme.red) }, run: { [self] in stop() }),
        ]
    }

    private var transferRows: [Item] {
        transfers.map { transfer in
            let file = transfer.file, name = file.lastPathComponent
            let title = switch (transfer.state, transfer.incoming) {
            case (.running, true): "Receiving \(name)"
            case (.running, false): "Sending \(name)"
            case (.finished, true): "Received \(name)"
            case (.finished, false): "Sent \(name)"
            case (.failed, _): "Didn't finish \(name)"
            }
            let size = ByteCountFormatter.string(fromByteCount: Int64(transfer.total), countStyle: .file)
            let amount = transfer.state == .running && transfer.total > 0 ? "\(transfer.done * 100 / transfer.total)% of \(size)" : size
            let when = RelativeDateTimeFormatter().localizedString(for: transfer.startedAt, relativeTo: Date())
            let exists = transfer.state == .finished || !transfer.incoming
            let isImage = UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true
            return Item(title: title, subtitle: "\(amount) · \(transfer.device) · \(when)", action: exists ? "Show in Finder" : "",
                        preview: exists && isImage ? .image(file) : nil, section: "Activity",
                        icon: { exists ? NSWorkspace.shared.icon(forFile: file.path) : tile("exclamationmark.triangle.fill", Theme.accent) },
                        run: exists ? { NSWorkspace.shared.activateFileViewerSelecting([file]) } : nil)
        }
    }

    private func start(_ mode: ShareMode, in folder: URL) {
        guard let address = ShareServer.networkAddress else {
            notice = "Join a Wi-Fi network first, sharing works only on a local network"
            return changed()
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.address = address
        notice = ""
        let server = ShareServer(mode: mode, root: folder)
        server.onReady = { [weak self] in self?.changed() }
        server.onTransfer = { [weak self] in self?.update($0) }
        server.onStop = { [weak self, weak server] reason in
            guard let self, self.server === server else { return }
            self.server = nil
            notice = reason
            changed()
        }
        self.server = server
        SecureLink.prepare(for: address) { [weak self, weak server] secure in
            guard let self, let server, self.server === server else { return }
            server.start(secure: secure)
        }
        changed()
    }

    private func stop() {
        server?.stop()
        server = nil
        changed()
    }

    private func chooseFolder(_ mode: ShareMode) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = mode == .share ? "Share" : "Share and Receive"
        panel.message = mode == .share ? "Devices on your Wi-Fi can browse and download from this folder" : "Devices on your Wi-Fi can browse, download and add files to this folder"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [self] response in
            guard response == .OK, let folder = panel.url else { return }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if home.hasPrefix(folder.path) || folder.path.hasPrefix(home + "/Library") {
                notice = "Pick a smaller folder, sharing your whole home or Library would expose private files"
                changed()
            } else {
                start(mode, in: folder)
            }
            launcher.toggle(self)
        }
    }

    private func update(_ transfer: Transfer) {
        if let index = transfers.firstIndex(where: { $0.id == transfer.id }) {
            transfers[index] = transfer
        } else {
            transfers.insert(transfer, at: 0)
            transfers = Array(transfers.prefix(50))
        }
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: .pageChanged, object: self)
    }

    private func linkPreview(_ server: ShareServer) -> NSAttributedString {
        if qr.link != link { qr = (link, Self.qrCode(link)) }
        let what = switch server.mode {
        case .receive: "They can send files into Downloads/Hop Inbox and see nothing on this Mac."
        case .share: "They can browse and download from \(server.root.lastPathComponent), nothing else."
        case .both: "They can browse, download and add files in \(server.root.lastPathComponent), nothing else."
        }
        let preview = NSMutableAttributedString()
        if let image = qr.image {
            preview.append(DigestCard.attached(image))
            preview.append(NSAttributedString(string: "\n"))
        }
        preview.append(text([link, "Scan the code with a phone camera, or open the link in any browser on the same Wi-Fi. " + what]))
        preview.append(NSAttributedString(string: "\n"))
        preview.append(DigestCard.attached(server.secure == nil
            ? DigestCard.callout(
                "Don't share on public Wi-Fi. Files travel unencrypted, so anyone on a café, hotel or office network can see them. On public Wi-Fi, connect this Mac to your phone's hotspot first.",
                symbol: "exclamationmark.triangle.fill", color: Theme.accent)
            : DigestCard.callout("Files travel encrypted, so nobody else on this network can read or change them.", symbol: "lock.fill", color: Theme.green)))
        preview.append(NSAttributedString(string: "\n\n", attributes: [.font: Theme.font(6)]))
        preview.append(text(["Sharing stops by itself after 15 minutes without activity."], titled: false))
        return preview
    }

    private func text(_ paragraphs: [String], titled: Bool = true) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 10
        let result = NSMutableAttributedString()
        for (index, paragraph) in paragraphs.enumerated() {
            let isTitle = titled && index == 0
            let font = isTitle ? Theme.font(15, weight: .semibold) : Theme.font(13)
            let color = isTitle ? Theme.text : Theme.muted
            result.append(NSAttributedString(string: paragraph + (index == paragraphs.count - 1 ? "" : "\n"),
                                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
        }
        return result
    }

    private static func qrCode(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, let code = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(size: NSSize(width: 188, height: 188), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.interpolationQuality = .none
            context.draw(code, in: rect.insetBy(dx: 14, dy: 14))
            return true
        }
    }
}
