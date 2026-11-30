import Foundation
import IOKit
import IOUSBHost
import Network

/// USB direto: the tablet over USB without adb or USB debugging, through the
/// Android Open Accessory protocol (https://source.android.com/docs/core/interaction/accessories/aoa).
///
/// 1. An Android device is plugged in: the Mac asks it to switch to accessory
///    mode ("Screeaner" / "Screeaner"). Android then offers the Screeaner app,
///    once ("always open with Screeaner").
/// 2. The device comes back as Google 18D1:2D00/2D01 with one vendor interface
///    and two bulk endpoints. The Mac opens them.
/// 3. The link carries frames [type u8][length u32 BE][payload]: OPEN starts a
///    connection, DATA carries bytes, CLOSE ends it. Each connection is relayed
///    to this Mac's own server on 127.0.0.1, exactly like `adb reverse`, so the
///    stream, the pairing and the encryption are the same as on any other path.
///
/// Experimental and off by default: it changes the USB mode of every Android
/// device plugged in while on (file transfer is unavailable meanwhile).
final class UsbDirect {
    enum FrameType: UInt8 { case open = 1, data = 2, close = 3 }

    private let queue = DispatchQueue(label: "screeaner.usbdirect", qos: .userInteractive)
    private var enabled = false
    /// locationIDs we already asked to switch, so a refusal is not retried until replugged.
    private var asked = Set<UInt32>()
    private var link: AccessoryLink?

    /// Main queue: a short status for the menu ("" when off or idle).
    var onStatus: ((String) -> Void)?

    /// Android vendors (USB IDs) worth asking. Other devices are never touched.
    private static let androidVendors: Set<Int> = [
        0x04E8, // Samsung
        0x18D1, // Google
        0x2717, // Xiaomi
        0x22B8, // Motorola
        0x2A70, // OnePlus
        0x17EF, // Lenovo
        0x12D1, // Huawei
        0x22D9, // OPPO / realme
        0x0FCE, // Sony
        0x1004, // LG
        0x0B05, // ASUS
        0x2B0E, // Nothing / Nubia
        0x1EBF, // Honor
        0x2D95, // vivo
    ]
    private static let accessoryProducts: Set<Int> = [0x2D00, 0x2D01]

    func setEnabled(_ on: Bool) {
        queue.async {
            self.enabled = on
            if !on {
                self.link?.stop()
                self.link = nil
                self.asked.removeAll()
                self.status("")
            }
        }
    }

    /// Called every couple of seconds: finds an accessory to open, or a device to switch.
    func poll() {
        queue.async { self.scan() }
    }

    private func status(_ text: String) {
        DispatchQueue.main.async { self.onStatus?(text) }
    }

    // MARK: - Queue

    private func scan() {
        guard enabled else { return }
        if let link, link.isAlive { return }
        link = nil

        let devices = Self.services("IOUSBHostDevice")
        defer { devices.forEach { IOObjectRelease($0) } }
        var present = Set<UInt32>()
        for device in devices {
            guard let vendor = Self.intProperty(device, "idVendor"),
                  let product = Self.intProperty(device, "idProduct")
            else { continue }
            let location = UInt32(truncatingIfNeeded: Self.intProperty(device, "locationID") ?? 0)
            present.insert(location)
            if vendor == 0x18D1 && Self.accessoryProducts.contains(product) {
                openAccessory(device)
                if link != nil { return }
            } else if Self.androidVendors.contains(vendor), !asked.contains(location) {
                asked.insert(location)
                switchToAccessory(device)
            }
        }
        // Unplugged devices may be asked again next time.
        asked = asked.intersection(present)
    }

