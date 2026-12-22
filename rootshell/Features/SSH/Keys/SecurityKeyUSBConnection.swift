#if targetEnvironment(macCatalyst) && STANDALONE
import Foundation
import IOKit.hid
import YubiKit

/// Standard USB FIDO usage page, independent of the manufacturer. The bundled
/// CTAP implementation handles channel allocation, framing and PIN encryption.
/// Bind each interaction to one USB attachment, even across PIN entry.
nonisolated final class SecurityKeyUSBConnection: FIDOConnection, @unchecked Sendable {
    let mtu = 64
    private let device: IOHIDDevice
    private let queue = DispatchQueue(label: "rootshell.fido.hid")
    private let reports = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(160))
    // All mutable state and IOKit callbacks run on queue. Keep the outbound
    // buffer alive until the asynchronous write completes or IOKit drains.
    private let drained = DispatchGroup()
    private var stopping = false
    private var closeError: Error?
    private var pendingWrite: (report: NSData, completion: CheckedContinuation<IOReturn, Never>)?
    private let input: UnsafeMutablePointer<UInt8>

    static func makeConnection() async throws(FIDOConnectionError) -> Self { try await Self() }

    private static func openManager() throws(FIDOConnectionError) -> IOHIDManager {
        let manager = IOHIDManagerCreate(nil, IOHIDManagerOptions.independentDevices.rawValue)
        let filter: [String: Any] = [
            kIOHIDDeviceUsagePageKey: 0xf1d0, kIOHIDDeviceUsageKey: 1, kIOHIDTransportKey: "USB"
        ]
        IOHIDManagerSetDeviceMatching(manager, filter as CFDictionary)
        guard IOHIDManagerOpen(manager, 0) == kIOReturnSuccess else { throw .connectionLost }
        return manager
    }

    /// A registry ID identifies this attachment only. Never persist it, and
    /// never route by product name, serial number or the order of enumeration.
    struct Device: Identifiable, Sendable, Equatable {
        let id: UInt64
        let label: String
        var details = SecurityKeyDetails()

        func match<S: Sequence>(in devices: S, registryID: (S.Element) -> UInt64?) -> S.Element? {
            devices.first { registryID($0) == id }
        }
    }

    private static func registryID(_ device: IOHIDDevice) -> UInt64? {
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &id) == kIOReturnSuccess,
              id != 0 else { return nil }
        return id
    }

    @concurrent static func devices() async throws -> [Device] {
        guard let manager = try? openManager() else { throw SecurityKeyFailure.failed }
        defer { IOHIDManagerClose(manager, 0) }
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        let found = try devices.map { device in
            guard let id = registryID(device) else { throw SecurityKeyFailure.failed }
            let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? ""
            let name = product.components(separatedBy: .controlCharacters).joined().prefix(60)
            let location = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? UInt32
            let port = location.map { String($0, radix: 16) } ?? String(id, radix: 16)
            let title = name.isEmpty ? String(localized: "Security Key") : String(name)
            let vendor = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int
            return (device: Device(id: id, label: "\(title) · USB \(port)"), isYubico: vendor == 0x1050)
        }
        return await withTaskGroup(of: Device.self) { group in
            for (device, isYubico) in found {
                group.addTask {
                    var device = device
                    device.details = await readDetails(of: device, isYubico: isYubico)
                    return device
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }.sorted { $0.label < $1.label }
    }

    /// Needs no PIN or touch. A key that doesn't answer stays usable, unnamed.
    private static func readDetails(of device: Device, isYubico: Bool) async -> SecurityKeyDetails {
        var details = SecurityKeyDetails()
        guard let connection = try? Self(device: device) else { return details }
        if let info = try? await CTAP2.Session.makeSession(connection: connection).getInfo() {
            details.verifiesUser = info.options.userVerification == true
        }
        if isYubico, let info = try? await Management.Session.makeSession(connection: connection).getDeviceInfo() {
            // Yubico's Security Key series shares the YubiKey form factors.
            details.name = info.isSKY ? String(localized: "Security Key") : info.formFactor.displayName
            details.formFactor = info.formFactor
            details.serial = info.serialNumber == 0 ? nil : UInt32(exactly: info.serialNumber)
        }
        await connection.close(error: nil)
        return details
    }

    /// Race only PIN-free presence requests. Unsupported or unavailable
    /// devices must not win by default, even if just one candidate remains.
    static func choose(
        from devices: [Device], manual: AsyncStream<Device>,
        touch: @escaping @Sendable (Device) async -> Bool = waitForTouch
    ) async throws -> Device {
        try Task.checkCancellation()
        guard let first = devices.first else { throw SecurityKeyFailure.unavailable }
        if devices.count == 1 { return first }
        let chosen = try await withThrowingTaskGroup(of: Device?.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                for await device in manual where devices.contains(device) { return device }
                throw SecurityKeyFailure.cancelled
            }
            group.addTask {
                try await Task.sleep(for: .seconds(45))
                throw SecurityKeyFailure.timeout
            }
            for device in devices {
                group.addTask { await touch(device) ? device : nil }
            }
            for try await result in group {
                if let result { return result }
            }
            throw SecurityKeyFailure.cancelled
        }
        try Task.checkCancellation()
        return chosen
    }

    private static func waitForTouch(_ device: Device) async -> Bool {
        guard !Task.isCancelled, let connection = try? Self(device: device) else { return false }
        let selected: Bool
        do {
            let session = try await CTAP2.Session.makeSession(connection: connection)
            try Task.checkCancellation()
            selected = await drainSelection(await session.selection())
        } catch {
            selected = false
        }
        await connection.close(error: nil)
        return selected && !Task.isCancelled
    }

    /// YubiKit supplies the CTAPHID_CANCEL callback only with the first
    /// waiting-for-user keepalive. Keep the reader alive across cancellation:
    /// ending the stream early can leave the next HID session busy.
    static func drainSelection<Statuses: AsyncSequence & Sendable>(_ statuses: Statuses) async -> Bool
    where Statuses.Element == CTAP2.Status<Void> {
        let stop = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingOldest(1))
        // This task deliberately does not inherit the caller's cancellation.
        // Both it and the cancel write are joined before we close the device.
        let reader = Task {
            var cancelWrite: Task<Void, Never>?
            var selected = false
            do {
                for try await status in statuses {
                    switch status {
                    case .waitingForUser(let cancel):
                        if cancelWrite == nil {
                            cancelWrite = Task {
                                for await _ in stop.stream {
                                    await cancel()
                                    break
                                }
                            }
                        }
                    case .processing: break
                    case .finished: selected = true
                    }
                }
            } catch {
                // A cancelled command ends with an error. Older keys may
                // also reject selection and remain available in the list.
                selected = false
            }
            stop.continuation.finish()
            await cancelWrite?.value
            return selected
        }
        return await withTaskCancellationHandler {
            let selected = await reader.value
            return selected && !Task.isCancelled
        } onCancel: {
            stop.continuation.yield()
        }
    }

    /// The protocol's parameterless initializer has no interactive selector.
    convenience init() async throws(FIDOConnectionError) {
        try self.init(device: nil)
    }

    init(device choice: Device?) throws(FIDOConnectionError) {
        let manager = try Self.openManager()
        defer { IOHIDManagerClose(manager, 0) }
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        let selected: IOHIDDevice
        if let choice {
            guard let match = choice.match(in: devices, registryID: Self.registryID) else {
                throw .setupFailed(nil, SecurityKeyFailure.disconnected)
            }
            selected = match
        } else {
            guard let only = devices.first else { throw .noDevicesFound }
            guard devices.count == 1 else { throw .busy }
            selected = only
        }
        guard IOHIDDeviceGetProperty(selected, kIOHIDMaxInputReportSizeKey as CFString) as? Int == 64,
              IOHIDDeviceGetProperty(selected, kIOHIDMaxOutputReportSizeKey as CFString) as? Int == 64 else {
            throw .unsupported
        }
        guard IOHIDDeviceOpen(selected, 0) == kIOReturnSuccess else { throw .connectionLost }
        input = .allocate(capacity: 64)
        self.device = selected
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, input, mtu, { ctx, result, _, _, _, bytes, length in
            guard let ctx else { return }
            let connection = Unmanaged<SecurityKeyUSBConnection>.fromOpaque(ctx).takeUnretainedValue()
            guard result == kIOReturnSuccess, length == connection.mtu,
                  case .enqueued = connection.reports.continuation.yield(Data(bytes: bytes, count: length)) else {
                connection.stop(error: FIDOConnectionError.connectionLost)
                return
            }
        }, context)
        IOHIDDeviceRegisterRemovalCallback(device, { ctx, _, _ in
            guard let ctx else { return }
            Unmanaged<SecurityKeyUSBConnection>.fromOpaque(ctx).takeUnretainedValue().stop(error: FIDOConnectionError.connectionLost)
        }, context)
        drained.enter()
        IOHIDDeviceSetDispatchQueue(device, queue)
        // Keep the report buffer and callback context alive until IOKit drains.
        IOHIDDeviceSetCancelHandler(device) { [self] in
            IOHIDDeviceClose(device, 0)
            finishWrite(kIOReturnNotOpen)
            drained.leave()
        }
        IOHIDDeviceActivate(device)
        queue.asyncAfter(deadline: .now() + 60) { [weak self] in self?.stop(error: SecurityKeyFailure.timeout) }
    }

    deinit { input.deallocate() }

    private func stop(error: Error?) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !stopping else { return }
        stopping = true
        closeError = error
        reports.continuation.finish()
        IOHIDDeviceCancel(device)
    }

    func close(error: Error?) async {
        queue.async { self.stop(error: error) }
        _ = await waitUntilClosed()
    }

    func waitUntilClosed() async -> Error? {
        // Every caller, including an already-cancelled task, waits for the
        // device close. Notifications also work after the group has drained.
        await withCheckedContinuation { waiter in
            drained.notify(queue: queue) { waiter.resume(returning: self.closeError) }
        }
    }

    private func finishWrite(_ result: IOReturn) {
        dispatchPrecondition(condition: .onQueue(queue))
        let completion = pendingWrite?.completion
        pendingWrite = nil
        completion?.resume(returning: stopping ? kIOReturnNotOpen : result)
    }

    func send(_ packet: Data) async throws(FIDOConnectionError) {
        guard !Task.isCancelled else { throw .cancelled }
        guard !packet.isEmpty, packet.count <= mtu else { throw .transmitFailed(nil) }
        let report = packet + Data(count: mtu - packet.count)
        let status = await withCheckedContinuation { (completion: CheckedContinuation<IOReturn, Never>) in
            queue.async { [self] in
                guard !stopping else { completion.resume(returning: kIOReturnNotOpen); return }
                guard pendingWrite == nil else { completion.resume(returning: kIOReturnBusy); return }
                let bytes = report as NSData
                pendingWrite = (bytes, completion)
                let result = IOHIDDeviceSetReportWithCallback(
                    device, kIOHIDReportTypeOutput, 0, bytes.bytes.assumingMemoryBound(to: UInt8.self),
                    mtu, 5000, { ctx, status, _, _, _, _, _ in
                        guard let ctx else { return }
                        Unmanaged<SecurityKeyUSBConnection>.fromOpaque(ctx).takeUnretainedValue().finishWrite(status)
                    }, Unmanaged.passUnretained(self).toOpaque()
                )
                if result != kIOReturnSuccess { finishWrite(result) }
            }
        }
        guard !Task.isCancelled else { throw .cancelled }
        guard status != kIOReturnNotOpen else { throw .connectionLost }
        guard status != kIOReturnBusy else { throw .busy }
        guard status == kIOReturnSuccess else { throw .transmitFailed(nil) }
    }

    func receive() async throws(FIDOConnectionError) -> Data {
        var iterator = reports.stream.makeAsyncIterator()
        if let packet = await iterator.next() { return packet }
        if Task.isCancelled { throw .cancelled }
        throw .connectionLost
    }
}
#endif
