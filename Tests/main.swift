import Foundation

// SM-R640, revision 4. Fields contain only listening settings and battery values.
let payload = Data([4,13,100,100,1,0,51,30,0,3,255,33,0,0,103,1,103,1,7,0,4,153,0,4,4,16,1,0,0,0,17,2,0,0,0,1,0,0,0,1,0,0,1,1,0,0,1,1,3,1,0,0,1,1,1,3,0,0,0,0,0,0])
let status = Buds4Settings(payload)!
precondition(status.modelID == 359 && status.hasStatus && status.revision == 4)
precondition(status.gesturePayload == Data([1,1,1,1,1,1,1,1,0,1]))
precondition(status.adaptiveEQ && !status.adaptiveVolume && status.autoPause && status.voice && status.siren)
precondition(status.balance == 16 && status.monitor(true) == Data([0,1,0]))
precondition(Buds4Settings(payload.prefix(61))?.monitor(false) == nil)
var changed = status
changed.set(.swipe, false)
precondition(changed.gesturePayload == Data([1,1,1,1,1,1,1,0,0,1]))
changed.beam = 3
changed.boost = true
changed.reduction = 14
precondition(changed.ambient(true,4,0) == Data([1,4,0,3,1,14]))
precondition(NoiseControlCycle.ancAmbient.rawValue == 9 && NoiseControlCycle.ancAdaptive.rawValue == 10)
precondition(NoiseControlCycle.allCases.count == 11)
precondition(BudsModel.detect(from: "My Buds4 Pro") == .buds4Pro)
precondition(BudsModel.detect(from: "moto buds") != .buds4Pro)
var other = payload
other[1] = 14
precondition(Buds4Settings(other) == nil)
for n in 0..<54 { precondition(Buds4Settings(payload.prefix(n)) == nil) }
let packet = SppMessage(messageId: .extendedStatusUpdated, payload: payload, isResponse: true).encode(legacy:false)
precondition(SppMessage.decode(packet)?.payload == payload)
precondition(CRC16.ccitt(Data("123456789".utf8)) == 0x31C3)
for n in 0..<packet.count { precondition(SppMessage.decode(packet.prefix(n)) == nil) }
for i in 3..<(packet.count-1) {
    var bad = packet
    bad[i] ^= 1
    precondition(SppMessage.decode(bad) == nil)
}
print("PASS · Buds4 Pro settings, device matching, command layouts, CRC and truncation checks")
precondition(status.effects?.data == Data([0,0]) && status.spatial?.data == Data([1,1]))
precondition(Buds4Settings(payload.prefix(58))?.effects == nil)
var flags = payload
flags[57] = 1
precondition(Buds4Settings(flags)?.effects?.data == Data([1,0]))
flags[58] = 12
precondition(Buds4Settings(flags)?.effects == nil)
let initial = BudPose(Data([32,107,34,108,241,86,11,0,0,14]))!
precondition(initial.degrees(from: initial) < 0.001)
let center = BudPose(Data([32,16,39,0,0,0,0,0,0,0]))!
let quarter = BudPose(Data([32,159,27,159,27,0,0,0,0,0]))!
precondition(abs(quarter.degrees(from: center)-90) < 0.01)
precondition(BudPose(Data([32,0])) == nil && BudPose(Data(repeating: 0, count: 10)) == nil)
print("PASS · plugin settings and relative rotation")
var focus = FocusEQ()
let rules = ["music": 3, "video": 5]
precondition(focus.change(to: "music", rules: rules, current: .custom) == .dynamic)
precondition(focus.change(to: "video", rules: rules, current: .dynamic) == .trebleBoost)
precondition(focus.change(to: nil, rules: rules, current: .trebleBoost) == .custom)
precondition(focus.change(to: "video", rules: rules, current: .off) == .trebleBoost)
precondition(focus.change(to: "video", rules: rules, current: .clear) == nil)
precondition(focus.change(to: nil, rules: rules, current: .clear) == nil)
print("PASS · app presets, restore Custom, preserve manual changes")
let power = BudsStatus()
precondition(power.lastCaseReading == nil)
power.updatePower(left: 80, right: 81, placement: 0x11, caseLevel: 35, flags: 0)
precondition(!power.caseLive && power.displayedCaseLevel == 35 && power.lastCaseReading?.date == nil)
power.updatePower(left: 82, right: 85, placement: 0x33, caseLevel: 90, flags: 0x15)
precondition(power.caseLive && power.batteryCase == 90 && power.caseCharging && power.isLeftCharging && power.isRightCharging)
let stamp = power.lastCaseReading?.date
power.updatePower(left: 82, right: 85, placement: 0x11, caseLevel: 35, flags: 0)
precondition(!power.caseLive && !power.caseCharging && power.displayedCaseLevel == 90 && power.lastCaseReading?.date == stamp)
power.updatePower(left: 82, right: 85, placement: 0x13, caseLevel: 101, flags: 5)
precondition(power.caseCharging && power.batteryCase == 0 && power.isRightCharging && !power.isLeftCharging)
power.updatePower(left: 82, right: 85, placement: 0x31, caseLevel: 92, flags: 16)
precondition(!power.caseCharging && power.batteryCase == 92 && !power.isRightCharging && power.isLeftCharging)
precondition(BudsStatus().lastCaseReading == nil)
print("PASS · keep last case reading separate from live status and discard on reconnect")
for width in [110.0, 213.5, 246.0, 300.0] {
    let scale = LevelScale(stops: 5, width: width, inset: 13)
    for level in 0...4 {
        precondition(scale.step(at: scale.x(level)) == level)
        precondition(abs(scale.x(level) + scale.x(4-level) - width) < 0.001)
    }
    precondition(scale.step(at: -10) == 0 && scale.step(at: width+10) == 4)
}
print("PASS · five slider stops, mirrored insets, drag clamping")

