import CoreAudio
import Foundation
import os

/// Lock-protected real-time state shared with the CoreAudio IOProc thread.
final class RealTimeGainState: @unchecked Sendable {
    private var lock = os_unfair_lock_s()
    private var _gain: Float = 1.0
    private var _peakLevel: Float = 0.0
    private var _expectedTapBuffers: Int = 1

    var gain: Float {
        get {
            os_unfair_lock_lock(&lock)
            let value = _gain
            os_unfair_lock_unlock(&lock)
            return value
        }
        set {
            os_unfair_lock_lock(&lock)
            _gain = newValue
            os_unfair_lock_unlock(&lock)
        }
    }

    var expectedTapBuffers: Int {
        get {
            os_unfair_lock_lock(&lock)
            let value = _expectedTapBuffers
            os_unfair_lock_unlock(&lock)
            return value
        }
        set {
            os_unfair_lock_lock(&lock)
            _expectedTapBuffers = max(1, newValue)
            os_unfair_lock_unlock(&lock)
        }
    }

    func updatePeak(_ peak: Float) {
        os_unfair_lock_lock(&lock)
        _peakLevel = max(peak, _peakLevel * 0.85)
        os_unfair_lock_unlock(&lock)
    }

    func consumePeak() -> Float {
        os_unfair_lock_lock(&lock)
        let peak = _peakLevel
        _peakLevel *= 0.80
        os_unfair_lock_unlock(&lock)
        return peak
    }
}

/// Manages a Core Audio Process Tap + private Aggregate Device for a single app.
@available(macOS 14.2, *)
final class ProcessTapController {
    let appKey: String
    private(set) var processObjectIDs: [AudioObjectID]
    private(set) var outputDeviceUID: String

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    let gainState = RealTimeGainState()

    var isActive: Bool {
        tapID != kAudioObjectUnknown && aggregateDeviceID != kAudioObjectUnknown && ioProcID != nil
    }

    init(appKey: String, processObjectIDs: [AudioObjectID], outputDeviceUID: String, initialGain: Float) {
        self.appKey = appKey
        self.processObjectIDs = processObjectIDs
        self.outputDeviceUID = outputDeviceUID
        self.gainState.gain = initialGain
    }

    deinit {
        teardown()
    }

    func setGain(_ gain: Float) {
        gainState.gain = max(0.0, min(1.5, gain))
    }

    func currentPeakLevel() -> Float {
        gainState.consumePeak()
    }

    func start() throws {
        guard !isActive else { return }
        guard !processObjectIDs.isEmpty else { return }

        let tapDescription = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        tapDescription.name = "17Volume Tap (\(appKey))"
        tapDescription.muteBehavior = .mutedWhenTapped
        tapDescription.isPrivate = true

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            throw CoreAudioError.osStatus(tapStatus, "AudioHardwareCreateProcessTap")
        }
        self.tapID = createdTapID

        let tapUID = CoreAudioHelpers.tapUID(for: createdTapID) ?? tapDescription.uuid.uuidString

        if let asbd = CoreAudioHelpers.tapFormat(for: createdTapID) {
            let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            gainState.expectedTapBuffers = isNonInterleaved ? channels : 1
        } else {
            gainState.expectedTapBuffers = 1
        }