    /// AOA: GET_PROTOCOL, the identifying strings, then START. The device re-enumerates.
    private func switchToAccessory(_ service: io_service_t) {
        let device: IOUSBHostDevice
        do {
            device = try IOUSBHostDevice(__ioService: service, options: [], queue: queue, interestHandler: nil)
        } catch {
            do {
                device = try IOUSBHostDevice(__ioService: service, options: [.deviceSeize], queue: queue, interestHandler: nil)
            } catch {
                status("USB direto: o macOS não liberou o aparelho (\(error.localizedDescription))")
                return
            }
        }
        defer { device.destroy() }

        let version = NSMutableData(length: 2)!
        var transferred = 0
        do {
            try device.__sendDeviceRequest(
                Self.request(type: 0xC0, request: 51, index: 0, length: 2),
                data: version, bytesTransferred: &transferred, completionTimeout: 1
            )
        } catch {
            return // not an Android device that speaks AOA: leave it alone
        }
        let bytes = version.bytes.assumingMemoryBound(to: UInt8.self)
        let protocolVersion = Int(bytes[0]) | Int(bytes[1]) << 8
        guard transferred == 2, protocolVersion >= 1 else { return }

        let strings = [
            "Screeaner", "Screeaner", "Screeaner: o tablet como monitor do Mac", "1",
            "https://github.com/luhno/Screeaner/releases/latest", "screeaner",
        ]
        do {
            for (index, text) in strings.enumerated() {
                let data = NSMutableData(data: Data(text.utf8) + Data([0]))
                try device.__sendDeviceRequest(
                    Self.request(type: 0x40, request: 52, index: UInt16(index), length: UInt16(data.length)),
                    data: data, bytesTransferred: nil, completionTimeout: 1
                )
            }
            try device.__sendDeviceRequest(
                Self.request(type: 0x40, request: 53, index: 0, length: 0),
                data: nil, bytesTransferred: nil, completionTimeout: 1
            )
            status("USB direto: tablet trocando para o modo acessório…")
        } catch {
            status("USB direto: o tablet recusou o modo acessório (\(error.localizedDescription))")
        }
    }

    private func openAccessory(_ device: io_service_t) {
        guard let location = Self.intProperty(device, "locationID") else { return }
        let interfaces = Self.services("IOUSBHostInterface").filter { service in
            let match = Self.intProperty(service, "locationID") == location
                && Self.intProperty(service, "bInterfaceNumber") == 0
            if !match { IOObjectRelease(service) }
            return match
        }
        guard let service = interfaces.first else { return }
        defer { interfaces.forEach { IOObjectRelease($0) } }
        do {
            let opened = try AccessoryLink(service: service) { [weak self] text in self?.status(text) }
            link = opened
            opened.start()
            status("USB direto: conectado")
        } catch {
            status("USB direto: não deu para abrir o tablet (\(error.localizedDescription))")
        }
    }

    // MARK: - IOKit helpers

    private static func request(type: UInt8, request: UInt8, index: UInt16, length: UInt16) -> IOUSBDeviceRequest {
        IOUSBDeviceRequest(bmRequestType: type, bRequest: request, wValue: 0, wIndex: index, wLength: length)
    }

    private static func services(_ className: String) -> [io_service_t] {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var result: [io_service_t] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            result.append(service)
        }
        return result
    }

    private static func intProperty(_ service: io_service_t, _ key: String) -> Int? {
        let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? NSNumber)?.intValue
    }
}

/// One open accessory: the two bulk pipes and the relay to this Mac's server.
private final class AccessoryLink {
    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe
    private let output: IOUSBHostPipe
    private let writeQueue = DispatchQueue(label: "screeaner.usbdirect.write", qos: .userInteractive)
    private let relayQueue = DispatchQueue(label: "screeaner.usbdirect.relay", qos: .userInteractive)
    private let report: (String) -> Void
    private var tcp: NWConnection?        // relayQueue
    private let lock = NSLock()
    private var alive = true               // lock