// Drive the same clock policy used by the open Bluetooth session, without sleeping.
let start = ContinuousClock.now
var refresh = BatteryRefreshSchedule()
precondition(refresh.shouldPoll(at: start, docked: false))
refresh.recordRequest(at: start)
precondition(!refresh.shouldPoll(at: start + .seconds(14), docked: false))
precondition(refresh.shouldPoll(at: start + .seconds(15), docked: false))
refresh.recordStatus(at: start + .seconds(10))
precondition(!refresh.shouldPoll(at: start + .seconds(24), docked: true))
precondition(refresh.shouldPoll(at: start + .seconds(25), docked: true))
precondition(!refresh.shouldPoll(at: start + .seconds(54), docked: false))
precondition(refresh.shouldPoll(at: start + .seconds(55), docked: false))
// A manual request near the next automatic poll prevents a redundant read.
refresh.recordRequest(at: start + .seconds(54))
precondition(!refresh.shouldPoll(at: start + .seconds(55), docked: false))
precondition(refresh.shouldPoll(at: start + .seconds(99), docked: false))
precondition(BatteryRefreshSchedule().shouldPoll(at: start, docked: false))
print("PASS · battery fallback timing, fresh pushes, manual request, and session reset")

var link = LinkWatch()
precondition(!link.isLost(open: false) && !link.isLost(open: false)) // never seen open
precondition(!link.isLost(open: true) && link.isLost(open: false))
print("PASS · a channel that closes silently is noticed, one never reported open is left alone")

var alerts = LowBatteryAlertPolicy()
func battery(_ part: LowBatteryAlertPolicy.Part, _ percent: Int, _ charging: Bool = false) -> LowBatteryAlertPolicy.Reading {
    .init(part: part, percent: percent, charging: charging)
}
precondition(alerts.evaluate([battery(.left, 16), battery(.right, 0), battery(.chargingCase, 12, true)]).isEmpty)
precondition(alerts.evaluate([battery(.left, 15), battery(.right, 5)]).map(\.part) == [.left, .right])
precondition(alerts.evaluate([battery(.left, 0), battery(.right, 18), battery(.chargingCase, 101)]).isEmpty)
precondition(alerts.evaluate([battery(.left, 14), battery(.right, 15)]).isEmpty)
precondition(alerts.evaluate([battery(.left, 20, true)]).isEmpty)
precondition(alerts.evaluate([battery(.left, 15), battery(.chargingCase, 10)]).map(\.part) == [.left, .chargingCase])
print("PASS · low-battery threshold, charging suppression, and per-device deduplication")

var launch = BudsLaunchPolicy()
precondition(!launch.shouldLaunch(detected: true, appRunning: false))
precondition(!launch.shouldLaunch(detected: nil, appRunning: false))
precondition(!launch.shouldLaunch(detected: true, appRunning: false))
precondition(launch.shouldLaunch(detected: true, appRunning: false))
precondition(!launch.shouldLaunch(detected: true, appRunning: false)) // user quit while connected
precondition(!launch.shouldLaunch(detected: false, appRunning: false))
precondition(!launch.shouldLaunch(detected: true, appRunning: false)) // one noisy miss
precondition(!launch.shouldLaunch(detected: false, appRunning: false))
precondition(!launch.shouldLaunch(detected: false, appRunning: false))
precondition(!launch.shouldLaunch(detected: true, appRunning: true))
precondition(!launch.shouldLaunch(detected: true, appRunning: true))
precondition(!launch.shouldLaunch(detected: true, appRunning: false))
print("PASS · auto-launch debounce, one launch per connection, and no duplicate launch")

var quitDuringDebounce = BudsLaunchPolicy()
precondition(!quitDuringDebounce.shouldLaunch(detected: true, appRunning: true))
precondition(!quitDuringDebounce.shouldLaunch(detected: true, appRunning: false))
precondition(!quitDuringDebounce.shouldLaunch(detected: true, appRunning: false))
var retryLaunch = BudsLaunchPolicy()
precondition(!retryLaunch.shouldLaunch(detected: true, appRunning: false))
precondition(retryLaunch.shouldLaunch(detected: true, appRunning: false))
let connection = retryLaunch.connection
retryLaunch.launchFailed(connection: connection - 1)
precondition(!retryLaunch.shouldLaunch(detected: true, appRunning: false))
retryLaunch.launchFailed(connection: connection)
precondition(!retryLaunch.shouldLaunch(detected: true, appRunning: false))
precondition(retryLaunch.shouldLaunch(detected: true, appRunning: false))
retryLaunch.launchFailed(connection: connection)
precondition(!retryLaunch.shouldLaunch(detected: true, appRunning: false))
precondition(!retryLaunch.shouldLaunch(detected: true, appRunning: false))
print("PASS · explicit quit during startup and one bounded launch retry")

let eqStatus = BudsStatus()
precondition(eqStatus.curve == Array(repeating: 0, count: 9))
eqStatus.equalizerPreset = .dynamic
precondition(eqStatus.curve == nil)
eqStatus.presetEqualizerCurves = [[], [], [], [1, 2]]
precondition(eqStatus.curve == nil)
eqStatus.presetEqualizerCurves[3] = [1, 2, 3, 4, 5, 6, 7, 8, 20]
precondition(eqStatus.curve == [1, 2, 3, 4, 5, 6, 7, 8, 10])
eqStatus.equalizerPreset = .custom
precondition(eqStatus.curve == eqStatus.customEqualizerBands)
print("PASS · missing EQ data isn't presented as a flat curve")

