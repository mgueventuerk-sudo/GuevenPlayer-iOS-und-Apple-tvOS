import Foundation

/// Schneidet einen laufenden MPEG-TS-Strom in HLS-Segmente (AVPlayer spielt rohes TS über HTTP nicht, HLS mit TS-Segmenten schon).
/// Reine Logik ohne Netzwerk: `feed` nimmt Bytes entgegen und liefert fertige Segmente.
/// Geschnitten wird nur an einem Bildanfang (Video-PES mit Random-Access-Flag), jedes Segment beginnt mit PAT und PMT.
struct TSSegment: Equatable, Sendable {
    var data: Data
    var duration: Double
    var discontinuity: Bool
}

struct TSSegmenter: Sendable {
    static let packetSize = 188
    static let ptsWrap: Int64 = 1 << 33

    var targetDuration: Double
    var maxDuration: Double

    private var carry: [UInt8] = []
    private var patPacket: [UInt8]?
    private var pmtPacket: [UInt8]?
    private var pmtPID: Int?
    private(set) var videoPID: Int?
    private var audioPID: Int?
    private var current: [UInt8] = []
    private var started = false
    private var startPTS: Int64?
    private var pendingDiscontinuity = false

    init(targetDuration: Double = 2, maxDuration: Double = 8) {
        self.targetDuration = targetDuration
        self.maxDuration = maxDuration
    }

    /// Nach einem Verbindungsabbruch: laufendes Segment verwerfen, das nächste trägt eine Diskontinuität.
    mutating func restart() {
        carry.removeAll(keepingCapacity: true)
        current.removeAll(keepingCapacity: true)
        started = false
        startPTS = nil
        pendingDiscontinuity = true
    }

    mutating func feed(_ data: Data) -> [TSSegment] {
        carry.append(contentsOf: data)
        var out: [TSSegment] = []
        var index = 0
        let size = Self.packetSize
        while true {
            // Gleichlauf: 0x47 muss alle 188 Byte wiederkehren.
            while index < carry.count, carry[index] != 0x47 { index += 1 }
            guard index + size <= carry.count else { break }
            if index + size < carry.count, carry[index + size] != 0x47 {
                index += 1
                continue
            }
            if let segment = process(packetAt: index) { out.append(segment) }
            index += size
        }
        if index > 0 { carry.removeFirst(min(index, carry.count)) }
        if carry.count > 4 * 1024 * 1024 { carry.removeAll() }
        return out
    }

    private mutating func process(packetAt i: Int) -> TSSegment? {
        let b1 = Int(carry[i + 1]), b2 = Int(carry[i + 2]), b3 = Int(carry[i + 3])
        let pusi = (b1 & 0x40) != 0
        let pid = ((b1 & 0x1F) << 8) | b2
        let afc = (b3 >> 4) & 0x3
        var payload = i + 4
        var randomAccess = false
        if afc & 0x2 != 0 {
            let afLen = Int(carry[i + 4])
            if afLen > 0, i + 5 < carry.count { randomAccess = (carry[i + 5] & 0x40) != 0 }
            payload = i + 5 + afLen
        }
        let hasPayload = afc & 0x1 != 0 && payload < i + Self.packetSize
        let packet = Array(carry[i..<i + Self.packetSize])

        if pid == 0, pusi, hasPayload { parsePAT(at: payload, in: carry); patPacket = packet }
        else if let pmt = pmtPID, pid == pmt, pusi, hasPayload { parsePMT(at: payload, in: carry); pmtPacket = packet }

        guard patPacket != nil, pmtPacket != nil else { return nil }
        let cutPID = videoPID ?? audioPID
        var finished: TSSegment?
        if let cutPID, pid == cutPID, pusi, hasPayload {
            let pts = Self.pts(at: payload, in: carry, limit: i + Self.packetSize)
            let isCutPoint = videoPID == nil ? true : randomAccess
            if !started {
                if isCutPoint { begin(with: packet, pts: pts) }
                return nil
            }
            if let pts {
                guard let start = startPTS else {
                    // Segment begann ohne PTS: Zeitbasis beim ersten PTS nachziehen, sonst würde es nie geschlossen.
                    startPTS = pts
                    if started { current.append(contentsOf: packet) }
                    return nil
                }
                var delta = pts - start
                if delta < 0 { delta += Self.ptsWrap }
                var seconds = Double(delta) / 90_000
                // Zeitsprung (Rückwärtssprung oder > 30 s voraus, z. B. Senderwechsel im Strom): sofort schließen,
                // nächstes Segment als Diskontinuität kennzeichnen, Dauer auf das Ziel begrenzen.
                let jumped = delta >= Self.ptsWrap / 2 || seconds > 30
                if jumped {
                    seconds = min(max(targetDuration, 0.1), maxDuration)
                    pendingDiscontinuity = true
                    if isCutPoint || seconds >= maxDuration {
                        finished = TSSegment(data: Data(current), duration: seconds, discontinuity: segmentDiscontinuity)
                        begin(with: packet, pts: pts)
                        return finished
                    }
                } else if (seconds >= targetDuration && isCutPoint) || seconds >= maxDuration {
                    finished = TSSegment(data: Data(current), duration: seconds, discontinuity: segmentDiscontinuity)
                    pendingDiscontinuity = false
                    begin(with: packet, pts: pts)
                    return finished
                }
            }
        }
        if started { current.append(contentsOf: packet) }
        return finished
    }