    var isAlive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return alive
    }

    init(service: io_service_t, report: @escaping (String) -> Void) throws {
        self.report = report
        interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
        var inAddress: Int?
        var outAddress: Int?
        let configuration = interface.configurationDescriptor
        let descriptor = interface.interfaceDescriptor
        var endpoint = IOUSBGetNextEndpointDescriptor(configuration, descriptor, nil)
        while let current = endpoint {
            let address = Int(current.pointee.bEndpointAddress)
            if current.pointee.bmAttributes & 0x03 == 0x02 { // bulk
                if address & 0x80 != 0 { inAddress = inAddress ?? address } else { outAddress = outAddress ?? address }
            }
            endpoint = IOUSBGetNextEndpointDescriptor(configuration, descriptor, UnsafePointer(OpaquePointer(current)))
        }
        guard let inAddress, let outAddress else {
            interface.destroy()
            throw NSError(domain: "Screeaner", code: 1, userInfo: [NSLocalizedDescriptionKey: "sem endpoints bulk"])
        }
        input = try interface.copyPipe(withAddress: inAddress)
        output = try interface.copyPipe(withAddress: outAddress)
    }

    func start() {
        Thread { [weak self] in self?.readLoop() }.start()
    }

    func stop() {
        lock.lock()
        let wasAlive = alive
        alive = false
        lock.unlock()
        guard wasAlive else { return }
        // Destroying the interface fails the pending transfers, which ends the read loop.
        interface.destroy()
        relayQueue.async {
            self.tcp?.cancel()
            self.tcp = nil
        }
    }

    // MARK: USB -> relay

    private func readLoop() {
        var pending = Data()
        let buffer = NSMutableData(length: 64 * 1024)!
        while isAlive {
            var count = 0
            do {
                try input.__sendIORequest(with: buffer, bytesTransferred: &count, completionTimeout: 0)
            } catch {
                if isAlive { report("USB direto: tablet desconectado") }
                stop()
                return
            }
            guard count > 0 else { continue }
            pending.append(buffer.bytes.assumingMemoryBound(to: UInt8.self), count: count)
            while pending.count >= 5 {
                let start = pending.startIndex
                let type = pending[start]
                let length = Int(pending[start + 1]) << 24 | Int(pending[start + 2]) << 16
                    | Int(pending[start + 3]) << 8 | Int(pending[start + 4])
                guard pending.count >= 5 + length else { break }
                let payload = pending.subdata(in: (start + 5)..<(start + 5 + length))
                pending.removeSubrange(start..<(start + 5 + length))
                handle(UsbDirect.FrameType(rawValue: type), payload)
            }
        }
    }

    private func handle(_ type: UsbDirect.FrameType?, _ payload: Data) {
        relayQueue.async {
            switch type {
            case .open:
                self.tcp?.cancel()
                let tcp = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Proto.port)!, using: .tcp)
                self.tcp = tcp
                tcp.stateUpdateHandler = { [weak self, weak tcp] state in
                    switch state {
                    case .failed, .cancelled:
                        guard let self, let tcp else { return }
                        self.relayQueue.async {
                            if self.tcp === tcp {
                                self.tcp = nil
                                self.send(.close, Data())
                            }
                        }
                    default:
                        break
                    }
                }
                tcp.start(queue: self.relayQueue)
                self.receive(tcp)
            case .data:
                self.tcp?.send(content: payload, completion: .idempotent)
            case .close:
                self.tcp?.cancel()
                self.tcp = nil
            case nil:
                break
            }
        }
    }

    // MARK: relay -> USB

    private func receive(_ tcp: NWConnection) {
        tcp.receive(minimumIncompleteLength: 1, maximumLength: 60 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty, self.tcp === tcp { self.send(.data, data) }
            if complete || error != nil {
                tcp.cancel()
                return
            }
            self.receive(tcp)
        }
    }

    /// Frames go out in order on one queue. A transfer whose size is a multiple of the
    /// USB packet size would leave the tablet's read waiting for more, so those are split.
    private func send(_ type: UsbDirect.FrameType, _ payload: Data) {
        writeQueue.async {
            guard self.isAlive else { return }
            if (5 + payload.count) % 512 == 0, payload.count > 1 {
                self.write(type, payload.prefix(payload.count - 1))
                self.write(type, payload.suffix(1))
            } else {
                self.write(type, payload)
            }
        }
    }

    private func write(_ type: UsbDirect.FrameType, _ payload: Data) {
        var frame = Data(capacity: 5 + payload.count)
        frame.append(type.rawValue)
        let length = UInt32(payload.count)
        frame.append(contentsOf: [UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        frame.append(payload)
        let data = NSMutableData(data: frame)
        var sent = 0
        do {
            try output.__sendIORequest(with: data, bytesTransferred: &sent, completionTimeout: 2)
        } catch {
            report("USB direto: falha ao enviar (\(error.localizedDescription))")
            stop()
        }
    }
}