// Synthetic SM-R540 fixture. Samsung IDs 355/356, ear type 14 and a 60-byte
// status. Keep Pro-only flags set in the input to exercise capability filtering.
precondition(BudsModel.detect(from: "Galaxy Buds 4 (1234)") == .buds4)
precondition(BudsModel.detect(from: "My Galaxy Buds4 Pro (1234)") == .buds4Pro)
precondition(BudsModel.allCases.filter(\.isSupported) == [.buds4, .buds4Pro])
precondition(BudsModel.buds4.listenModes == [.off, .ambient, .adaptive, .anc])
precondition(!BudsModel.buds4.supportsAncStrength && !BudsModel.buds4.supportsDetectConversations)
precondition(BudsModel.buds4.maxAmbientVolume == 2 && BudsModel.buds4Pro.maxAmbientVolume == 4)
for id in [355, 356] {
    var standard = Data(payload.prefix(60))
    standard[1] = 14
    standard[14] = UInt8(id - 256)
    standard[16] = standard[14]
    standard[51] = 2
    let settings = Buds4Settings(standard)!
    precondition(settings.model == .buds4 && settings.modelID == id)
    precondition(settings.adaptiveEQ && settings.gesturePayload.suffix(2) == Data([2, 1]))
    precondition(settings.response == nil && settings.effects == nil && !settings.voice && !settings.siren)
    for command in [MessageId.noiseControls, .equalizer, .customEqualize, .ambientVolume, .lockTouchpad] {
        precondition(!settings.permits(command, connected: .buds4, experimental: false))
        precondition(!settings.permits(command, connected: .buds4Pro, experimental: true))
        precondition(settings.permits(command, connected: .buds4, experimental: true))
        precondition(status.permits(command, connected: .buds4Pro, experimental: false))
    }
    for command in [MessageId.checkFitOfEarbuds, .setDetectConversations, .noiseMonitor, .voiceCommands,
                    .siren, .noiseReductionLevel, .customizeAmbientSound, .soundEffects, .reset] {
        precondition(!settings.permits(command, connected: .buds4, experimental: true))
    }
    for n in 0..<54 { precondition(Buds4Settings(standard.prefix(n)) == nil) }
    standard[16] = 103
    precondition(Buds4Settings(standard) == nil)
    standard[16] = 0
    standard[17] = 0
    precondition(Buds4Settings(standard)?.model == .buds4)
    standard[1] = 13
    precondition(Buds4Settings(standard) == nil)
}
print("PASS · Buds4 model IDs, synthetic status, gesture payloads and command restrictions")
precondition(BudsModel.detect(from: "Samsung SM-R540") == .buds4)
precondition(BudsModel.detect(from: "SM-R640") == .buds4Pro)
let placementTest = BudsStatus()
for placement: UInt8 in [0x11, 0x13, 0x33, 0x34, 0x44] {
    placementTest.updatePower(left: 65, right: 62, placement: placement, caseLevel: 77, flags: 0)
    precondition(placementTest.bothDocked == [0x33, 0x34, 0x44].contains(placement))
}
print("PASS · SM model names and docked case artwork selection")

func verifyLastBuds() {
    let suite = "MyBuds.Tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    precondition(LastBuds.read(from: defaults) == nil)
    for id in [359, 356, 361, 355, 360] {
        var sample = Buds4Settings()
        sample.modelID = id
        LastBuds.remember(sample, connected: sample.model, in: defaults)
        LastBuds.remember(Buds4Settings(), connected: nil, in: defaults)
        LastBuds.remember(status, connected: .buds4, in: defaults)
        precondition(LastBuds.read(from: UserDefaults(suiteName: suite)!) == id)
    }
}
verifyLastBuds()
print("PASS · last connected model and finish persist across launches and ignore mismatched status")

func verifyHealth() {
    // Offsets 55/57 and the partial first reply match GalaxyBudsClient's Buds4 Pro tests.
    func sensors(_ left: Int16, _ right: Int16) -> Data {
        var p = Data(count: 125)
        for (i, value) in [(55, left), (57, right)] {
            p[i] = UInt8(truncatingIfNeeded: value)
            p[i + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }
        return p
    }
    var health = BudsHealth()
    health.readSensors(sensors(305, 322))
    precondition(health.left.temperature == 30.5 && health.right.temperature == 32.2)
    health.readSensors(sensors(310, 0))
    precondition(health.left.temperature == 31 && health.right.temperature == 32.2)
    health.readSensors(sensors(-50, 9999))
    precondition(health.left.temperature == -5 && health.right.temperature == 32.2)
    for n in 0..<57 { var short = BudsHealth(); short.readSensors(sensors(305, 322).prefix(n)); precondition(short == BudsHealth()) }

    func cycles(_ left: UInt64, _ right: UInt64) -> Data {
        Data([left, right].flatMap { value in (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) } })
    }
    health.readCycles(cycles(1_289_999, 4_120_000))
    precondition(health.left.cycles == 128 && health.right.cycles == 412)
    health.readCycles(cycles(1_300_000, 0))
    precondition(health.left.cycles == 130 && health.right.cycles == 412)
    health.readCycles(cycles(.max, 1).dropFirst())
    precondition(health.left.cycles == 130)
    health.readCycles(cycles(.max, 5000))
    precondition(health.left.cycles == 130 && health.right.cycles == 0)

    health.readCase(Data("SW1.0.0  CASE1234567".utf8))
    precondition(health.caseFirmware == "SW1.0.0" && !"\(health)".contains("CASE"))
    for invalid in [Data(count: 20), Data("SW1".utf8), Data([255, 1, 2, 3, 4, 5, 6, 7, 8, 9]), Data("000000000".utf8)] {
        var other = BudsHealth()
        other.readCase(invalid)
        precondition(other.caseFirmware == nil)
    }
    let english = Locale(identifier: "en_US")
    precondition(VoiceCommandLanguage.name(13, in: english)?.hasPrefix("Italian") == true)
    precondition(VoiceCommandLanguage.name(17) == nil && VoiceCommandLanguage.name(nil) == nil)
    precondition(status.voiceLanguage == 3)
}
verifyHealth()
print("PASS · temperature, battery cycles, case firmware without serial, and voice language")

