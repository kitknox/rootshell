#if targetEnvironment(macCatalyst) && STANDALONE
import Foundation
import IOKit.hid
import YubiKit

/// Standard USB FIDO usage page, independent of the manufacturer. The bundled
/// CTAP implementation handles channel allocation, framing and PIN encryption.
/// Require one unambiguous device before any PIN exchange or credential creation.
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

    init() async throws(FIDOConnectionError) {
        let manager = IOHIDManagerCreate(nil, IOHIDManagerOptions.independentDevices.rawValue)
        let filter: [String: Any] = [
            kIOHIDDeviceUsagePageKey: 0xf1d0, kIOHIDDeviceUsageKey: 1, kIOHIDTransportKey: "USB"
        ]
        IOHIDManagerSetDeviceMatching(manager, filter as CFDictionary)
        guard IOHIDManagerOpen(manager, 0) == kIOReturnSuccess else { throw .connectionLost }
        defer { IOHIDManagerClose(manager, 0) }
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, let selected = devices.first else {
            throw .noDevicesFound
        }
        guard devices.count == 1 else { throw .busy }
        guard IOHIDDeviceGetProperty(selected, kIOHIDMaxInputReportSizeKey as CFString) as? Int == 64,
              IOHIDDeviceGetProperty(selected, kIOHIDMaxOutputReportSizeKey as CFString) as? Int == 64 else {
            throw .unsupported
        }
        guard IOHIDDeviceOpen(selected, 0) == kIOReturnSuccess else { throw .connectionLost }
        input = .allocate(capacity: 64)
        device = selected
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
