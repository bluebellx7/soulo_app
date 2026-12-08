import CoreImage.CIFilterBuiltins
import CoreData
import PhotosUI
import SwiftUI

struct WiFiTransferView: View {
    let directory: URL
    @Environment(\.managedObjectContext) private var context
    @AppStorage("wifi.requiresPairing") private var requiresPairing = false
    @AppStorage("wifi.sessionMinutes") private var sessionMinutes = 15
    @AppStorage("wifi.randomPairingCode") private var randomPairingCode = true
    @AppStorage("wifi.fixedPairingCode") private var fixedPairingCode = ""
    @Environment(\.locale) private var locale
    @ObservedObject private var session = WiFiTransferSession.shared
    @State private var copiedValue: String?
    @State private var copyResetTask: Task<Void, Never>?
    @State private var albumSelection: [PhotosPickerItem] = []

    private var codeEntry: Binding<String> {
        Binding(get: { fixedPairingCode }, set: { value in
            fixedPairingCode = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
        })
    }

    private var canStart: Bool {
        !requiresPairing || randomPairingCode || (fixedPairingCode.count == 6 && fixedPairingCode.allSatisfy { $0.isASCII && $0.isNumber })
    }

    private var durationText: String {
        Duration.seconds(boundedMinutes * 60).formatted(.units(allowed: [.minutes], width: .abbreviated).locale(locale))
    }

    private var boundedMinutes: Int { min(max(sessionMinutes, 1), 120) }