func verifyCaseMemory() {
    let suite = "MyBuds.Tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let seen = Date(timeIntervalSince1970: 1_800_000_000)
    let docked = BudsStatus()
    docked.settings.modelID = 359
    docked.updatePower(left: 80, right: 81, placement: 0x11, caseLevel: 35, flags: 0, now: seen)
    LastCase.remember(docked, in: defaults)
    precondition(LastCase.read(modelID: 359, now: seen, from: defaults) == nil) // worn copies are never saved
    docked.updatePower(left: 80, right: 81, placement: 0x13, caseLevel: 90, flags: 0, now: seen)
    LastCase.remember(docked, in: defaults)
    let saved = LastCase.read(modelID: 359, now: seen.addingTimeInterval(3600), from: defaults)
    precondition(saved?.percent == 90 && saved?.date == seen)
    precondition(LastCase.read(modelID: 360, now: seen, from: defaults) == nil)
    precondition(LastCase.read(modelID: 359, now: seen.addingTimeInterval(8 * 86400), from: defaults) == nil)
    precondition(LastCase.read(modelID: 359, now: seen.addingTimeInterval(-60), from: defaults) == nil)

    func reconnect(placement: UInt8, level: UInt8) -> BudsStatus {
        let next = BudsStatus()
        next.restoreCaseReading(percent: 90, date: seen)
        next.updatePower(left: 80, right: 81, placement: placement, caseLevel: level, flags: 0, now: seen.addingTimeInterval(7200))
        return next
    }
    let later = seen.addingTimeInterval(7200)
    let same = reconnect(placement: 0x11, level: 90)
    precondition(same.displayedCaseLevel == 90 && !same.caseLive && same.caseLabel(now: later) == "2 h ago")
    precondition(reconnect(placement: 0x11, level: 0).lastCaseReading?.date == seen)
    // The case was used with a phone meanwhile: the earbud's own copy is newer, but undated.
    let changed = reconnect(placement: 0x11, level: 60)
    precondition(changed.displayedCaseLevel == 60 && changed.caseLabel(now: later) == "Last reported")
    let live = reconnect(placement: 0x13, level: 55)
    precondition(live.caseLive && live.lastCaseReading?.date == later)
    live.restoreCaseReading(percent: 90, date: seen)
    precondition(live.lastCaseReading?.percent == 55)
    let late = BudsStatus()
    late.updatePower(left: 80, right: 81, placement: 0x11, caseLevel: 90, flags: 0)
    late.restoreCaseReading(percent: 90, date: seen)
    precondition(late.lastCaseReading?.date == seen)
    for (age, label) in [(30.0, "Just now"), (300, "5 min ago"), (7200, "2 h ago"), (200_000, "2 d ago")] {
        precondition(late.caseLabel(now: seen.addingTimeInterval(age)) == label)
    }
    late.updatePower(left: 80, right: 0, placement: 0x14, caseLevel: 70, flags: 0)
    precondition(late.lidClosed && late.caseLabel == "Lid closed")
}
verifyCaseMemory()
print("PASS · case reading survives reconnects, expires, yields to newer copies and shows its age")

do {
    let wear = BudsStatus()
    wear.updatePower(left: 70, right: 65, placement: 0x11, caseLevel: 0, flags: 0)
    precondition(!wear.disagreesWithWear(17) && wear.disagreesWithWear(16) && wear.disagreesWithWear(1) && wear.disagreesWithWear(0))
    precondition(!wear.disagreesWithWear(2) && !wear.disagreesWithWear(255))
    precondition(wear.displayedLevel(left: false) == (65, true))
    wear.updatePower(left: 69, right: 0, placement: 0x10, caseLevel: 0, flags: 0)
    precondition(wear.displayedLevel(left: false) == (65, false) && wear.displayedLevel(left: true) == (69, true))
    precondition(BudsStatus().displayedLevel(left: true) == (0, true))
    for (placement, allowed) in [(0x22, true), (0x23, true), (0x32, true), (0x02, true), (0x24, true),
                                 (0x11, false), (0x12, false), (0x21, false), (0x33, false), (0x34, false), (0x00, false)] as [(UInt8, Bool)] {
        wear.updatePower(left: 70, right: 65, placement: placement, caseLevel: 0, flags: 0)
        precondition(wear.canRing == allowed)
    }
    var stream = SppStream()
    var foreign = SppMessage(messageId: .statusUpdated, payload: Data([1, 2])).encode(legacy: false)
    foreign[3] = 77
    precondition(stream.receive(foreign).isEmpty && stream.unknownIDs.isEmpty) // checksum no longer matches
    let crc = CRC16.ccitt(foreign[3..<6])
    foreign[6] = UInt8(crc & 0xFF)
    foreign[7] = UInt8(crc >> 8)
    precondition(stream.receive(foreign).isEmpty && stream.unknownIDs == [77])
    print("PASS · wear mismatch, last level of a disconnected earbud, safe ringing and unknown message IDs")
}

do {
    let live = BudsStatus()
    func scene(_ placement: UInt8, connected: Bool = true) -> CaseScene {
        live.updatePower(left: 70, right: 70, placement: placement, caseLevel: 50, flags: 0)
        return live.scene(connected: connected)
    }
    precondition(scene(0x33) == .open(left: true, right: true) && scene(0x44) == .closed && scene(0x34) == .closed)
    precondition(scene(0x33, connected: false) == .closed) // the link ends when the lid closes
    precondition(scene(0x13) == .open(left: false, right: true) && scene(0x32) == .open(left: true, right: false))
    precondition(scene(0x11) == .out && scene(0x21) == .out && scene(0x13, connected: false) == .out)
    precondition(scene(0x03) == .open(left: true, right: true) && scene(0x40) == .closed) // a lost link is not a move
    precondition(scene(0x10) == .shut(left: false, right: true)) // it went quiet in the case
    let unseen = BudsStatus() // never seen in the case
    unseen.updatePower(left: 70, right: 0, placement: 0x10, caseLevel: 0, flags: 0)
    precondition(unseen.scene(connected: true) == .out && unseen.placement(left: false) == .unknown)
    unseen.updatePower(left: 0, right: 0, placement: 0x00, caseLevel: 0, flags: 0)
    precondition(unseen.scene(connected: true) == .out)
    precondition(CaseScene.closed.lid == 0 && CaseScene.closed.leftOut == 0 && CaseScene.closed.rightOut == 0)
    let one = CaseScene.open(left: false, right: true)
    precondition(one.lid == 1 && one.leftOut == 1 && one.rightOut == 0)
    precondition(CaseScene.out.leftOut == 1 && CaseScene.out.rightOut == 1 && CaseScene.out.lid == 1)
}
print("PASS · case artwork follows the lid, each earbud and a lost link")

do {
    let flat = [Int](repeating: 0, count: 9), mine = [3, 2, 1, 0, 0, 0, 0, -1, -2]
    var guardian = CustomEQGuard()
    precondition(!guardian.restores(reported: flat, saved: mine, customActive: false))
    precondition(!guardian.restores(reported: flat, saved: nil, customActive: true))
    precondition(!guardian.restores(reported: flat, saved: flat, customActive: true))
    precondition(!guardian.restores(reported: [0, 0, 0, 0, 0, 0, 0, 0, 1], saved: mine, customActive: true)) // set on the phone
    precondition(guardian.restores(reported: flat, saved: mine, customActive: true))
    precondition(guardian.restores(reported: flat, saved: mine, customActive: true))
    precondition(!guardian.restores(reported: flat, saved: mine, customActive: true)) // no endless resending
    guardian.reset()
    precondition(guardian.restores(reported: flat, saved: mine, customActive: true))
}
print("PASS · dropped custom EQ is restored, other curves and refusals are respected")

