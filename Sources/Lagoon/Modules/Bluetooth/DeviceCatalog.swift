import AppKit
import IOBluetooth
import IOKit
import UniformTypeIdentifiers

/// How a device is drawn: a model-specific system glyph, or one of the
/// Apple accessories macOS has no glyph for, drawn by `DeviceArtView`.
enum DeviceArt: Equatable {
    /// A product photo file from macOS's own Bluetooth UI resources.
    case photo(String)
    case symbol(String)
    case magicKeyboard(numpad: Bool)
    case magicTrackpad

    var logName: String {
        switch self {
        case .photo(let p): "photo:" + (p as NSString).lastPathComponent
        case .symbol(let s): s
        case .magicKeyboard(let n): n ? "magicKeyboard+numpad" : "magicKeyboard"
        case .magicTrackpad: "magicTrackpad"
        }
    }
}

/// Resolves the artwork for a Bluetooth device.
///
/// Apple accessories are matched by vendor:product ID. macOS's own type
/// database (CoreTypes) maps those IDs to per-model glyphs: AirPods 4,
/// AirPods Pro 3, AirPods Max, Studio Buds, Powerbeats Pro, Magic Mouse and
/// so on. That data is read once, lazily, so new models macOS learns about
/// show up without an app update. Keyboards and trackpads come from a small
/// table; anything else falls back to the name, then the device class.
enum DeviceCatalog {
    static let appleVendor: UInt16 = 0x004C
    private static let tagClass = UTTagClass(rawValue: "public.bluetooth-vendor-product-id")

    static func art(for device: IOBluetoothDevice) -> DeviceArt {
        let ids = productIDs(for: device)
        let name = (device.name ?? "").lowercased()
        if let ids, let art = art(vendor: ids.vendor, product: ids.product, color: colorID(for: device)) { return art }
        if let art = art(name: name) { return art }
        if let photo = genericPhoto(major: device.deviceClassMajor, minor: device.deviceClassMinor, name: name) {
            return .photo(photo)
        }
        return .symbol(classSymbol(major: device.deviceClassMajor, minor: device.deviceClassMinor, name: name))
    }

    static func art(vendor: UInt16, product: UInt16, color: UInt8? = nil) -> DeviceArt? {
        if vendor == appleVendor || vendor == 0x05AC, let photo = photo(product: product, color: color) {
            return .photo(photo)
        }
        if vendor == appleVendor {
            if let keyboard = magicKeyboards[product] { return .magicKeyboard(numpad: keyboard) }
            if magicTrackpads.contains(product) { return .magicTrackpad }
        }
        if let symbol = typeSymbol(vendor: vendor, product: product) { return .symbol(symbol) }
        if vendor == appleVendor, magicMice.contains(product) { return available("magicmouse.fill") }
        return nil
    }

    // MARK: Product IDs

    /// IOBluetoothDevice's private `vendorID` / `productID` (Device ID
    /// profile), guarded; then the HID service in the IORegistry, which
    /// keyboards, mice and trackpads publish.
    static func productIDs(for device: IOBluetoothDevice) -> (vendor: UInt16, product: UInt16)? {
        func read(_ name: String) -> UInt16? {
            let sel = NSSelectorFromString(name)
            guard device.responds(to: sel) else { return nil }
            typealias Getter = @convention(c) (AnyObject, Selector) -> UInt16
            let v = unsafeBitCast(device.method(for: sel), to: Getter.self)(device, sel)
            return v == 0 ? nil : v
        }
        if let product = read("productID") ?? read("PnPProductID"),
           let vendor = read("vendorID") ?? read("PnPVendorID") {
            return (vendor, product)
        }
        guard let address = device.addressString else { return nil }
        return registryIDs(address: address)
    }

