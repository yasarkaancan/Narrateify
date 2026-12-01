import Foundation
import CoreAudio

/// Pauses narration when another app starts using the microphone (a call or
/// meeting begins) and resumes when it stops.
///
/// Edge-triggered: only a *change* to "mic in use" while we're playing pauses,
/// so an app that holds the mic permanently can't block narration. On macOS
/// 14.2+ it checks each process's input state (excluding our own); earlier
/// systems fall back to the default input device's "running somewhere" flag.
/// Polls every 1.5 s, and only while something is playing or paused for a call.
@MainActor
final class CallMonitor {
    private weak var state: AppState?
    private var timer: Timer?
    private var micWasActive = false
    private var checking = false
    private(set) var pausedForCall = false
    /// CoreAudio property queries are IPC to coreaudiod; keep them off the main thread.
    private let queue = DispatchQueue(label: "Narrateify.CallMonitor", qos: .utility)

    init(state: AppState) { self.state = state }

    /// Start or stop watching to match playback state and the setting.
    func reconcile() {
        guard let state else { return }
        let shouldWatch = state.pauseDuringCalls && (state.audio.isPlaying || pausedForCall)
        if shouldWatch {
            guard timer == nil else { return }
            micWasActive = true   // until the first check sets a baseline: edges only
            baselinePending = true
            let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            timer?.invalidate()
            timer = nil
            if !state.pauseDuringCalls || !state.audio.hasAudio { pausedForCall = false }
        }
    }

    private var baselinePending = false

    private func poll() {
        guard !checking else { return }
        checking = true
        queue.async { [weak self] in
            let active = Self.otherAppUsingMicrophone()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(active: active) }
            }
        }
    }

    private func handle(active: Bool) {
        checking = false
        guard let state, timer != nil || pausedForCall else { return }
        if baselinePending {
            baselinePending = false
            micWasActive = active
            return
        }
        defer { micWasActive = active }
        if active, !micWasActive, state.audio.isPlaying {
            pausedForCall = true
            state.audio.pause()
            state.status = "Paused — microphone in use (call or meeting)"
        } else if !active, micWasActive, pausedForCall {
            pausedForCall = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak state] in
                guard let state, state.audio.hasAudio, !state.audio.isPlaying else { return }
                state.audio.play()
                state.status = "Resumed after call"
            }
            reconcile()
        }
    }

    // MARK: CoreAudio

    nonisolated static func otherAppUsingMicrophone() -> Bool {
        if #available(macOS 14.2, *), let perProcess = anyOtherProcessRunningInput() {
            return perProcess
        }
        return defaultInputRunningSomewhere()
    }

    @available(macOS 14.2, *)
    nonisolated private static func anyOtherProcessRunningInput() -> Bool? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return nil }

        let me = getpid()
        for id in ids {
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &pidAddr, 0, nil, &pidSize, &pid) == noErr, pid != me else {
                continue
            }
            var running: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            var runAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            if AudioObjectGetPropertyData(id, &runAddr, 0, nil, &runSize, &running) == noErr, running != 0 {
                return true
            }
        }
        return false
    }

    nonisolated private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: selector,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                         &size, &device) == noErr, device != 0 else { return nil }
        return device
    }

    nonisolated private static func defaultInputRunningSomewhere() -> Bool {
        guard let input = defaultDevice(kAudioHardwarePropertyDefaultInputDevice) else { return false }
        // A combined in/out device (e.g. AirPods) "runs" because *we* are
        // playing through it — can't tell a call from our own output.
        if input == defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) { return false }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(input, &addr, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