func verifyEstimate() {
    let suite = "MyBuds.Tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let begin = Date(timeIntervalSince1970: 1_800_000_000)
    var estimate = BatteryEstimate(defaults: defaults)
    func use(_ minute: Double, _ left: Int, _ right: Int, _ wornLeft: Bool = true, _ wornRight: Bool = true) {
        estimate.record(left: left, right: right, wornLeft: wornLeft, wornRight: wornRight, now: begin.addingTimeInterval(minute * 60))
    }
    // The lower earbud loses 1% every 4 minutes: 15% per hour.
    for m in stride(from: 0.0, through: 28, by: 4) { use(m, 90, 80 - Int(m / 4)) }
    precondition(estimate.label == nil) // 7% but not yet half an hour
    use(32, 90, 72)
    precondition(estimate.pace == 15 && estimate.label == "About 5 h left")
    precondition(BatteryEstimate(defaults: defaults).pace == 15)
    use(33, 0, 0, false, false)
    precondition(estimate.label == nil) // in the case or on the table
    use(34, 88, 5)
    precondition(estimate.label == "Less than 1 h left")
    use(35, 52, 60, true, false)
    precondition(estimate.label == "About 3½ h left") // only the worn earbud counts

    // Slow drain, a long gap or a level that rises never produce a number of their own.
    var idle = BatteryEstimate(defaults: nil)
    idle.record(left: 80, right: 80, wornLeft: true, wornRight: true, now: begin)
    idle.record(left: 60, right: 60, wornLeft: true, wornRight: true, now: begin.addingTimeInterval(7200))
    precondition(idle.label == nil)
    for m in 0..<60 { idle.record(left: 60 - m / 20, right: 80, wornLeft: true, wornRight: true, now: begin.addingTimeInterval(7200 + Double(m) * 60)) }
    precondition(idle.label == nil)
}
verifyEstimate()
print("PASS · time left waits for enough use, follows the worn earbud and ignores gaps")

do {
    let begin = Date(timeIntervalSince1970: 1_800_000_000)
    var policy = EarbudReminderPolicy()
    let s = BudsStatus()
    func at(_ minute: Double, _ left: UInt8, _ right: UInt8, _ placement: UInt8, _ flags: UInt8 = 0) -> EarbudReminderPolicy.Reminder? {
        s.updatePower(left: left, right: right, placement: placement, caseLevel: 60, flags: flags)
        return policy.evaluate(s, now: begin.addingTimeInterval(minute * 60))
    }
    precondition(at(0, 100, 100, 0x33) == nil) // already full, nothing was seen charging
    precondition(at(1, 90, 95, 0x33, 20) == nil && at(5, 100, 99, 0x33, 4) == nil)
    precondition(at(9, 100, 100, 0x33) == .charged && at(10, 100, 100, 0x33) == nil)
    precondition(at(11, 100, 100, 0x11) == nil)
    // Right earbud on the table, left one docked.
    precondition(at(20, 90, 80, 0x32) == nil && at(29, 90, 80, 0x32) == nil)
    precondition(at(30, 90, 80, 0x32) == .leftOut(left: false) && at(60, 90, 80, 0x32) == nil)
    precondition(at(61, 90, 80, 0x33) == nil && at(62, 90, 80, 0x23) == nil)
    precondition(at(72, 90, 80, 0x23) == .leftOut(left: true))
    // Listening with one earbud is normal.
    policy = EarbudReminderPolicy()
    precondition(at(80, 90, 80, 0x13) == nil && at(120, 90, 80, 0x13) == nil)
    // Closing the lid silences the earbud inside, as real Buds do. The other one is still out.
    policy = EarbudReminderPolicy()
    let closing = BudsStatus()
    func after(_ minute: Double, _ placement: UInt8) -> EarbudReminderPolicy.Reminder? {
        closing.updatePower(left: 90, right: 80, placement: placement, caseLevel: 60, flags: 0)
        return policy.evaluate(closing, now: begin.addingTimeInterval(minute * 60))
    }
    precondition(after(0, 0x32) == nil && after(0.1, 0x42) == nil && after(0.2, 0x02) == nil && after(9, 0x02) == nil)
    precondition(after(10, 0x02) == .leftOut(left: false) && after(30, 0x02) == nil)
    // Worn again in the meantime: nothing to say.
    precondition(after(31, 0x32) == nil && after(32, 0x02) == nil && after(35, 0x01) == nil && after(50, 0x01) == nil)
    // The link ends with the left one out. Taking it out first the next day is not ten minutes on the table.
    policy = EarbudReminderPolicy()
    precondition(at(100, 90, 80, 0x23) == nil)
    let nextDay = BudsStatus()
    func reconnected(_ minute: Double) -> EarbudReminderPolicy.Reminder? {
        nextDay.updatePower(left: 90, right: 80, placement: 0x23, caseLevel: 60, flags: 0)
        return policy.evaluate(nextDay, now: begin.addingTimeInterval(minute * 60))
    }
    precondition(reconnected(1500) == nil && reconnected(1509) == nil)
    precondition(reconnected(1510) == .leftOut(left: true) && reconnected(1530) == nil)
    // Charging seen before the link ended doesn't announce full earbuds later.
    policy = EarbudReminderPolicy()
    precondition(at(1600, 90, 95, 0x33, 20) == nil)
    let full = BudsStatus()
    full.updatePower(left: 100, right: 100, placement: 0x33, caseLevel: 60, flags: 0)
    precondition(policy.evaluate(full, now: begin.addingTimeInterval(3000 * 60)) == nil)
}
print("PASS · charged and left-out reminders come once, start over with each connection and never while one earbud is worn")

do {
    var health = BudsHealth()
    precondition(health.summary == nil)
    health.left.cycles = 80
    precondition(health.summary == nil) // never claims good shape from one earbud
    health.right.cycles = 90
    precondition(health.summary?.good == true)
    health.right.cycles = 400
    precondition(health.summary?.good == false && health.summary?.title.contains("right") == true)
    health.left.temperature = 46
    precondition(health.summary?.title == "Your earbuds are warm")
}
print("PASS · battery summary needs data from both earbuds")

// Public SMEP interoperability vectors from GalaxyBudsClient #729 and the
// Buds4 Pro macOS audio focus research linked in README.
precondition(MultipointProtocol.advertise(true) ==
    Data([0xfc,11,0,1,0x43,4,3,4,0,0,11,2,0x1e,0xaf,0xcc]))