    private static func registryIDs(address: String) -> (vendor: UInt16, product: UInt16)? {
        let want = address.lowercased().replacingOccurrences(of: ":", with: "-")
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("AppleDeviceManagementHIDEventService"),
                                           &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var service = IOIteratorNext(iter)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iter) }
            func prop(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()
            }
            guard let addr = prop("DeviceAddress") as? String,
                  addr.lowercased().replacingOccurrences(of: ":", with: "-") == want,
                  let vendor = prop("VendorID") as? Int, let product = prop("ProductID") as? Int,
                  vendor > 0, product > 0 else { continue }
            return (UInt16(truncatingIfNeeded: vendor), UInt16(truncatingIfNeeded: product))
        }
        return nil
    }

    /// Enclosure colour (private `colorID`, guarded), used to pick e.g. the
    /// black Magic Mouse photo.
    private static func colorID(for device: IOBluetoothDevice) -> UInt8? {
        let sel = NSSelectorFromString("colorID")
        guard device.responds(to: sel) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt8
        return unsafeBitCast(device.method(for: sel), to: Getter.self)(device, sel)
    }

    // MARK: Product photos

    /// macOS's Bluetooth UI keeps a photo of every Apple and Beats accessory
    /// it knows, indexed by product ID in `AssetPaths*.plist`. Read once,
    /// lazily, so new models arrive with OS updates.
    private static let photoRoot = "/System/Library/PrivateFrameworks/CoreBluetoothUI.framework/Versions/A/Resources"
    private struct PhotoEntry { let image: String?; let colors: [UInt8: String]; let clone: UInt16?; let bundle: String? }
    private static let photos: [UInt16: PhotoEntry] = loadPhotos()

    private static func hex(_ s: String) -> UInt64? {
        UInt64(s.lowercased().replacingOccurrences(of: "0x", with: ""), radix: 16)
    }

    private static func loadPhotos() -> [UInt16: PhotoEntry] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: photoRoot)) ?? []
        var out: [UInt16: PhotoEntry] = [:]
        // Main table first; the per-model files are newer and win.
        let plists = files.filter { $0.hasPrefix("AssetPaths") && $0.hasSuffix(".plist") }
            .sorted { a, _ in a == "AssetPaths.plist" }
        for file in plists {
            guard let dict = NSDictionary(contentsOfFile: photoRoot + "/" + file) as? [String: Any] else { continue }
            for (key, value) in dict {
                guard let pid = hex(key), pid <= 0xFFFF, let e = value as? [String: Any] else { continue }
                var colors: [UInt8: String] = [:]
                for (c, img) in (e["Color"] as? [String: String]) ?? [:] {
                    if let c = hex(c), c <= 0xFF { colors[UInt8(c)] = img }
                }
                let clone = (e["Clone"] as? String).flatMap(hex).map { UInt16(truncatingIfNeeded: $0) }
                out[UInt16(pid)] = PhotoEntry(image: e["ImageName"] as? String, colors: colors,
                                             clone: clone, bundle: e["Bundle"] as? String)
            }
        }
        return out
    }

    static func photo(product: UInt16, color: UInt8?) -> String? {
        var pid = product
        var hops = 0
        while let entry = photos[pid] {
            let name = color.flatMap { entry.colors[$0] } ?? entry.image
            if let name, let path = resolve(name, bundle: entry.bundle) { return path }
            guard let clone = entry.clone, hops < 4 else { return nil }
            pid = clone; hops += 1
        }
        return nil
    }

    private static func resolve(_ name: String, bundle: String?) -> String? {
        let dirs = bundle.map { [$0 + "/Contents/Resources", $0] } ?? [photoRoot]
        for dir in dirs {
            let path = dir + "/" + name
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        return nil
    }

    /// Generic photos for non-Apple devices of a known kind.
    private static func genericPhoto(major: UInt32, minor: UInt32, name: String) -> String? {
        let file: String
        if major == UInt32(kBluetoothDeviceClassMajorAudio) {
            file = minor == 0x05 ? "Generic-Speakers.png"
                : (name.contains("bud") || name.contains("ear") ? "Generic-Earbuds.icns" : "Generic-Headphones.png")
        } else if major == UInt32(kBluetoothDeviceClassMajorPeripheral) {
            if minor & 0x10 != 0 && minor & 0x20 == 0 { file = "Generic-Keyboard.icns" }
            else if minor & 0x20 != 0, !name.contains("trackpad") { file = "Generic-Mouse.icns" }
            else if minor & 0x30 == 0 { file = "Generic-GameController.png" }
            else { return nil }
        } else { return nil }
        return resolve(file, bundle: nil)
    }

    // MARK: Apple accessory tables

    /// Product ID → has a numeric keypad.
    private static let magicKeyboards: [UInt16: Bool] = [
        0x0255: false, // Apple Wireless Keyboard (2015)
        0x0267: false, // Magic Keyboard
        0x026C: true,  // Magic Keyboard with Numeric Keypad
        0x029A: false, // Magic Keyboard with Touch ID
        0x029C: false, // Magic Keyboard with Touch ID (alt)
        0x029F: true,  // Magic Keyboard with Touch ID and Numeric Keypad
        0x0320: false, // Magic Keyboard (USB-C)
        0x0321: false, // Magic Keyboard with Touch ID (USB-C)
        0x0322: true,  // Magic Keyboard with Touch ID and Numeric Keypad (USB-C)
    ]
    private static let magicTrackpads: Set<UInt16> = [0x030E, 0x0265, 0x0324]
    private static let magicMice: Set<UInt16> = [0x030D, 0x0269, 0x0323]

    // MARK: CoreTypes

    /// "com.apple.airpods-pro" → ("airpods.pro.gen1", conforms to).
    private struct TypeEntry { let symbol: String?; let parents: [String] }
    private static let types: [String: TypeEntry] = loadTypes()

    private static func typeSymbol(vendor: UInt16, product: UInt16) -> String? {
        guard let type = UTType(tag: "\(vendor):\(product)", tagClass: tagClass, conformingTo: nil),
              type.isDeclared else { return nil }
        // Newer models often declare no glyph of their own and inherit the
        // previous generation's (AirPods Pro 2 → AirPods Pro).
        var queue = [type.identifier]
        var seen = Set<String>()
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard seen.insert(id).inserted, let entry = types[id] else { continue }
            if let s = entry.symbol {
                if !s.hasSuffix(".fill"), NSImage(systemSymbolName: s + ".fill", accessibilityDescription: nil) != nil {
                    return s + ".fill"
                }
                if NSImage(systemSymbolName: s, accessibilityDescription: nil) != nil { return s }
            }
            queue += entry.parents
        }
        return nil
    }

    private static func loadTypes() -> [String: TypeEntry] {
        let root = URL(fileURLWithPath: "/System/Library/CoreServices/CoreTypes.bundle/Contents")
        var plists = [root.appendingPathComponent("Info.plist")]
        let library = root.appendingPathComponent("Library")
        if let bundles = try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil) {
            plists += bundles.filter { $0.pathExtension == "bundle" }
                .map { $0.appendingPathComponent("Contents/Info.plist") }
        }
        var out: [String: TypeEntry] = [:]
        for url in plists {
            guard let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let decls = plist["UTExportedTypeDeclarations"] as? [[String: Any]] else { continue }
            for decl in decls {
                guard let id = decl["UTTypeIdentifier"] as? String,
                      id.hasPrefix("com.apple."), !id.hasSuffix("charging-case") else { continue }
                let icons = decl["UTTypeIcons"] as? [String: Any]
                // The "hero" glyph is the filled one where there is one
                // (magicmouse.fill); it reads better as white on black.
                let symbol = (icons?["UTTypeSymbolHeroName"] as? String) ?? (icons?["UTTypeSymbolName"] as? String)
                let parents: [String]
                switch decl["UTTypeConformsTo"] {
                case let s as String: parents = [s]
                case let a as [String]: parents = a
                default: parents = []
                }
                // Only device types matter; skip document types to keep this small.
                let spec = decl["UTTypeTagSpecification"] as? [String: Any]
                let isDevice = spec?["public.bluetooth-vendor-product-id"] != nil
                    || parents.contains { $0.contains("device") || $0.hasPrefix("com.apple.airpods") || $0.hasPrefix("com.apple.beats") || $0.hasPrefix("com.apple.power-beats") }
                guard isDevice else { continue }
                out[id] = TypeEntry(symbol: symbol, parents: parents)
            }
        }
        return out
    }

    // MARK: Fallbacks

    static func art(name: String) -> DeviceArt? {
        if name.contains("magic keyboard") || name.contains("wireless keyboard") {
            return .magicKeyboard(numpad: name.contains("numeric") || name.contains("keypad"))
        }
        if name.contains("magic trackpad") { return .magicTrackpad }
        let candidates: [String]
        if name.contains("magic mouse") { candidates = ["magicmouse.fill"] }
        else if name.contains("airpods max") { candidates = ["airpods.max", "airpodsmax"] }
        else if name.contains("airpods pro") { candidates = ["airpods.pro", "airpodspro"] }
        else if name.contains("airpods") { candidates = ["airpods.gen4", "airpods.gen3", "airpods"] }
        else if name.contains("powerbeats pro") { candidates = ["beats.powerbeatspro"] }
        else if name.contains("powerbeats") { candidates = ["beats.powerbeats"] }
        else if name.contains("studio buds") { candidates = ["beats.studiobuds"] }
        else if name.contains("fit pro") { candidates = ["beats.fit.pro"] }
        else if name.contains("solo buds") { candidates = ["beats.solobuds"] }
        else if name.contains("beats pill") { candidates = ["beats.pill.fill"] }
        else if name.contains("beats flex") || name.contains("beatsx") { candidates = ["beats.earphones"] }
        else if name.contains("beats") { candidates = ["beats.headphones"] }
        else if name.contains("pencil") { candidates = ["applepencil"] }
        else { return nil }
        return candidates.lazy.compactMap { available($0) }.first
    }

    static func classSymbol(major: UInt32, minor: UInt32, name: String) -> String {
        let candidates: [String]
        if major == UInt32(kBluetoothDeviceClassMajorAudio) {
            // Minor 0x06 headphones, 0x05 loudspeaker, 0x01 headset.
            candidates = minor == 0x05 ? ["hifispeaker.fill", "speaker.wave.2.fill"] : ["headphones"]
        } else if major == UInt32(kBluetoothDeviceClassMajorPeripheral) {
            if name.contains("trackpad") { candidates = ["rectangle.and.hand.point.up.left.fill", "computermouse.fill"] }
            else if minor & 0x10 != 0 && minor & 0x20 == 0 { candidates = ["keyboard.fill", "keyboard"] }
            else if minor & 0x20 != 0 { candidates = ["computermouse.fill", "computermouse"] }
            else { candidates = ["gamecontroller.fill", "gamecontroller"] }
        } else if major == UInt32(kBluetoothDeviceClassMajorPhone) {
            candidates = ["iphone"]
        } else {
            candidates = ["dot.radiowaves.left.and.right"]
        }
        return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
            ?? "dot.radiowaves.left.and.right"
    }

    private static func available(_ symbol: String) -> DeviceArt? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil ? .symbol(symbol) : nil
    }
}
