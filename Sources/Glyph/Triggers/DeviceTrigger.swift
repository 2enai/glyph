import Foundation
import GlyphCore
import IOKit.hid

/// Listens to buttons on external HID hardware: foot pedals, macro pads, presenters,
/// gamepads, USB/Bluetooth buttons.
@MainActor
final class DeviceTrigger {
    enum Event { case down, up }

    var onButton: ((Event) -> Void)?
    /// Somebody pressed a key that cannot be used while a button was being learned.
    var onUnusable: (() -> Void)?
    private(set) var needsPermission = false
    private var manager: IOHIDManager?
    private var binding: DeviceBinding?
    private var learning: ((DeviceBinding) -> Void)?
    private var isDown = false

    /// Pass nil to stop listening.
    func bind(_ binding: DeviceBinding?) {
        self.binding = binding
        learning = nil
        restart()
    }

    /// Reports the next button pressed on any external device.
    func learn(_ found: @escaping (DeviceBinding) -> Void) {
        learning = found
        restart()
    }

    func stopLearning() {
        guard learning != nil else { return }
        learning = nil
        restart()
    }

    private func restart() {
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        isDown = false
        needsPermission = false
        guard binding != nil || learning != nil else { return }

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        if learning == nil, let binding {
            // Only the bound device, so nothing else is ever listened to.
            let match = [kIOHIDVendorIDKey: binding.vendorID, kIOHIDProductIDKey: binding.productID]
            IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        } else {
            IOHIDManagerSetDeviceMatching(manager, nil)
        }
        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            let me = Unmanaged<DeviceTrigger>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { me.received(value) }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let status = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        needsPermission = status == kIOReturnNotPermitted
            || IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted
        self.manager = manager
    }

    func requestPermission() { IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }

    private func received(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let page = Int(IOHIDElementGetUsagePage(element)), usage = Int(IOHIDElementGetUsage(element))
        // Buttons only: pointer movement, scroll wheels and key-array filler are noise.
        guard [0x07, 0x09, 0x0C].contains(page) || page >= 0xFF00, usage > 0, usage != 0xFFFF_FFFF,
              IOHIDElementGetLogicalMax(element) - IOHIDElementGetLogicalMin(element) <= 1 || page == 0x07 || page == 0x0C
        else { return }
        let pressed = IOHIDValueGetIntegerValue(value) != 0
        let device = IOHIDElementGetDevice(element)
        func property(_ key: String) -> Any? { IOHIDDeviceGetProperty(device, key as CFString) }
        guard let vendor = property(kIOHIDVendorIDKey) as? Int, let product = property(kIOHIDProductIDKey) as? Int else { return }

        if let learning {
            // The Mac's own keyboard and trackpad, and left/right click on any mouse, stay usable.
            let builtIn = (property("Built-In") as? Bool) == true
            let isMouse = (property(kIOHIDPrimaryUsagePageKey) as? Int) == 1 && (property(kIOHIDPrimaryUsageKey) as? Int) == 2
            guard pressed, !builtIn, !(isMouse && page == 0x09 && usage <= 2) else { return }
            guard ButtonRule.isFree(usagePage: page, usage: usage) else { onUnusable?(); return }
            let name = (property(kIOHIDProductKey) as? String) ?? L("未命名设备")
            let found = DeviceBinding(vendorID: vendor, productID: product, deviceName: name, usagePage: page, usage: usage)
            self.learning = nil
            learning(found)
            return
        }

        guard let binding, binding.usagePage == page, binding.usage == usage, pressed != isDown else { return }
        isDown = pressed
        onButton?(pressed ? .down : .up)
    }
}
