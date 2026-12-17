import CoreAudio

enum AudioDeviceInfo {
    /// Read the default device only. AVPlayer can route elsewhere, e.g. AirPlay.
    static func rate() -> Int? {
        var device=AudioDeviceID(kAudioObjectUnknown)
        var size=UInt32(MemoryLayout<AudioDeviceID>.size)
        var address=AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultOutputDevice,
            mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&address,0,nil,&size,&device)==noErr,
              device != kAudioObjectUnknown else {return nil}
        address.mSelector=kAudioDevicePropertyNominalSampleRate
        var rate=0.0
        size=UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(device,&address,0,nil,&size,&rate)==noErr,rate>0 else {return nil}
        return Int(exactly:rate.rounded())
    }
}
