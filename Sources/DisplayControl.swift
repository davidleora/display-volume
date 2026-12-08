import Foundation
import IOKit

private typealias CreateService = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
private typealias TransferI2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

private enum AVService {
    static let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    static let create = symbol("IOAVServiceCreateWithService", as: CreateService.self)
    static let write = symbol("IOAVServiceWriteI2C", as: TransferI2C.self)
    static let read = symbol("IOAVServiceReadI2C", as: TransferI2C.self)

    static var isAvailable: Bool { create != nil && write != nil && read != nil }

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }
}

final class ExternalDisplay {
    let id: UInt64
    let name: String
    private let service: CFTypeRef
    private let queue: DispatchQueue
    private var pending: UInt16?

    private init(id: UInt64, name: String, service: CFTypeRef) {
        self.id = id
        self.name = name
        self.service = service
        queue = DispatchQueue(label: "display-volume.ddc.\(id)")
    }

    static func all() -> [ExternalDisplay] {
        guard AVService.isAvailable, let create = AVService.create else { return [] }
        var names: [String: String] = [:]
        for framebuffer in services(matching: "IOMobileFramebuffer") {
            defer { IOObjectRelease(framebuffer) }
            guard let attributes = property(framebuffer, "DisplayAttributes") as? [String: Any],
                  let product = attributes["ProductAttributes"] as? [String: Any],
                  let node = parentName(of: framebuffer) else { continue }
            names[node] = product["ProductName"] as? String ?? "Display"
        }
        var displays: [ExternalDisplay] = []
        for proxy in services(matching: "DCPAVServiceProxy") {
            defer { IOObjectRelease(proxy) }
            guard property(proxy, "Location") as? String == "External",
                  let node = parentName(of: proxy)?.split(separator: ":").first.map(String.init),
                  let name = names[node],
                  let service = create(kCFAllocatorDefault, proxy)?.takeRetainedValue() else { continue }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(proxy, &id)
            displays.append(ExternalDisplay(id: id, name: name, service: service))
        }
        return displays.sorted { $0.name < $1.name }
    }

    func readBrightness(completion: @escaping (BrightnessLevel?) -> Void) {
        queue.async { [self] in
            let level = read(vcp: DDC.brightness).map { BrightnessLevel(value: $0.current, max: $0.max) }
            DispatchQueue.main.async { completion(level) }
        }
    }

    func writeBrightness(_ value: UInt16) {
        queue.async { [self] in
            let first = pending == nil
            pending = value
            guard first else { return }
            queue.async { [self] in
                guard let value = pending else { return }
                pending = nil
                write(vcp: DDC.brightness, value: value)
            }
        }
    }

    private func write(vcp: UInt8, value: UInt16) {
        var packet = DDC.setRequest(vcp: vcp, value: value)
        for _ in 0..<2 {
            _ = AVService.write?(service, 0x37, 0x51, &packet, UInt32(packet.count))
            usleep(10_000)
        }
    }

    private func read(vcp: UInt8) -> (current: UInt16, max: UInt16)? {
        for _ in 0..<4 {
            var request = DDC.getRequest(vcp: vcp)
            guard AVService.write?(service, 0x37, 0x51, &request, UInt32(request.count)) == kIOReturnSuccess else {
                usleep(20_000)
                continue
            }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 12)
            if AVService.read?(service, 0x37, 0x51, &reply, UInt32(reply.count)) == kIOReturnSuccess,
               let result = DDC.parseReply(reply, vcp: vcp) {
                return result
            }
            usleep(20_000)
        }
        return nil
    }

    private static func services(matching className: String) -> [io_service_t] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [io_service_t] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            result.append(entry)
        }
        return result
    }

    private static func parentName(of entry: io_registry_entry_t) -> String? {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parent) }
        var name = [CChar](repeating: 0, count: 128)
        guard IORegistryEntryGetName(parent, &name) == KERN_SUCCESS else { return nil }
        return String(cString: name)
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