    private var durationControl: some View {
        HStack(spacing: 12) {
            Text(ToolText.text("wifi_session_duration"))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            HStack(spacing: 0) {
                durationButton("minus", step: -1, enabled: boundedMinutes > 1)
                Text(durationText)
                    .monospacedDigit()
                    .padding(.horizontal, 2)
                    .frame(minWidth: 48)
                durationButton("plus", step: 1, enabled: boundedMinutes < 120)
            }
            .padding(.horizontal, 2)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ToolText.text("wifi_session_duration"))
            .accessibilityValue(durationText)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjustDuration(by: 1)
                case .decrement: adjustDuration(by: -1)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("wifi.session-duration")
        }
    }

    private func durationButton(_ symbol: String, step: Int, enabled: Bool) -> some View {
        Button { adjustDuration(by: step) } label: {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func adjustDuration(by step: Int) {
        let target = min(max(boundedMinutes + step, 1), 120)
        if target != sessionMinutes { sessionMinutes = target }
    }

    var body: some View {

        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    if session.address == nil {
                        ToolIllustration(scene: .transfer, height: 170)
                    }

                    Text(ToolText.text("wifi_hint")).font(.body).foregroundStyle(.secondary).multilineTextAlignment(
                        .center)
                    if !session.isRunning {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(ToolText.text("require_pairing"), isOn: $requiresPairing)
                                .accessibilityIdentifier("wifi.requires-pairing")
                            Text(ToolText.text(requiresPairing ? "pairing_on_hint" : "pairing_off_hint"))
                                .font(.caption).foregroundStyle(.secondary)
                            if requiresPairing {
                                Divider()
                                Toggle(ToolText.text("wifi_random_pairing_code"), isOn: $randomPairingCode)
                                if !randomPairingCode {
                                    LabeledContent(ToolText.text("pairing_code")) {
                                        TextField("000000", text: codeEntry)
                                            .keyboardType(.asciiCapableNumberPad)
                                            .font(.body.monospacedDigit())
                                            .multilineTextAlignment(.trailing)
                                            .accessibilityLabel(ToolText.text("pairing_code"))
                                    }
                                }
                            }
                            Divider()
                            durationControl
                            Divider()
                            PhotosPicker(selection: $albumSelection, maxSelectionCount: 100,
                                         matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                                LabeledContent {
                                    if !albumSelection.isEmpty {
                                        Text(String(format: ToolText.text("selected_files_count"), albumSelection.count))
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                                    }
                                } label: {
                                    Label(ToolText.text("wifi_share_album"), systemImage: "photo.on.rectangle")
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("wifi.share-album")
                        }.padding(16).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    }
                    if let address = session.address {
                        if let qr = qr(address) {
                            Image(uiImage: qr).interpolation(.none).resizable().frame(width: 160, height: 160).padding(
                                12
                            )
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        }
                        HStack(spacing: 8) {
                            Text(address).font(.subheadline.monospaced()).textSelection(.enabled)
                                .lineLimit(2).minimumScaleFactor(0.8)
                            copyButton(address, label: ToolText.text("copy_address"))
                        }
                        if session.server?.requiresPairing == true {
                            HStack(spacing: 8) {
                                Text(session.code).font(.system(size: 30, weight: .medium, design: .monospaced)).tracking(4)
                                    .textSelection(.enabled)
                                copyButton(session.code, label: ToolText.text("copy_pairing_code"))
                            }
                            Text(ToolText.text("pairing_code")).font(.caption).foregroundStyle(.secondary)
                        }
                        if let deadline = session.expirationDate, let started = session.startedAt {
                            HStack(spacing: 16) {
                                Label {
                                    Text(timerInterval: started...deadline, countsDown: true).monospacedDigit()
                                } icon: {
                                    Image(systemName: "timer")
                                }
                                .foregroundStyle(.secondary)
                                Button {
                                    session.extend()
                                } label: {
                                    Label("+" + Duration.seconds(900).formatted(.units(allowed: [.minutes], width: .abbreviated).locale(locale)),
                                          systemImage: "clock.badge.plus")
                                }
                                .buttonStyle(CompactActionButtonStyle())
                                .fixedSize()
                                .accessibilityIdentifier("wifi.extend-session")
                            }
                        }
                        Button(ToolText.text("stop"), role: .destructive) { session.stop() }
                            .buttonStyle(CompactActionButtonStyle())
                            .frame(maxWidth: 180)
                    } else if session.isRunning {
                        ProgressView()
                        Button(ToolText.text("cancel")) { session.stop() }
                    } else {
                        Button(ToolText.text("start_transfer")) {
                            session.start(directory: directory, context: context, requiresPairing: requiresPairing,
                                          minutes: boundedMinutes, code: requiresPairing && !randomPairingCode ? fixedPairingCode : nil,
                                          photos: albumSelection)
                        }
                            .buttonStyle(CompactActionButtonStyle(prominent: true))
                            .disabled(!canStart)
                            .frame(maxWidth: 180)
                    }
                    let pending = session.progress.filter { $0.phase != .completed }
                    if !pending.isEmpty || !session.transfers.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(ToolText.text("recent_transfers")).font(.subheadline.weight(.semibold))
                            ForEach(pending.prefix(8)) { transfer in
                                transferRow(transfer)
                            }
                            ForEach(session.transfers) { event in
                                HStack(spacing: 12) {
                                    Image(systemName: FilePresentation(kind: event.kind, fileExtension: "", size: event.size).symbol)
                                        .foregroundStyle(.tint).frame(width: 28)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(event.name).font(.subheadline).lineLimit(2).truncationMode(.middle)
                                        Text(ToolText.text(event.direction == .received ? "transfer_received" : "transfer_sent") + " · " + ByteCountFormatter.string(fromByteCount: event.size, countStyle: .file))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }.accessibilityElement(children: .combine)
                            }
                        }.padding(16).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    }
                    if let error = session.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                    Text((session.server?.directory ?? directory).lastPathComponent).font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: max(0, geometry.size.height - 56))
                .padding(28)
            }
        }
        .navigationTitle(ToolText.text("wifi_transfer"))
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(uiColor: .systemGroupedBackground))
        .mediaPlayerNavigation()
        .onCompatibleChange(of: session.address) { _, address in
            if address != nil { albumSelection = [] }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copiedValue = nil
        }
    }

    private func transferRow(_ transfer: WiFiTransferProgress) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: transfer.direction == .received ? "arrow.down.circle" : "arrow.up.circle")
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(transfer.name).font(.subheadline).lineLimit(2).truncationMode(.middle)
                if let total = transfer.total, total > 0 {
                    ProgressView(value: Double(min(transfer.bytes, total)), total: Double(total))
                } else if transfer.phase == .preparing {
                    ProgressView().controlSize(.small)
                }
                Text(transferDescription(transfer)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func transferDescription(_ transfer: WiFiTransferProgress) -> String {
        if transfer.phase == .preparing { return ToolText.text("loading") }
        if transfer.phase == .ready { return ToolText.text("done") }
        var details: [String] = []
        if let total = transfer.total {
            let bytes = ByteCountFormatter.string(fromByteCount: transfer.bytes, countStyle: .file)
            details.append(bytes + " / " + ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
            if transfer.bytesPerSecond > 0 {
                details.append(ByteCountFormatter.string(fromByteCount: transfer.bytesPerSecond, countStyle: .file) + "/s")
                let seconds = max(0, total - transfer.bytes) / transfer.bytesPerSecond
                details.append(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds],
                                                                          width: .abbreviated, maximumUnitCount: 2).locale(locale)))
            }
        }
        if transfer.phase == .interrupted { details.append(AppLocalization.string("downloads_paused")) }
        return details.joined(separator: " · ")
    }

    private func copyButton(_ value: String, label: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            copiedValue = value
            copyResetTask?.cancel()
            copyResetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copiedValue = nil }
            }
        } label: {
            CompactIconLabel(systemImage: copiedValue == value ? "checkmark" : "doc.on.doc", emphasized: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copiedValue == value ? ToolText.text("copied") : label)
        .accessibilityValue(value)
        .overlay(alignment: .bottom) {
            if copiedValue == value {
                Text(ToolText.text("copied")).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize().offset(y: 10).allowsHitTesting(false)
            }
        }
    }
    private func qr(_ value: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
            let cg = CIContext().createCGImage(image, from: image.extent)
        else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// The transfer belongs to the app session, so navigating away from its screen does not stop it.
@MainActor
final class WiFiTransferSession: ObservableObject {
    static let shared = WiFiTransferSession()

    @Published private(set) var server: WiFiTransferServer?
    @Published private(set) var isPreparing = false
    @Published private(set) var address: String?
    @Published private(set) var code = ""
    @Published private(set) var startedAt: Date?
    @Published private(set) var expirationDate: Date?
    @Published private(set) var error: String?
    @Published private(set) var transfers: [WiFiTransferEvent] = []
    @Published private(set) var progress: [WiFiTransferProgress] = []

    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var preparation: Task<Void, Never>?
    var isRunning: Bool { server != nil || isPreparing }

    private init() {}

    func start(directory: URL, context: NSManagedObjectContext, requiresPairing: Bool, minutes: Int,
               code: String?, photos: [PhotosPickerItem]) {
        guard !isRunning else { return }
        error = nil
        guard let ip = WiFiTransferServer.address() else {
            error = ToolText.text("wifi_required")
            return
        }
        let duration = TimeInterval(min(max(minutes, 1), 120) * 60)
        let bookmarks = try? BookmarkLibraryService.archive(context: context)
        if photos.isEmpty {
            open(directory: directory, ip: ip, requiresPairing: requiresPairing, duration: duration,
                 code: code, bookmarks: bookmarks, album: [])
            return
        }
        isPreparing = true
        preparation = Task {
            var album: [WiFiTransferPhoto] = []
            do {
                for photo in photos {
                    try Task.checkCancellation()
                    guard let item = try await photo.loadTransferable(type: LibraryImportFile.self) else { throw ReadingToolError.unsupported }
                    do {
                        try Task.checkCancellation()
                        album.append(try WiFiTransferPhoto(file: item.url))
                    } catch {
                        LibraryFileImport.discard(item.url)
                        throw error
                    }
                }
                isPreparing = false
                preparation = nil
                open(directory: directory, ip: ip, requiresPairing: requiresPairing, duration: duration,
                     code: code, bookmarks: bookmarks, album: album)
            } catch {
                album.forEach { $0.discard() }
                if !Task.isCancelled {
                    isPreparing = false
                    preparation = nil
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func open(directory: URL, ip: String, requiresPairing: Bool, duration: TimeInterval,
                      code: String?, bookmarks: BookmarkArchive?, album: [WiFiTransferPhoto]) {
        let server = WiFiTransferServer(directory: directory, code: code, requiresPairing: requiresPairing,
                                        bookmarks: bookmarks, duration: duration, album: album)
        self.server = server
        self.code = server.code
        transfers = []
        progress = []
        server.onState = { [weak self, weak server] port, error in
            DispatchQueue.main.async {
                guard let self, let server, self.server === server else { return }
                if let port, let expiry = server.expirationDate {
                    if self.startedAt == nil { self.startedAt = expiry.addingTimeInterval(-duration) }
                    self.expirationDate = expiry
                    self.address = "http://\(ip):\(port)"
                } else {
                    self.clearSession()
                }
                self.error = error
            }
        }
        server.onTransfer = { [weak self, weak server] event in
            DispatchQueue.main.async {
                guard let self, let server, self.server === server else { return }
                self.transfers.insert(event, at: 0)
                self.transfers = Array(self.transfers.prefix(5))
            }
        }
        server.onTransferActivity = { [weak self, weak server] active in
            DispatchQueue.main.async {
                guard let self, let server, self.server === server else { return }
                if active { self.beginBackgroundTask(for: server) } else { self.endBackgroundTask() }
            }
        }
        server.onProgress = { [weak self, weak server] progress in
            DispatchQueue.main.async {
                guard let self, let server, self.server === server else { return }
                self.progress = progress
            }
        }
        do {
            try server.start()
        } catch {
            clearSession()
            self.error = error.localizedDescription
        }
    }

    func extend() { server?.extend(by: 15 * 60) }

    func stop() {
        preparation?.cancel()
        preparation = nil
        isPreparing = false
        server?.stop()
        clearSession()
    }

    private func clearSession() {
        endBackgroundTask()
        server = nil
        address = nil
        code = ""
        startedAt = nil
        expirationDate = nil
        progress = progress.compactMap { transfer in
            guard transfer.phase == .preparing || transfer.phase == .transferring || transfer.phase == .interrupted else { return nil }
            var interrupted = transfer
            interrupted.phase = .interrupted
            interrupted.bytesPerSecond = 0
            return interrupted
        }
    }

    private func beginBackgroundTask(for server: WiFiTransferServer) {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Soulo Wi-Fi transfer") { [weak self, weak server] in
            MainActor.assumeIsolated {
                guard let self, let server, self.server === server else { return }
                server.interruptTransfers()
                self.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