precondition(MultipointProtocol.requestMacAudio == Data([0xfc,5,0x10,1,0x71,1,0x79,0x1c,0xcc]))
precondition(SppMessage.decode(MultipointProtocol.advertise(false))?.payload.last == 0)
func notification(_ version: UInt8, fragment: Bool = false) -> Data {
    SppMessage(messageId: .smep, payload: Data([0x45,2,5,76,11,0,0,version,0,0,0]),
               isFragment: fragment).encode(legacy: false)
}
let notice = notification(2)
for boundary in 0..<notice.count {
    var decoder = MultipointProtocol()
    precondition(decoder.receive(notice.prefix(boundary)) == nil)
    precondition(decoder.receive(notice.dropFirst(boundary)) == 2)
}
var decoder = MultipointProtocol()
var corrupt = notice
corrupt[8] ^= 1
precondition(decoder.receive(corrupt) == nil)
precondition(decoder.receive(notification(2, fragment: true)) == nil)
precondition(decoder.receive(Data([1,3,4]) + notice + notification(3)) == 3)
precondition(decoder.receive(MultipointProtocol.advertise(true)) == nil)
precondition(decoder.receive(notification(0)) == 0)
print("PASS · SMEP version and Mac focus frames, CRC, split notifications and version reset")

func testAudioFocus() {
    let base = Date()
    let music = MultipointReport(Data([1,1,0,1,1]))!
    precondition(MultipointReport(Data([1,1,0,1])) == nil)
    precondition(MultipointReport(Data([1,1,0,2,0])) == nil)
    var policy = PlaybackHandoff()
    func check(_ second: Double, _ report: MultipointReport?, running: Bool = true, age: Double = 0) -> Bool {
        policy.shouldRequest(running: running, report: report, observed: base.addingTimeInterval(second - age),
                             now: base.addingTimeInterval(second))
    }
    precondition(!check(0, nil) && policy.needsReport(at: base))
    precondition(!check(0.5, music) && check(1.1, music) && !policy.needsReport(at: base.addingTimeInterval(2)))
    precondition(!check(3, music) && !check(4, music, running: false))
    precondition(!check(5, music) && !check(6, music))
    precondition(!check(10, nil, running: false))
    precondition(!check(11, nil) && !check(14, music, age: 3) && !check(16, music))
    for packet: [UInt8] in [[1,1,0,1,2],[1,1,0,1,16],[1,1,0,0,1],[1,0,0,1,1],[1,1,0,1,128]] {
        policy = PlaybackHandoff()
        precondition(!check(0, nil) && !check(1.1, MultipointReport(Data(packet))))
        precondition(!check(2, music))
        precondition(!check(3, nil, running: false) && !check(4, nil) && check(5.1, music))
    }
}
testAudioFocus()
print("PASS · ignore calls, stale status, brief streams, current Mac focus and duplicate handoffs")
precondition(EqualizerPreset.off.advanced(by: -1) == .custom)
precondition(EqualizerPreset.custom.advanced(by: 1) == .off)
for preset in EqualizerPreset.allCases {
    precondition(preset.advanced(by: 1).advanced(by: -1) == preset)
}
print("PASS · EQ next and previous preset navigation wraps in both directions")

do {
    let sample = SppMessage(messageId: .statusUpdated, payload: Data([0xDD, 0xEE, 0xCC, 0x01]))
    let packet = sample.encode(legacy: false)
    let legacy = sample.encode(legacy: true)
    for i in 0...packet.count {
        var stream = SppStream()
        let messages = stream.receive(packet.prefix(i)) + stream.receive(packet.dropFirst(i) + legacy)
        precondition(messages.count == 2 && messages.allSatisfy { $0.payload == sample.payload })
        precondition(stream.bufferedCount == 0)
    }
    var stream = SppStream()
    var damaged = packet
    damaged[4] ^= 1
    precondition(stream.receive(Data(repeating: 0, count: 32_000)).isEmpty)
    precondition(stream.receive(Data([0xFD, 0, 0]) + damaged + packet).map(\.messageId) == [.statusUpdated])
    let maximum = SppMessage(messageId: .statusUpdated, payload: Data(repeating: 1, count: 1020)).encode(legacy: false)
    precondition(stream.receive(maximum.dropLast()).isEmpty && stream.bufferedCount == 1026)
    precondition(stream.receive(maximum.suffix(1)).count == 1 && stream.bufferedCount == 0)
    print("PASS · stream decoding, split frames, invalid lengths, CRC recovery and bounded tail")
}

do {
    let log = DiagnosticsLog()
    let valid = log.export(model: .buds4Pro, firmware: "R640XXU0AZD2", connected: true)
    precondition(valid.contains("Galaxy Buds4 Pro") && valid.contains("R640XXU0AZD2"))
    let unknown = log.export(model: nil, firmware: "Personal Buds\n/Users/example/", connected: false)
    precondition(!unknown.contains("Personal") && !unknown.contains("/Users/"))
    log.log("old event")
    for _ in 0..<400 { log.log(String(repeating: "a", count: 260)) }
    let bounded = log.export(model: nil, firmware: "", connected: false)
    precondition(!bounded.contains("old event") && !bounded.contains(String(repeating: "a", count: 241)))
    print("PASS · typed diagnostics, firmware validation and bounded log retention")
}

do {
    let domain = "MyBudsTests.\(UUID().uuidString)"
    let settings = UserDefaults(suiteName: domain)!
    defer { settings.removePersistentDomain(forName: domain) }
    let rules = ["com.example.player": EqualizerPreset.dynamic.rawValue]
    settings.set(rules, forKey: "focusEQ.v1")
    settings.set(true, forKey: "buds4Pro.dualLink")
    precondition(!ExtraFeatures.enabled(in: settings))
    ExtraFeatures.save(true, in: settings)
    precondition(ExtraFeatures.enabled(in: UserDefaults(suiteName: domain)!))
    var eq = FocusEQ()
    precondition(eq.change(to: "com.example.player", rules: rules, current: .soft) == .dynamic)
    ExtraFeatures.save(false, in: settings)
    precondition(!ExtraFeatures.enabled(in: settings))
    precondition(eq.change(to: nil, rules: rules, current: .dynamic) == .soft)
    precondition(settings.dictionary(forKey: "focusEQ.v1") as? [String: Int] == rules)
    precondition(settings.bool(forKey: "buds4Pro.dualLink"))
    print("PASS · extras default off, persist across reads and preserve app presets and phone preference")
}

