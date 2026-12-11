import Foundation
import IOKit

/// Temperaturas de los sensores del chip (Apple silicon), las mismas que leen apps como
/// Stats o iStat Menus. Apple no tiene una API pública para esto: se usan las funciones de
/// IOKit para sensores HID, buscadas en tiempo de ejecución. Si un día desaparecen, no hay
/// temperatura y nada más falla.
enum Thermals {
    struct Reading { var name: String; var celsius: Double }

    /// CPU: media y máximo de los sensores del procesador.
    static func cpu() -> (average: Double, maximum: Double)? {
        let all = readings()
        // «tdie» en M1/M2; «ACC MTR Temp» (núcleos de rendimiento y eficiencia) en otros chips.
        var values = all.filter { $0.name.contains("tdie") }.map(\.celsius)
        if values.isEmpty { values = all.filter { $0.name.contains("MTR Temp") }.map(\.celsius) }
        values = values.filter { $0 > 5 && $0 < 130 }
        guard !values.isEmpty else { return nil }
        return (values.reduce(0, +) / Double(values.count), values.max()!)
    }

    /// El SSD interno (sensor de la memoria NAND).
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
        // Página 0xff00, uso 5: sensores de temperatura.
        setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        guard let services = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return [] }
        return services.compactMap { service in
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = copyEvent(service, temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            return Reading(name: name, celsius: floatValue(event, Int32(temperatureEvent << 16)))
        }
    }
}
