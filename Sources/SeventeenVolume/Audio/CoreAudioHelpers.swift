import AudioToolbox
import CoreAudio
import Foundation

enum CoreAudioError: LocalizedError {
    case osStatus(OSStatus, String)
    case missingProperty(String)

    var errorDescription: String? {
        switch self {
        case .osStatus(let status, let context):
            return "\(context) (OSStatus: \(status))"
        case .missingProperty(let context):
            return "プロパティを取得できませんでした: \(context)"
        }
    }
}

enum CoreAudioHelpers {
    static func hasProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        return AudioObjectHasProperty(objectID, &address)
    }

    static func getPropertyData<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        defaultValue: T
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        var size = UInt32(MemoryLayout<T>.size)
        var value = defaultValue
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr else {
            throw CoreAudioError.osStatus(status, "AudioObjectGetPropertyData(\(selector))")
        }
        return value
    }

    static func setPropertyData<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        value: T
    ) throws {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        var mutableValue = value
        let size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafePointer(to: &mutableValue) { ptr in
            AudioObjectSetPropertyData(objectID, &address, 0, nil, size, ptr)
        }
        guard status == noErr else {
            throw CoreAudioError.osStatus(status, "AudioObjectSetPropertyData(\(selector))")
        }
    }

    static func getStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfStr else { return nil }
        return cfStr.takeRetainedValue() as String
    }

    // MARK: - Default Output Device

    static func defaultOutputDeviceID() -> AudioDeviceID? {
        try? getPropertyData(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            defaultValue: AudioDeviceID(kAudioObjectUnknown)
        ).nonUnknown
    }

    static func deviceUID(for deviceID: AudioDeviceID) -> String? {
        getStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    static func deviceName(for deviceID: AudioDeviceID) -> String? {
        getStringProperty(objectID: deviceID, selector: kAudioObjectPropertyName)
    }

    // MARK: - Master Volume & Mute

    static func deviceVolume(for deviceID: AudioDeviceID) -> Float? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var volume: Float32 = 1.0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume)
        return status == noErr ? volume : nil
    }

    static func setDeviceVolume(_ volume: Float, for deviceID: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return }
        var clamped = max(0.0, min(1.0, volume))
        let size = UInt32(MemoryLayout<Float32>.size)
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &clamped)
    }

    static func deviceMute(for deviceID: AudioDeviceID) -> Bool {
        let elements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1]
        for element in elements {
            if hasProperty(
                objectID: deviceID,
                selector: kAudioDevicePropertyMute,
                scope: kAudioDevicePropertyScopeOutput,
                element: element
            ) {
                if let muted: UInt32 = try? getPropertyData(
                    objectID: deviceID,
                    selector: kAudioDevicePropertyMute,
                    scope: kAudioDevicePropertyScopeOutput,
                    element: element,
                    defaultValue: 0
                ) {
                    return muted != 0
                }
            }
        }
        return false
    }

    static func setDeviceMute(_ muted: Bool, for deviceID: AudioDeviceID) {
        let elements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1, 2]
        for element in elements {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            var isSettable: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &address),
               AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
               isSettable.boolValue {
                try? setPropertyData(
                    objectID: deviceID,
                    selector: kAudioDevicePropertyMute,
                    scope: kAudioDevicePropertyScopeOutput,
                    element: element,
                    value: UInt32(muted ? 1 : 0)
                )
            }
        }
    }

    // MARK: - Audio Process Objects

    static func processObjectList() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var list = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        let status = list.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &size,
                buffer.baseAddress!
            )
        }
        guard status == noErr else { return [] }
        return list.filter { $0 != kAudioObjectUnknown }
    }

    static func processPID(for processObjectID: AudioObjectID) -> pid_t? {
        try? getPropertyData(
            objectID: processObjectID,
            selector: kAudioProcessPropertyPID,
            defaultValue: pid_t(-1)
        )
    }

    static func processBundleID(for processObjectID: AudioObjectID) -> String? {
        getStringProperty(objectID: processObjectID, selector: kAudioProcessPropertyBundleID)
    }

    static func processIsRunningOutput(for processObjectID: AudioObjectID) -> Bool {
        let running: UInt32 = (try? getPropertyData(
            objectID: processObjectID,
            selector: kAudioProcessPropertyIsRunningOutput,
            defaultValue: 0
        )) ?? 0
        return running != 0
    }

    static func tapUID(for tapID: AudioObjectID) -> String? {
        getStringProperty(objectID: tapID, selector: kAudioTapPropertyUID)
    }

    static func tapFormat(for tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        try? getPropertyData(
            objectID: tapID,
            selector: kAudioTapPropertyFormat,
            defaultValue: AudioStreamBasicDescription()
        )
    }
}

private extension AudioObjectID {
    var nonUnknown: AudioObjectID? {
        self == kAudioObjectUnknown ? nil : self
    }
}