do {
    typealias Playback = MicPausePolicy.Playback
    let music = Playback(app: "player#1", playing: true), stopped = Playback(app: "player#1", playing: false)
    let other = Playback(app: "browser#2", playing: false)
    let zero = ContinuousClock.now
    func dictate(_ before: Playback?, _ after: Playback?) -> (MicPausePolicy.Command?, MicPausePolicy.Command?) {
        var policy = MicPausePolicy()
        precondition(policy.microphone(active: true, at: zero) == .inspect)
        let first = policy.inspected(before)
        precondition(policy.microphone(active: false, at: zero) == .settle)
        return (first, policy.settled(after, at: zero))
    }
    precondition(dictate(music, stopped) == (.pause, .play))
    precondition(dictate(stopped, stopped) == (nil, nil))    // paused by the user beforehand
    precondition(dictate(music, music) == (.pause, nil))     // restarted by the user
    precondition(dictate(music, other) == (.pause, nil))     // another app took over
    precondition(dictate(music, nil) == (.pause, nil))       // state no longer readable
    precondition(dictate(nil, stopped) == (nil, nil))        // never pause what could not be resumed

    // Dictating again before the resume keeps the music paused, then resumes once.
    var policy = MicPausePolicy()
    precondition(policy.microphone(active: false, at: zero) == .none)
    precondition(policy.microphone(active: true, at: zero) == .inspect && policy.microphone(active: true, at: zero) == .none)
    precondition(policy.inspected(music) == .pause && policy.inspected(stopped) == nil)
    precondition(policy.microphone(active: false, at: zero) == .settle && policy.microphone(active: true, at: zero) == .inspect)
    precondition(policy.settled(stopped, at: zero) == nil && policy.inspected(stopped) == nil)
    precondition(policy.microphone(active: false, at: zero) == .settle)
    precondition(policy.inspected(music) == nil)             // late reading after release
    precondition(policy.settled(stopped, at: zero) == .play && policy.settled(stopped, at: zero) == nil)

    // From a real log: dictating 3 seconds after the resume, before Spotify had started.
    precondition(policy.microphone(active: true, at: zero + .seconds(3)) == .pauseAgain)
    precondition(policy.inspected(nil) == nil)                                       // no answer yet
    precondition(policy.microphone(active: false, at: zero + .seconds(10)) == .settle)
    precondition(policy.settled(stopped, at: zero + .seconds(10)) == .play)           // still resumes
    precondition(policy.microphone(active: true, at: zero + .seconds(30)) == .inspect)
    precondition(policy.inspected(stopped) == nil)                                   // paused by the user
    precondition(policy.microphone(active: false, at: zero + .seconds(40)) == .settle)
    precondition(policy.settled(stopped, at: zero + .seconds(40)) == nil)

    // Signal times taken from real dictations with Buds4 Pro.
    let start = ContinuousClock.now
    func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }
    var usage = MicUsage()
    let confirm = usage.appRecording(at: at(0))!
    precondition(usage.active && confirm.delay == MicUsage.confirmDelay && usage.appRecording(at: at(10)) == nil)
    precondition(usage.input(running: true, at: at(20)) == nil)    // burst, then the profile changes
    precondition(usage.input(running: false, changed: true, at: at(170)) == nil && usage.active)
    precondition(usage.input(running: true, at: at(4000)) == nil)
    usage.check(confirm, call: false)
    precondition(usage.active)
    let release = usage.input(running: false, changed: true, at: at(17000))!
    precondition(release.delay == MicUsage.releaseDelay && usage.active)
    precondition(usage.input(running: false, changed: true, at: at(17200)) == nil)   // a repeat must not postpone it
    usage.check(release, call: false)
    precondition(!usage.active)

    // The input alone can start a use, even if the burst is over when it is read.
    // An unprompted reading means nothing.
    precondition(usage.input(running: false, at: at(29000)) == nil && !usage.active)
    let missed = usage.input(running: false, changed: true, at: at(30000))!
    precondition(usage.active && missed.delay == MicUsage.confirmDelay)
    usage.check(missed, call: false)
    precondition(!usage.active)

    // A 3.5-second dictation: wait for the music profile, not for the first check.
    let brief = usage.appRecording(at: at(40000))!
    let early = usage.input(running: false, changed: true, at: at(43500))!
    precondition(early.delay == MicUsage.releaseDelay)
    usage.check(brief, call: false)
    precondition(usage.active)
    usage.check(early, call: false)
    precondition(!usage.active)

    // Dictating again before the release, whether or not its burst is seen.
    for seen in [true, false] {
        _ = usage.input(running: true, at: at(50000))
        let first = usage.input(running: false, changed: true, at: at(55000))!
        let again = usage.input(running: seen, changed: true, at: at(56000))!
        precondition(usage.input(running: false, changed: true, at: at(56150)) == nil)
        usage.check(first, call: false)
        precondition(usage.active && again.delay == MicUsage.confirmDelay)
        precondition(usage.input(running: true, at: at(60000)) == nil)
        let last = usage.input(running: false, changed: true, at: at(65000))!
        usage.check(last, call: false)
        precondition(!usage.active)
    }

    // The Buds leave during a dictation.
    let gone = usage.appRecording(at: at(70000))!
    usage.reset()
    usage.check(gone, call: false)
    precondition(!usage.active)

    // Voice Memos: the call profile comes 5 seconds before recording and stays after it.
    usage = MicUsage()
    let entered = usage.profile(call: true, at: at(80000))!
    precondition(usage.active)
    usage.check(entered, call: true)
    precondition(usage.active && usage.held)
    precondition(usage.input(running: true, at: at(85500)) == nil && !usage.held)
    let stopped2 = usage.input(running: false, changed: true, at: at(95000))!
    usage.check(stopped2, call: true)
    precondition(usage.active && usage.held)
    precondition(usage.profile(call: true, at: at(99000)) == nil && usage.held)
    precondition(usage.profile(call: false, at: at(120000)) == nil && !usage.active && !usage.held)

    // No answer in time: resume, but pause again if the late answer is the call profile.
    let quick = usage.appRecording(at: at(130000))!
    precondition(usage.profile(call: true, at: at(134000)) == nil)
    usage.check(quick, call: nil)
    precondition(usage.active && usage.profile(call: false, at: at(134500)) == nil && !usage.active)
    precondition(usage.profile(call: true, at: at(135000)) != nil && usage.active)
    // Music started by hand in the call profile is left alone.
    usage = MicUsage()
    usage.check(usage.profile(call: true, at: at(140000))!, call: false)
    precondition(!usage.active && usage.profile(call: false, at: at(141000)) == nil && !usage.active)

    // From a real log: a memo played right after recording, interrupted by the profile change.
    var memo = RecorderPlayback()
    memo.recording(7, outputOpen: false, at: at(0))
    memo.update(outputOpen: [], microphoneActive: true, at: at(7000))
    precondition(!memo.playing)
    memo.update(outputOpen: [7], microphoneActive: true, at: at(8300))
    memo.update(outputOpen: [], microphoneActive: false, at: at(11000))
    precondition(memo.playing)
    memo.update(outputOpen: [7, 9], microphoneActive: false, at: at(13400))
    memo.update(outputOpen: [9], microphoneActive: false, at: at(16500))
    precondition(!memo.playing && memo.watched == [7])
    memo.update(outputOpen: [], microphoneActive: false, at: at(74000))
    precondition(memo.watched.isEmpty)
    // An app that always keeps its output open does not hold the music back.
    memo.recording(8, outputOpen: true, at: at(80000))
    memo.update(outputOpen: [8], microphoneActive: false, at: at(83000))
    precondition(!memo.playing)

    // From a real log: the Buds switched to ambient before the microphone was seen.
    var history = NoiseControlHistory()
    precondition(history.modeBeforeMicrophone(at: at(0)) == nil)
    history.report(.anc, at: at(0))
    precondition(history.modeBeforeMicrophone(at: at(100)) == .anc)
    history.report(.ambient, at: at(60000))
    precondition(history.modeBeforeMicrophone(at: at(62600)) == .anc)
    precondition(history.modeBeforeMicrophone(at: at(65000)) == .ambient)     // chosen earlier on the earbud
    history.request(.off)
    history.report(.off, at: at(70000))
    precondition(history.modeBeforeMicrophone(at: at(70100)) == .off)         // chosen just now in MyBuds

    var hold = NoiseControlHold(.anc)
    precondition(!hold.reported(.anc) && hold.reported(.ambient) && !hold.reported(.off))
    // Picked on the earbud half a minute into a call: it stays, during the call and after it.
    hold = NoiseControlHold(.anc, at: at(0))
    precondition(!hold.reported(.anc, at: at(1000)) && !hold.reported(.off, at: at(30000)) && hold.yielded)
    precondition(!hold.reported(.ambient, at: at(31000)))
    // The same after the Buds' own change was put back.
    hold = NoiseControlHold(.anc, at: at(0))
    precondition(hold.reported(.ambient, at: at(500)) && !hold.reported(.anc, at: at(700)) && !hold.yielded)
    precondition(!hold.reported(.off, at: at(30000)) && hold.yielded)
    // Buds that refuse the correction keep repeating their mode. Nobody picked it.
    hold = NoiseControlHold(.anc, at: at(0))
    precondition(hold.reported(.ambient, at: at(500)) && !hold.reported(.ambient, at: at(30000)) && !hold.yielded)
    print("PASS · microphone pause, one resume of the same player, and no resume after user changes")
}

