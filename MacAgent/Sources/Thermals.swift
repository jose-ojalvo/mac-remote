import Foundation
import IOKit

/// Chip sensor temperatures (Apple silicon), the same ones apps like
/// Stats or iStat Menus read. Apple has no public API for this: the IOKit functions
/// for HID sensors are used, looked up at runtime. If they disappear one day, there's no
/// temperature and nothing else breaks.
enum Thermals {
    struct Reading { var name: String; var celsius: Double }

    /// CPU: average and maximum of the processor sensors.
    static func cpu() -> (average: Double, maximum: Double)? {
        let all = readings()
        // «tdie» on M1/M2; «ACC MTR Temp» (performance and efficiency cores) on other chips.
        var values = all.filter { $0.name.contains("tdie") }.map(\.celsius)
        if values.isEmpty { values = all.filter { $0.name.contains("MTR Temp") }.map(\.celsius) }
        values = values.filter { $0 > 5 && $0 < 130 }
        guard !values.isEmpty else { return nil }
        return (values.reduce(0, +) / Double(values.count), values.max()!)
    }

    /// The internal SSD (NAND memory sensor).
    static func internalSSD() -> Double? {
        let values = readings().filter { $0.name.contains("NAND") }.map(\.celsius).filter { $0 > 5 && $0 < 130 }
        return values.max()
    }

    static func text(_ celsius: Double) -> String {
        "\(Int(celsius.rounded())) °C"
    }

    private typealias CreateFunction = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFunction = @convention(c) (AnyObject, CFDictionary) -> Void
    private typealias CopyServicesFunction = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFunction = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFunction = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias FloatValueFunction = @convention(c) (AnyObject, Int32) -> Double

    private static let temperatureEvent: Int64 = 15

    static func readings() -> [Reading] {
        guard let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let createSymbol = dlsym(iokit, "IOHIDEventSystemClientCreate"),
              let matchingSymbol = dlsym(iokit, "IOHIDEventSystemClientSetMatching"),
              let servicesSymbol = dlsym(iokit, "IOHIDEventSystemClientCopyServices"),
              let propertySymbol = dlsym(iokit, "IOHIDServiceClientCopyProperty"),
              let eventSymbol = dlsym(iokit, "IOHIDServiceClientCopyEvent"),
              let floatSymbol = dlsym(iokit, "IOHIDEventGetFloatValue")
        else { return [] }
        let create = unsafeBitCast(createSymbol, to: CreateFunction.self)
        let setMatching = unsafeBitCast(matchingSymbol, to: SetMatchingFunction.self)
        let copyServices = unsafeBitCast(servicesSymbol, to: CopyServicesFunction.self)
        let copyProperty = unsafeBitCast(propertySymbol, to: CopyPropertyFunction.self)
        let copyEvent = unsafeBitCast(eventSymbol, to: CopyEventFunction.self)
        let floatValue = unsafeBitCast(floatSymbol, to: FloatValueFunction.self)

        guard let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return [] }
        // Page 0xff00, usage 5: temperature sensors.
        setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        guard let services = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return [] }
        return services.compactMap { service in
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = copyEvent(service, temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            return Reading(name: name, celsius: floatValue(event, Int32(temperatureEvent << 16)))
        }
    }
}