    private var segmentDiscontinuity = false

    private mutating func begin(with packet: [UInt8], pts: Int64?) {
        started = true
        startPTS = pts
        segmentDiscontinuity = pendingDiscontinuity
        pendingDiscontinuity = false
        current = (patPacket ?? []) + (pmtPacket ?? []) + packet
    }

    private mutating func parsePAT(at start: Int, in bytes: [UInt8]) {
        guard start < bytes.count else { return }
        let section = start + 1 + Int(bytes[start])
        guard section + 12 < bytes.count, bytes[section] == 0x00 else { return }
        let length = ((Int(bytes[section + 1]) & 0x0F) << 8) | Int(bytes[section + 2])
        var i = section + 8
        let end = min(section + 3 + length - 4, bytes.count - 4)
        while i + 4 <= end {
            let program = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
            let pid = ((Int(bytes[i + 2]) & 0x1F) << 8) | Int(bytes[i + 3])
            if program != 0 { pmtPID = pid; return }
            i += 4
        }
    }

    private mutating func parsePMT(at start: Int, in bytes: [UInt8]) {
        guard start < bytes.count else { return }
        let section = start + 1 + Int(bytes[start])
        guard section + 12 < bytes.count, bytes[section] == 0x02 else { return }
        let length = ((Int(bytes[section + 1]) & 0x0F) << 8) | Int(bytes[section + 2])
        let programInfo = ((Int(bytes[section + 10]) & 0x0F) << 8) | Int(bytes[section + 11])
        var i = section + 12 + programInfo
        let end = min(section + 3 + length - 4, bytes.count - 5)
        var video: Int?, audio: Int?
        while i + 5 <= end {
            let type = Int(bytes[i])
            let pid = ((Int(bytes[i + 1]) & 0x1F) << 8) | Int(bytes[i + 2])
            let info = ((Int(bytes[i + 3]) & 0x0F) << 8) | Int(bytes[i + 4])
            if [0x01, 0x02, 0x10, 0x1B, 0x24].contains(type) { if video == nil { video = pid } }
            else if [0x03, 0x04, 0x0F, 0x11, 0x81, 0x87, 0x06].contains(type) { if audio == nil { audio = pid } }
            i += 5 + info
        }
        videoPID = video
        audioPID = audio
    }

    /// PTS (90 kHz) aus dem PES-Kopf; nil, wenn keiner vorhanden ist.
    static func pts(at p: Int, in bytes: [UInt8], limit: Int) -> Int64? {
        guard p + 14 <= limit, p + 14 <= bytes.count,
              bytes[p] == 0, bytes[p + 1] == 0, bytes[p + 2] == 1, (bytes[p + 7] & 0x80) != 0 else { return nil }
        let a = Int64(bytes[p + 9]), b = Int64(bytes[p + 10]), c = Int64(bytes[p + 11]), d = Int64(bytes[p + 12]), e = Int64(bytes[p + 13])
        return (((a >> 1) & 0x7) << 30) | (b << 22) | ((c >> 1) << 15) | (d << 7) | (e >> 1)
    }
}
