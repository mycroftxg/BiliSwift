import Foundation

/// Only report properties established by the selected stream's initialization data.
public struct MediaMetadata: Sendable {
    public var joc:Int?
    public var sampleRate:Int?
    public var bits:Int?
    public var channels:Int?
    public var dolbyProfile:Int?
    public var compatibility:Int?
    public var level:Int?
    public init(_ data:Data) {
        func box(_ name:String)->[UInt8]? {
            guard let range=data.range(of:Data(name.utf8)), range.lowerBound >= data.startIndex+4 else {return nil}
            let size=data[(range.lowerBound-4)..<range.lowerBound].reduce(0){$0*256+Int($1)}
            guard size>=8, size<=256, size-8<=data.endIndex-range.upperBound else {return nil}
            return Array(data[range.upperBound...].prefix(size-8))
        }
        if let d=box("dvvC") ?? box("dvcC"),d.count>=5,d[0]==1 {
            dolbyProfile=Int(d[2]>>1)
            level=Int(d[2]&1)*32+Int(d[3]>>3)
            compatibility=Int(d[4]>>4)
        }
        if let d=box("dec3"),d.count>=5 {
            var offset=2
            for _ in 0...Int(d[1]&7) {
                guard offset+3<=d.count else {return}
                let dependent=d[offset+2]&0x1e
                offset += dependent==0 ? 3:4
            }
            if offset+2==d.count,d[offset]&1==1,d[offset+1]>0 { joc=Int(d[offset+1]) }
        }
        if let d=box("dfLa"),d.count>=42,d[4]&127==0,d[7]==34 {
            let rate=Int(d[18])<<12 | Int(d[19])<<4 | Int(d[20]>>4)
            if rate>0 {
                sampleRate=rate
                channels=Int((d[20]>>1)&7)+1
                bits=Int(d[20]&1)*16+Int(d[21]>>4)+1
            }
        }
    }
    public func title(for track:MediaTrack)->String {
        if track.audio {
            if track.hlsCodec=="ec-3" {return joc == nil ? "杜比数字 Plus":"杜比全景声片源"}
            if track.hlsCodec=="ac-3" {return "杜比数字"}
            if let sampleRate,let bits {return "FLAC · \(Double(sampleRate)/1000) kHz · \(bits) 位"}
        } else if let dolbyProfile {
            return "杜比视界 P\(dolbyProfile)" + (compatibility==4 ? " · HLG 兼容层":"")
        }
        return track.label
    }
    public func attributes(for track:MediaTrack)->String {
        var result=""
        if let fps=track.frameRate { result += String(format:",FRAME-RATE=%.3f",locale:Locale(identifier:"en_US_POSIX"),fps) }
        if dolbyProfile==8,let level,track.codec.hasPrefix("hvc1."),[1,4].contains(compatibility) {
            let hlg=compatibility==4
            let suffix=hlg ? "db4h":"db1p"
            result += ",VIDEO-RANGE="+(hlg ? "HLG":"PQ")
            result += String(format:",SUPPLEMENTAL-CODECS=\"dvh1.08.%02d/%@\"",level,suffix)
        } else if track.quality==125 || dolbyProfile==5 || track.codec.hasPrefix("dvh1.05.") || track.codec.hasPrefix("dvhe.05.") {
            result += ",VIDEO-RANGE=PQ"
        }
        return result
    }
}