        let aggregateUID = "com.inaharu.17Volume.agg.\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "17Volume Aggregate (\(appKey))",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: NSNumber(value: 1),
            kAudioAggregateDeviceIsStackedKey: NSNumber(value: 0),
            kAudioAggregateDeviceTapAutoStartKey: NSNumber(value: 1),
            kAudioAggregateDeviceSubDeviceListKey: [
                [
                    kAudioSubDeviceUIDKey: outputDeviceUID,
                    kAudioSubDeviceInputChannelsKey: NSNumber(value: 0)
                ]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: NSNumber(value: 1)
                ]
            ]
        ]

        var createdAggregateID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &createdAggregateID
        )
        guard aggStatus == noErr, createdAggregateID != kAudioObjectUnknown else {
            teardown()
            throw CoreAudioError.osStatus(aggStatus, "AudioHardwareCreateAggregateDevice")
        }
        self.aggregateDeviceID = createdAggregateID

        var createdIOProcID: AudioDeviceIOProcID?
        let state = self.gainState
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(
            &createdIOProcID,
            createdAggregateID,
            nil
        ) { _, inInputData, _, outOutputData, _ in
            ProcessTapController.processAudio(
                inInputData: inInputData,
                outOutputData: outOutputData,
                gainState: state
            )
        }

        guard ioStatus == noErr, let createdIOProcID else {
            teardown()
            throw CoreAudioError.osStatus(ioStatus, "AudioDeviceCreateIOProcIDWithBlock")
        }
        self.ioProcID = createdIOProcID

        let startStatus = AudioDeviceStart(createdAggregateID, createdIOProcID)
        guard startStatus == noErr else {
            teardown()
            throw CoreAudioError.osStatus(startStatus, "AudioDeviceStart")
        }
    }

    func update(processObjectIDs: [AudioObjectID], outputDeviceUID: String) throws {
        if self.processObjectIDs == processObjectIDs && self.outputDeviceUID == outputDeviceUID && isActive {
            return
        }
        teardown()
        self.processObjectIDs = processObjectIDs
        self.outputDeviceUID = outputDeviceUID
        try start()
    }

    func teardown() {
        if aggregateDeviceID != kAudioObjectUnknown, let ioProcID {
            AudioDeviceStop(aggregateDeviceID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
        }
        self.ioProcID = nil

        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    private static func silenceOutput(_ outBuffers: UnsafeMutableAudioBufferListPointer) {
        for outBuf in outBuffers {
            if let ptr = outBuf.mData, outBuf.mDataByteSize > 0 {
                memset(ptr, 0, Int(outBuf.mDataByteSize))
            }
        }
    }

    private static func processAudio(
        inInputData: UnsafePointer<AudioBufferList>,
        outOutputData: UnsafeMutablePointer<AudioBufferList>,
        gainState: RealTimeGainState
    ) {
        let gain = gainState.gain
        let expectedTapBufs = gainState.expectedTapBuffers
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
        let outBuffers = UnsafeMutableAudioBufferListPointer(outOutputData)

        guard !outBuffers.isEmpty else { return }
        guard !inBuffers.isEmpty else {
            silenceOutput(outBuffers)
            gainState.updatePeak(0)
            return
        }

        // Subdevice input buffers (if any) precede tap buffers in an Aggregate Device.
        let tapStartIdx = max(0, inBuffers.count - expectedTapBufs)
        let tapBufCount = inBuffers.count - tapStartIdx

        let inFrames: Int
        let inInterleavedPtr: UnsafePointer<Float32>?
        let inInterleavedChannels: Int
        let inLeftPtr: UnsafePointer<Float32>?
        let inRightPtr: UnsafePointer<Float32>?

        if tapBufCount >= 2 {
            // Non-interleaved stereo tap (2 mono buffers)
            let bufL = inBuffers[tapStartIdx]
            let bufR = inBuffers[tapStartIdx + 1]
            guard let ptrL = bufL.mData, let ptrR = bufR.mData else {
                silenceOutput(outBuffers)
                gainState.updatePeak(0)
                return
            }
            let framesL = Int(bufL.mDataByteSize) / MemoryLayout<Float32>.size
            let framesR = Int(bufR.mDataByteSize) / MemoryLayout<Float32>.size
            inFrames = min(framesL, framesR)
            inInterleavedPtr = nil
            inInterleavedChannels = 0
            inLeftPtr = UnsafePointer(ptrL.assumingMemoryBound(to: Float32.self))
            inRightPtr = UnsafePointer(ptrR.assumingMemoryBound(to: Float32.self))
        } else {
            // Interleaved tap (1 buffer with 1 or 2+ channels)
            let buf = inBuffers[tapStartIdx]
            guard let ptr = buf.mData else {
                silenceOutput(outBuffers)
                gainState.updatePeak(0)
                return
            }
            let ch = max(1, Int(buf.mNumberChannels))
            let totalSamples = Int(buf.mDataByteSize) / MemoryLayout<Float32>.size
            inFrames = totalSamples / ch
            inInterleavedPtr = UnsafePointer(ptr.assumingMemoryBound(to: Float32.self))
            inInterleavedChannels = ch
            inLeftPtr = nil
            inRightPtr = nil
        }

        guard inFrames > 0 else {
            silenceOutput(outBuffers)
            gainState.updatePeak(0)
            return
        }

        var maxPeak: Float = 0.0

        @inline(__always)
        func samplePair(at frame: Int) -> (Float32, Float32) {
            let l: Float32
            let r: Float32
            if let interleaved = inInterleavedPtr {
                let base = frame * inInterleavedChannels
                l = interleaved[base] * gain
                r = (inInterleavedChannels >= 2 ? interleaved[base + 1] : interleaved[base]) * gain
            } else if let lp = inLeftPtr, let rp = inRightPtr {
                l = lp[frame] * gain
                r = rp[frame] * gain
            } else {
                l = 0
                r = 0
            }
            let peak = max(abs(l), abs(r))
            if peak > maxPeak { maxPeak = peak }
            return (l, r)
        }

        if outBuffers.count == 1 {
            // Interleaved output buffer
            let outBuf = outBuffers[0]
            guard let outRaw = outBuf.mData else { return }
            let outChannels = max(1, Int(outBuf.mNumberChannels))
            let outTotalSamples = Int(outBuf.mDataByteSize) / MemoryLayout<Float32>.size
            let outFrames = outTotalSamples / outChannels
            let frames = min(inFrames, outFrames)

            if outChannels > 2 || outFrames > frames {
                memset(outRaw, 0, Int(outBuf.mDataByteSize))
            }

            let outSamples = outRaw.assumingMemoryBound(to: Float32.self)
            for f in 0..<frames {
                let (l, r) = samplePair(at: f)
                let base = f * outChannels
                outSamples[base] = l
                if outChannels >= 2 {
                    outSamples[base + 1] = r
                }
            }
        } else {
            // Non-interleaved output buffers
            silenceOutput(outBuffers)
            let outBufL = outBuffers[0]
            let outBufR = outBuffers[1]
            let outFramesL = Int(outBufL.mDataByteSize) / MemoryLayout<Float32>.size
            let outFramesR = Int(outBufR.mDataByteSize) / MemoryLayout<Float32>.size
            let frames = min(inFrames, min(outFramesL, outFramesR))

            let outPtrL = outBufL.mData?.assumingMemoryBound(to: Float32.self)
            let outPtrR = outBufR.mData?.assumingMemoryBound(to: Float32.self)

            for f in 0..<frames {
                let (l, r) = samplePair(at: f)
                outPtrL?[f] = l
                outPtrR?[f] = r
            }
        }

        gainState.updatePeak(min(1.0, maxPeak))
    }
}