do {
    let sample = #"{"tag_name":"v1.4.1","draft":false,"prerelease":false,"assets":[{"name":"MyBuds-1.4.1-macOS-arm64.dmg","state":"uploaded"},{"name":"MyBuds-1.4.1-macOS-arm64.dmg.sha256","state":"uploaded"}]}"#
    func parse(_ input: String) -> String? { try? MyBudsRelease.parse(Data(input.utf8)) }
    precondition(parse(sample) == "1.4.1")
    for (original, replacement) in [(#""draft":false"#, #""draft":true"#), (#""prerelease":false"#, #""prerelease":true"#),
                                    ("uploaded", "new"), (".sha256", ".txt"), ("1.4.1", "1.4.1-beta"),
                                    ("1.4.1", "1.4.-1"), ("v1.4.1", "1.4.1"), ("1.4.1", "01.4.1")] {
        precondition(parse(sample.replacingOccurrences(of: original, with: replacement)) == nil)
    }
    precondition(parse("not json") == nil)
    precondition(MyBudsRelease.newer("1.10.0", than: "1.9.9"))
    precondition(!MyBudsRelease.newer("1.4.0", than: "1.4.1"))
    precondition(!MyBudsRelease.newer("1.4.1", than: "1.4.1"))
    print("PASS · only complete stable MyBuds releases with a newer numeric version qualify")
}

MainActor.assumeIsolated {
    let domain = "MyBudsTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let now = Date()
    let updates = AppUpdates(defaults: defaults, installed: "1.4.0")
    precondition(updates.due(at: now) && updates.notice == nil)
    defaults.set(now, forKey: "updates.attempt")
    precondition(!updates.due(at: now.addingTimeInterval(86399)))
    precondition(updates.due(at: now.addingTimeInterval(86400)))
    updates.recordFailure(at: now)
    precondition(updates.failed && !updates.due(at: now.addingTimeInterval(1799)))
    precondition(updates.due(at: now.addingTimeInterval(1800)))
    updates.record("1.4.1")
    precondition(updates.notice == "1.4.1" && !updates.failed)
    updates.skip()
    let relaunched = AppUpdates(defaults: defaults, installed: "1.4.0")
    precondition(relaunched.notice == nil && relaunched.available == "1.4.1")
    relaunched.record("1.5.0")
    precondition(relaunched.notice == "1.5.0")
    precondition(AppUpdates(defaults: defaults, installed: "1.5.0").notice == nil)
    relaunched.setAutomatic(false)
    precondition(relaunched.notice == nil && !relaunched.due(at: now.addingTimeInterval(172800)))
    precondition(!AppUpdates(defaults: defaults, installed: "1.4.0").automatic)
    print("PASS · daily update schedule, sooner retry after a failure, per-version dismissal, opt-out and upgrade across launches")
}
