import XCTest
import CoreGraphics
@testable import TekTikCore

final class HitTesterTests: XCTestCase {
    let front = WindowSnapshot(id: 1, pid: 10, layer: 0, bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
    let back = WindowSnapshot(id: 2, pid: 20, layer: 0, bounds: CGRect(x: 50, y: 50, width: 200, height: 200))

    func testPicksFrontmostContainingWindow() {
        XCTAssertEqual(HitTester.topWindow(at: CGPoint(x: 60, y: 60), in: [front, back])?.id, 1)
        XCTAssertEqual(HitTester.topWindow(at: CGPoint(x: 150, y: 150), in: [front, back])?.id, 2)
        XCTAssertNil(HitTester.topWindow(at: CGPoint(x: 500, y: 500), in: [front, back]))
    }

    func testSkipsCursorDecorationTransparentAndIgnored() {
        let cursor = WindowSnapshot(id: 9, pid: 1, layer: 2_147_483_630, bounds: CGRect(x: 40, y: 40, width: 40, height: 40))
        let ghost = WindowSnapshot(id: 8, pid: 30, layer: 0, bounds: CGRect(x: 0, y: 0, width: 300, height: 300), alpha: 0)
        let overlay = WindowSnapshot(id: 7, pid: 99, layer: 25, bounds: CGRect(x: 0, y: 0, width: 300, height: 300))
        let empty = WindowSnapshot(id: 6, pid: 30, layer: 0, bounds: CGRect(x: 60, y: 60, width: 0, height: 0))
        let hit = HitTester.topWindow(at: CGPoint(x: 60, y: 60), in: [cursor, ghost, empty, overlay, front, back], ignoring: [7])
        XCTAssertEqual(hit?.id, 1)
        // Yok sayılmayan üst katman penceresi isabeti alır (ve karar motoru onu sistem katmanı sayar).
        XCTAssertEqual(HitTester.topWindow(at: CGPoint(x: 60, y: 60), in: [cursor, overlay, front])?.id, 7)
    }
}

final class DecisionEngineTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let win = WindowSnapshot(id: 5, pid: 42, layer: 0, bounds: CGRect(x: 0, y: 0, width: 10, height: 10))

    func input(_ mutate: (inout Settings) -> Void = { _ in },
               button: MouseButton = .left, modifiers: ModifierSet = [],
               hit: WindowSnapshot?? = .none, front: Int32? = 7, bundle: String? = "com.example.app",
               frontBundle: String? = "com.example.front", activatable: Bool = true) -> ClickInput {
        var s = Settings()
        mutate(&s)
        let h: WindowSnapshot? = { if case .some(let v) = hit { return v } else { return win } }()
        return ClickInput(settings: s, now: now, button: button, modifiers: modifiers, hit: h,
                          frontmostPID: front, frontmostBundleID: frontBundle,
                          targetBundleID: bundle, targetIsActivatable: activatable)
    }

    func testControlClickCountsAsRightClick() {
        XCTAssertEqual(DecisionEngine.evaluate(input(modifiers: [.control])), .pass(.buttonNotHandled))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.handleRightClick = true }, modifiers: [.control])), .candidate(win, .otherApp))
        // Sağ tuşla birlikte ⌃ basılı olması sağ tıklamayı değiştirmez.
        XCTAssertEqual(DecisionEngine.effectiveButton(.right, modifiers: [.control]), .right)
        XCTAssertEqual(DecisionEngine.effectiveButton(.left, modifiers: [.shift]), .left)
    }

    func testSystemModesAndUntouchableTargets() {
        XCTAssertEqual(DecisionEngine.evaluate(input(frontBundle: "com.apple.dock")), .pass(.systemBusy))
        XCTAssertEqual(DecisionEngine.evaluate(input(frontBundle: "com.apple.SecurityAgent")), .pass(.systemBusy))
        XCTAssertEqual(DecisionEngine.evaluate(input(bundle: "com.apple.WindowManager")), .pass(.systemLayer))
        XCTAssertEqual(DecisionEngine.evaluate(input(bundle: "com.apple.controlcenter")), .pass(.systemLayer))
        XCTAssertEqual(DecisionEngine.evaluate(input(activatable: false)), .pass(.notActivatable))
        // Sistem kipi denetimi pencere aramasından önce gelir.
        XCTAssertEqual(DecisionEngine.evaluate(input(hit: .some(nil), frontBundle: "com.apple.loginwindow")), .pass(.systemBusy))
    }

    func testOtherAppIsCandidate() {
        XCTAssertEqual(DecisionEngine.evaluate(input()), .candidate(win, .otherApp))
    }

    func testSameAppIsCandidateAndRespectsToggle() {
        XCTAssertEqual(DecisionEngine.evaluate(input(front: 42)), .candidate(win, .sameApp))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.handleSameAppWindows = false }, front: 42)), .pass(.sameAppOff))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.handleOtherApps = false })), .pass(.otherAppsOff))
    }

    func testUnknownFrontmostTreatedAsOtherApp() {
        XCTAssertEqual(DecisionEngine.evaluate(input(front: nil)), .candidate(win, .otherApp))
    }

    func testDisabledAndPaused() {
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.enabled = false })), .pass(.disabled))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.pausedUntil = self.now.addingTimeInterval(60) })), .pass(.paused))
        // Süresi geçmiş duraklatma engellemez.
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.pausedUntil = self.now.addingTimeInterval(-1) })), .candidate(win, .otherApp))
    }

    func testButtons() {
        XCTAssertEqual(DecisionEngine.evaluate(input(button: .right)), .pass(.buttonNotHandled))
        XCTAssertEqual(DecisionEngine.evaluate(input(button: .other)), .pass(.buttonNotHandled))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.handleRightClick = true }, button: .right)), .candidate(win, .otherApp))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.handleMiddleClick = true }, button: .other)), .candidate(win, .otherApp))
    }

    func testModifierBypass() {
        XCTAssertEqual(DecisionEngine.evaluate(input(modifiers: [.command])), .pass(.modifierBypass))
        XCTAssertEqual(DecisionEngine.evaluate(input(modifiers: [.shift, .command])), .pass(.modifierBypass))
        XCTAssertEqual(DecisionEngine.evaluate(input(modifiers: [.shift])), .candidate(win, .otherApp))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.bypassModifier = .none }, modifiers: [.command])), .candidate(win, .otherApp))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.bypassModifier = .option }, modifiers: [.option])), .pass(.modifierBypass))
    }

    func testNoWindowAndSystemLayers() {
        XCTAssertEqual(DecisionEngine.evaluate(input(hit: .some(nil))), .pass(.noWindow))
        let menuBar = WindowSnapshot(id: 3, pid: 1, layer: 24, bounds: .zero)
        XCTAssertEqual(DecisionEngine.evaluate(input(hit: .some(menuBar))), .pass(.systemLayer))
        let floating = WindowSnapshot(id: 4, pid: 42, layer: 3, bounds: .zero)
        XCTAssertEqual(DecisionEngine.evaluate(input(hit: .some(floating))), .pass(.systemLayer))
    }

    func testAppLists() {
        let rule = AppRule(bundleID: "com.Example.App", displayName: "Example")
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.appRules = [rule] })), .pass(.appExcluded))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.appRules = [rule]; $0.appListMode = .onlyListed })), .candidate(win, .otherApp))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.appListMode = .onlyListed })), .pass(.appExcluded))
        // Paket kimliği bilinmeyen süreçler: kara listede serbest, beyaz listede kapalı.
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.appRules = [rule] }, bundle: nil)), .candidate(win, .otherApp))
        XCTAssertEqual(DecisionEngine.evaluate(input({ $0.appRules = [rule]; $0.appListMode = .onlyListed }, bundle: nil)), .pass(.appExcluded))
    }
}

final class SettingsTests: XCTestCase {
    func testRoundTrip() throws {
        var s = Settings()
        s.bypassModifier = .option
        s.appRules = [AppRule(bundleID: "a.b", displayName: "AB")]
        s.activationTimeoutMs = 222
        s.rippleStyle = .pulse
        s.focusMethod = .compatible
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data), s)
    }

    func testTolerantDecodingAndClamping() throws {
        let json = #"{"enabled":false,"activationTimeoutMs":99999,"settleDelayMs":-5,"bypassModifier":"bogus","unknownKey":1,"appRules":[{"bundleID":"x.y","displayName":"X"},{"bundleID":"X.Y","displayName":"dup"},{"bundleID":"","displayName":"empty"}]}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        XCTAssertFalse(s.enabled)
        XCTAssertEqual(s.activationTimeoutMs, Settings.activationTimeoutRange.upperBound)
        XCTAssertEqual(s.settleDelayMs, 0)
        XCTAssertEqual(s.bypassModifier, .command) // tanınmayan değer -> varsayılan
        XCTAssertEqual(s.appRules.map(\.bundleID), ["x.y"])
        XCTAssertTrue(s.handleOtherApps)
    }

    func testEmptyObjectGivesDefaults() throws {
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: Data("{}".utf8)), Settings())
    }
}

final class StatsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return c
    }()

    func testRecordAndAverages() {
        var st = Stats()
        let d = Date(timeIntervalSince1970: 1_800_000_000)
        st.record(at: d, latencyMs: 20, confirmed: true, calendar: cal)
        st.record(at: d, latencyMs: 40, confirmed: true, calendar: cal)
        st.record(at: d, latencyMs: 150, confirmed: false, calendar: cal)
        XCTAssertEqual(st.total, 3)
        XCTAssertEqual(st.count(on: d, calendar: cal), 3)
        XCTAssertEqual(st.averageLatencyMs, 30)
        XCTAssertEqual(st.timeouts, 1)
        XCTAssertEqual(st.firstUse, d)
        XCTAssertEqual(st.secondsSaved, 3 * Stats.secondsSavedPerClick, accuracy: 0.0001)
    }

    func testLastDaysAndPrune() {
        var st = Stats()
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        for offset in 0..<(Stats.keepDays + 20) {
            let d = cal.date(byAdding: .day, value: -offset, to: today)!
            st.perDay[Stats.dayKey(for: d, calendar: cal)] = offset + 1
        }
        st.prune(now: today, calendar: cal)
        XCTAssertEqual(st.perDay.count, Stats.keepDays + 1)
        let week = st.lastDays(7, endingAt: today, calendar: cal)
        XCTAssertEqual(week.map(\.count), [7, 6, 5, 4, 3, 2, 1])
        XCTAssertTrue(st.lastDays(0, endingAt: today, calendar: cal).isEmpty)
    }

    func testRingBuffer() {
        var rb = RingBuffer<Int>(capacity: 3)
        (1...5).forEach { rb.append($0) }
        XCTAssertEqual(rb.elements, [3, 4, 5])
        rb.replaceLast(9)
        XCTAssertEqual(rb.elements, [3, 4, 9])
        rb.removeAll()
        XCTAssertTrue(rb.elements.isEmpty)
        rb.replaceLast(1)
        XCTAssertEqual(rb.elements, [1])
    }
}

final class OptionClickTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let win = WindowSnapshot(id: 5, pid: 42, layer: 0, bounds: CGRect(x: 0, y: 0, width: 10, height: 10))

    private func verdict(button: MouseButton = .left, modifiers: ModifierSet, front: Int32,
                         _ mutate: (inout Settings) -> Void = { _ in }) -> ClickVerdict {
        var s = Settings()
        mutate(&s)
        return DecisionEngine.evaluate(ClickInput(settings: s, now: now, button: button, modifiers: modifiers,
                                                  hit: win, frontmostPID: front, targetBundleID: "com.example.app"))
    }

    func testOptionClickOnOtherAppIsLeftToTheSystem() {
        XCTAssertEqual(verdict(modifiers: [.option], front: 7), .pass(.systemGesture))
        XCTAssertEqual(verdict(modifiers: [.option, .shift], front: 7), .pass(.systemGesture))
    }

    func testOptionClickOnSameAppWindowIsStillHandled() {
        XCTAssertEqual(verdict(modifiers: [.option], front: 42), .candidate(win, .sameApp))
    }

    func testOptionRuleOnlyAppliesToPlainLeftClicks() {
        // Sağ tuş (ve ⌃-tıklama = sağ tık) gizleme hareketi değildir.
        XCTAssertEqual(verdict(button: .right, modifiers: [.option], front: 7) { $0.handleRightClick = true },
                       .candidate(win, .otherApp))
        XCTAssertEqual(verdict(modifiers: [.option, .control], front: 7) { $0.handleRightClick = true },
                       .candidate(win, .otherApp))
        // Atlama tuşu ⌥ ise zaten atlanmıştır.
        XCTAssertEqual(verdict(modifiers: [.option], front: 7) { $0.bypassModifier = .option }, .pass(.modifierBypass))
    }
}

final class WindowStackTests: XCTestCase {
    private func w(_ id: UInt32, pid: Int32 = 1, layer: Int = 0, _ rect: CGRect, alpha: Double = 1) -> WindowSnapshot {
        WindowSnapshot(id: id, pid: pid, layer: layer, bounds: rect, alpha: alpha)
    }
    private let big = CGRect(x: 0, y: 0, width: 400, height: 300)

    func testOpenMenuDetection() {
        let menu = w(50, pid: 9, layer: WindowStack.popUpMenuLayer, CGRect(x: 10, y: 10, width: 120, height: 200))
        let windows = [menu, w(1, big)]
        XCTAssertEqual(WindowStack.openMenu(in: windows, ignoring: [])?.id, 50)
        XCTAssertNil(WindowStack.openMenu(in: windows, ignoring: [50]))
        XCTAssertNil(WindowStack.openMenu(in: windows, ignoring: [], persistent: [50]))
        XCTAssertNil(WindowStack.openMenu(in: [w(1, big)], ignoring: []))
        // Görünmez (saydam / boş) menü düzeyi pencereler sayılmaz.
        let ghost = w(51, layer: WindowStack.popUpMenuLayer, big, alpha: 0)
        let empty = w(52, layer: WindowStack.popUpMenuLayer, .zero)
        XCTAssertNil(WindowStack.openMenu(in: [ghost, empty, w(1, big)], ignoring: []))
    }

    func testModalPanelBelongsToTargetProcessOnly() {
        let alert = w(60, pid: 5, layer: WindowStack.modalPanelLayer, CGRect(x: 50, y: 50, width: 200, height: 100))
        let windows = [alert, w(1, pid: 5, big), w(2, pid: 6, big)]
        XCTAssertEqual(WindowStack.modalPanel(of: 5, in: windows, excluding: 1)?.id, 60)
        XCTAssertNil(WindowStack.modalPanel(of: 6, in: windows, excluding: 2))
        // Tıklanan pencerenin kendisi modal panel ise engel sayılmaz.
        XCTAssertNil(WindowStack.modalPanel(of: 5, in: windows, excluding: 60))
    }

    func testObstructorsAreNormalWindowsInFrontThatIntersect() {
        let target = w(1, CGRect(x: 100, y: 100, width: 300, height: 200))
        let overlapping = w(2, CGRect(x: 300, y: 200, width: 300, height: 200))
        let apart = w(3, CGRect(x: 900, y: 900, width: 100, height: 100))
        let panel = w(4, layer: 3, CGRect(x: 100, y: 100, width: 50, height: 50))
        let behind = w(5, CGRect(x: 100, y: 100, width: 300, height: 200))
        let windows = [panel, apart, overlapping, target, behind]
        XCTAssertEqual(WindowStack.obstructors(of: 1, in: windows, ignoring: [])?.map(\.id), [2])
        XCTAssertEqual(WindowStack.obstructors(of: 1, in: windows, ignoring: [2])?.map(\.id), [])
        XCTAssertNil(WindowStack.obstructors(of: 99, in: windows, ignoring: []))
        XCTAssertEqual(WindowStack.topNormalWindow(in: windows, ignoring: [])?.id, 3)
        XCTAssertEqual(WindowStack.topNormalWindow(in: windows, ignoring: [3])?.id, 2)
    }
}

final class PostClickPolicyTests: XCTestCase {
    private func w(_ id: UInt32, pid: Int32 = 1, layer: Int = 0, _ rect: CGRect) -> WindowSnapshot {
        WindowSnapshot(id: id, pid: pid, layer: layer, bounds: rect)
    }
    private let frame = CGRect(x: 0, y: 0, width: 400, height: 300)

    func testWindowsAboveIgnoresIntersectionButNotLayer() {
        let apart = w(2, CGRect(x: 1000, y: 0, width: 100, height: 100))
        let panel = w(3, layer: 3, frame)
        let windows = [panel, apart, w(4, frame), w(1, frame), w(5, frame)]
        XCTAssertEqual(WindowStack.windowsAbove(1, in: windows, ignoring: [])?.map(\.id), [2, 4])
        XCTAssertEqual(WindowStack.windowsAbove(1, in: windows, ignoring: [4])?.map(\.id), [2])
        XCTAssertNil(WindowStack.windowsAbove(9, in: windows, ignoring: []))
    }

    // Hedef: pencere 1 (uygulama 10). Başka uygulama: 20.
    private func raise(_ windows: [WindowSnapshot], above: Set<UInt32>, ignoring: Set<UInt32> = []) -> Bool {
        PostClickPolicy.shouldRaise(target: 1, targetPID: 10, windows: windows, aboveAtDown: above, ignoring: ignoring)
    }

    func testRaisesWhenAnotherAppsWindowStillCoversTheTarget() {
        XCTAssertTrue(raise([w(2, pid: 20, frame), w(1, pid: 10, frame)], above: [2]))
        // 2 numaralı pencereyi tıklamanın kendisi açtı (ör. başka uygulamada açılan pencere): üstüne çıkma.
        XCTAssertFalse(raise([w(2, pid: 20, frame), w(1, pid: 10, frame)], above: []))
        // 2 basış anında vardı ama hedefin ARKASINDAYDI; öne sonradan geçti: üstüne çıkma.
        XCTAssertFalse(raise([w(2, pid: 20, frame), w(3, pid: 20, frame), w(1, pid: 10, frame)], above: [3]))
    }

    func testDoesNotRaiseOverOwnAppWindowsWithoutEvidence() {
        // Önünde yalnızca kendi uygulamasının penceresi var: tıklama onu öne çıkarmış olabilir (yardımcı pencere).
        XCTAssertFalse(raise([w(3, pid: 10, frame), w(1, pid: 10, frame)], above: [3]))
        // Başka uygulamanın penceresi de hâlâ öndeyse tıklama hedefi hiç öne almamıştır: öne getir.
        XCTAssertTrue(raise([w(3, pid: 10, frame), w(2, pid: 20, frame), w(1, pid: 10, frame)], above: [2, 3]))
        // Kanıt penceresi hedefle kesişmese de olur (sıra bozulmamış demektir).
        let apart = w(2, pid: 20, CGRect(x: 2000, y: 0, width: 100, height: 100))
        XCTAssertTrue(raise([apart, w(3, pid: 10, frame), w(1, pid: 10, frame)], above: [2, 3]))
    }

    func testDoesNotRaiseWhenAlreadyOnTopOrGone() {
        XCTAssertFalse(raise([w(1, pid: 10, frame), w(2, pid: 20, frame)], above: [2]))
        XCTAssertFalse(raise([w(2, pid: 20, frame)], above: [2]))
        // Önde ama kesişmeyen pencere engel değildir.
        let apart = w(2, pid: 20, CGRect(x: 1000, y: 0, width: 100, height: 100))
        XCTAssertFalse(raise([apart, w(1, pid: 10, frame)], above: [2]))
    }

    // Hedef: pencere 1 (uygulama 10). Önceki uygulama: 20.
    private func suppressed(_ windows: [WindowSnapshot], existing: Set<UInt32>, ignoring: Set<UInt32> = []) -> Bool {
        PostClickPolicy.orderingWasSuppressed(target: 1, targetPID: 10, windows: windows,
                                              existingAtDown: existing, ignoring: ignoring)
    }

    func testBackgroundFileDragIsHandedBack() {
        // Önceki uygulamanın penceresi hâlâ hedefin önünde: macOS hedefi bilerek öne almadı.
        XCTAssertTrue(suppressed([w(2, pid: 20, frame), w(1, pid: 10, frame)], existing: [1, 2]))
        // Kesişmese de kanıttır (hızlı yol pencere sırasına dokunmaz).
        let apart = w(2, pid: 20, CGRect(x: 2000, y: 0, width: 100, height: 100))
        XCTAssertTrue(suppressed([apart, w(1, pid: 10, frame)], existing: [1, 2]))
    }

    func testNoHandBackWhenTheWindowCameForward() {
        // Başlık çubuğundan taşıma, kaydırma çubuğu, metin seçimi: hedef en önde.
        XCTAssertFalse(suppressed([w(1, pid: 10, frame), w(2, pid: 20, frame)], existing: [1, 2]))
        // Öndeki tek pencere bizim katmanımızsa hedef en öndedir.
        XCTAssertFalse(suppressed([w(2, pid: 20, frame), w(1, pid: 10, frame)], existing: [1, 2], ignoring: [2]))
        // Pencere kapandıysa geri verilecek bir durum yoktur.
        XCTAssertFalse(suppressed([w(2, pid: 20, frame)], existing: [1, 2]))
    }

    func testNoHandBackForWindowsOfTheSameAppOrNewWindows() {
        // Sekme başka bir pencereye bırakıldı: öndeki pencere hedef uygulamanın kendi penceresi.
        XCTAssertFalse(suppressed([w(3, pid: 10, frame), w(1, pid: 10, frame), w(2, pid: 20, frame)], existing: [1, 2, 3]))
        // Hedefin üstünde duran yardımcı (çocuk) pencere.
        XCTAssertFalse(suppressed([w(3, pid: 10, CGRect(x: 10, y: 10, width: 50, height: 50)), w(1, pid: 10, frame)],
                                  existing: [1, 3]))
        // Sekme dışarı sürüklendi: yeni pencere açıldı. Önceki uygulamanın penceresi hâlâ önde olsa bile dokunma.
        XCTAssertFalse(suppressed([w(4, pid: 10, frame), w(2, pid: 20, frame), w(1, pid: 10, frame)], existing: [1, 2]))
        // Sürükleme sırasında başka bir uygulamada açılan pencere kanıt sayılmaz.
        XCTAssertFalse(suppressed([w(5, pid: 30, frame), w(1, pid: 10, frame)], existing: [1]))
    }

    func testTitleStrip() {
        let bounds = CGRect(x: 100, y: 200, width: 500, height: 400)
        XCTAssertTrue(WindowControls.isInTitleStrip(CGPoint(x: 120, y: 215), windowBounds: bounds))
        XCTAssertFalse(WindowControls.isInTitleStrip(CGPoint(x: 120, y: 200 + WindowControls.titleStripHeight + 1), windowBounds: bounds))
        XCTAssertFalse(WindowControls.isInTitleStrip(CGPoint(x: 50, y: 215), windowBounds: bounds))
    }
}

final class ClickTrackTests: XCTestCase {
    func testSmallJitterIsNotADrag() {
        var track = ClickTrack(button: .left, downPoint: CGPoint(x: 100, y: 100))
        XCTAssertFalse(track.wasDrag)
        track.moved(to: CGPoint(x: 102, y: 103))
        XCTAssertFalse(track.wasDrag)
    }

    func testDragIsRememberedEvenIfPointerReturns() {
        var track = ClickTrack(button: .left, downPoint: CGPoint(x: 100, y: 100))
        track.moved(to: CGPoint(x: 160, y: 100))
        track.moved(to: CGPoint(x: 100, y: 100))
        XCTAssertTrue(track.wasDrag)
        XCTAssertEqual(track.maxDistance, 60, accuracy: 0.001)
    }
}

final class BackoffTableTests: XCTestCase {
    func testEscalatesAndClears() {
        var table = BackoffTable<UInt32>()
        XCTAssertFalse(table.isBlocked(7, now: 0))
        table.recordMiss(7, now: 100)
        XCTAssertTrue(table.isBlocked(7, now: 100.5))
        XCTAssertFalse(table.isBlocked(7, now: 101.1))
        table.recordMiss(7, now: 102)
        XCTAssertTrue(table.isBlocked(7, now: 109))
        XCTAssertFalse(table.isBlocked(7, now: 110.1))
        table.recordMiss(7, now: 111)
        XCTAssertTrue(table.isBlocked(7, now: 170))
        table.recordMiss(7, now: 200)
        table.recordMiss(7, now: 900)
        XCTAssertEqual(table.misses(7), 5)
        XCTAssertTrue(table.isBlocked(7, now: 1499))   // en uzun adımda kalır
        XCTAssertFalse(table.isBlocked(7, now: 1501))
        XCTAssertFalse(table.isBlocked(8, now: 1000))  // başka pencere etkilenmez
        table.clear(7)
        XCTAssertFalse(table.isBlocked(7, now: 901))
        XCTAssertEqual(table.misses(7), 0)
    }

    func testLongQuietPeriodRestartsTheCount() {
        var table = BackoffTable<UInt32>()
        table.recordMiss(7, now: 0)                       // 1 sn
        table.recordMiss(7, now: 100)                     // 2. başarısızlık: 8 sn
        XCTAssertEqual(table.misses(7), 2)
        // Saatler sonra tek bir başarısızlık "üçüncü" sayılmamalı.
        let later = 108 + BackoffTable<UInt32>.memory + 1
        table.recordMiss(7, now: later)
        XCTAssertEqual(table.misses(7), 1)
        XCTAssertTrue(table.isBlocked(7, now: later + 0.5))
        XCTAssertFalse(table.isBlocked(7, now: later + 1.1))
    }

    func testPruneForgetsOldEntries() {
        var table = BackoffTable<UInt32>()
        table.recordMiss(1, now: 0)
        table.recordMiss(2, now: 5000)
        table.prune(now: 5001)
        XCTAssertEqual(table.count, 1)
        XCTAssertEqual(table.misses(1), 0)
        XCTAssertEqual(table.misses(2), 1)
    }
}

final class FastPathHealthTests: XCTestCase {
    func testOnlyConfirmedAfterAssistCountsAgainstTheFastPath() {
        var health = FastPathHealth()
        // Zaman aşımları ve yanıtsızlık hızlı yolun suçu sayılmaz.
        for _ in 0..<10 { health.record(pid: 5, windowID: 70, confirmed: false, assisted: true, now: 0) }
        for _ in 0..<10 { health.record(pid: 5, windowID: 70, confirmed: false, assisted: false, now: 0) }
        XCTAssertFalse(health.isDemoted(5, now: 1))
        health.record(pid: 5, windowID: 70, confirmed: true, assisted: true, now: 1)
        health.record(pid: 5, windowID: 70, confirmed: true, assisted: true, now: 2)
        XCTAssertFalse(health.isDemoted(5, now: 3))
        // Araya giren temiz bir hızlı etkinleştirme sayacı sıfırlar.
        health.record(pid: 5, windowID: 70, confirmed: true, assisted: false, now: 3)
        health.record(pid: 5, windowID: 70, confirmed: true, assisted: true, now: 4)
        health.record(pid: 5, windowID: 70, confirmed: true, assisted: true, now: 5)
        XCTAssertFalse(health.isDemoted(5, now: 6))
        health.record(pid: 5, windowID: 70, confirmed: true, assisted: true, now: 6)
        XCTAssertTrue(health.isDemoted(5, now: 7))
    }

    func testTwoTimeoutsOnOneWindowAskForACompatibleTrial() {
        var health = FastPathHealth()
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: true, timedOut: true, now: 1)
        XCTAssertFalse(health.needsTrial(pid: 5, windowID: 70))
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: true, timedOut: true, now: 2)
        XCTAssertTrue(health.needsTrial(pid: 5, windowID: 70))
        XCTAssertFalse(health.isDemoted(5, now: 3))
        // Deneme işe yaradı: uygulama uyumlu yola alınır.
        health.recordTrial(pid: 5, windowID: 70, confirmed: true, now: 3)
        XCTAssertFalse(health.needsTrial(pid: 5, windowID: 70))
        XCTAssertTrue(health.isDemoted(5, now: 4))
    }

    func testTimeoutsOnOneWindowDoNotAffectOtherWindows() {
        var health = FastPathHealth()
        // Anahtar olamayan 70 numaralı pencere iki kez zaman aşımına uğradı…
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: false, timedOut: true, now: 1)
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: false, timedOut: true, now: 2)
        // …ama uygulamanın sağlıklı 71 numaralı penceresi hızlı yolda kalır.
        XCTAssertFalse(health.needsTrial(pid: 5, windowID: 71))
        health.record(pid: 5, windowID: 71, confirmed: true, assisted: false, now: 10_000)
        XCTAssertFalse(health.isDemoted(5, now: 10_001))
        XCTAssertTrue(health.needsTrial(pid: 5, windowID: 70))
        // Pencere numarası başka bir sürece geçtiyse eski sayaç geçersizdir.
        XCTAssertFalse(health.needsTrial(pid: 6, windowID: 70))
    }

    func testFailedTrialKeepsTheFastPath() {
        var health = FastPathHealth()
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: false, timedOut: true, now: 1)
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: false, timedOut: true, now: 2)
        // Uyumlu yol da yetmedi: pencere hiçbir yolla anahtar olamıyor; hızlı yol yerinde kalır.
        health.recordTrial(pid: 5, windowID: 70, confirmed: false, now: 3)
        XCTAssertFalse(health.needsTrial(pid: 5, windowID: 70))
        XCTAssertFalse(health.isDemoted(5, now: 4))
    }

    func testCleanConfirmationResetsTimeouts() {
        var health = FastPathHealth()
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: false, timedOut: true, now: 1)
        health.record(pid: 5, windowID: 70, confirmed: true, assisted: false, now: 2)
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: false, timedOut: true, now: 3)
        XCTAssertFalse(health.needsTrial(pid: 5, windowID: 70))
        // Doğrudan uyumlu yola alma (olay kayıtları gönderilemediğinde) sayaçları da temizler.
        health.record(pid: 5, windowID: 70, confirmed: false, assisted: false, timedOut: true, now: 4)
        health.demote(5, now: 5)
        XCTAssertTrue(health.isDemoted(5, now: 6))
        XCTAssertFalse(health.needsTrial(pid: 5, windowID: 70))
    }

    func testDemotionIsPerProcessAndExpires() {
        var health = FastPathHealth()
        for index in 0..<FastPathHealth.demoteAfter {
            health.record(pid: 5, windowID: 70, confirmed: true, assisted: true, now: Double(index))
        }
        XCTAssertTrue(health.isDemoted(5, now: 10))
        XCTAssertFalse(health.isDemoted(6, now: 10))
        XCTAssertFalse(health.isDemoted(5, now: 10 + FastPathHealth.demotionPeriod))
    }
}

final class OverlayAgingTests: XCTestCase {
    func testOnlyContinuouslyVisibleWindowsBecomePersistent() {
        var aging = OverlayAging(threshold: 3)
        XCTAssertEqual(aging.observe([1, 2]), [])
        XCTAssertEqual(aging.observe([1, 2]), [])
        XCTAssertEqual(aging.observe([1]), [1])          // 1: üç kesintisiz gözlem
        XCTAssertEqual(aging.observe([1, 2]), [1])       // 2 kesintiye uğradı, baştan sayılır
        XCTAssertEqual(aging.observe([2]), [])           // 1 kayboldu
        XCTAssertEqual(aging.observe([2]), [2])
    }
}

final class AppVersionTests: XCTestCase {
    func testParsesAndCompares() {
        XCTAssertEqual(AppVersion("1.2.3")?.components, [1, 2, 3])
        XCTAssertEqual(AppVersion(" v1.2 ")?.components, [1, 2])
        XCTAssertEqual(AppVersion("1.2"), AppVersion("1.2.0"))
        XCTAssertEqual(AppVersion("1.2")?.hashValue, AppVersion("v1.2.0.0")?.hashValue)
        XCTAssertLessThan(AppVersion("1.9.9")!, AppVersion("1.10")!)       // sayısal, sözlük sırası değil
        XCTAssertLessThan(AppVersion("1.0")!, AppVersion("1.0.1")!)
        XCTAssertFalse(AppVersion("2.0")! < AppVersion("2.0.0")!)
        XCTAssertGreaterThan(AppVersion("10.0")!, AppVersion("9.99.99")!)
        XCTAssertEqual(AppVersion("1.2")?.description, "1.2.0")
        XCTAssertEqual(AppVersion("0")?.description, "0.0.0")
    }

    func testRejectsAnythingThatIsNotDottedNumbers() {
        for bad in ["", "v", "1.", ".1", "1..2", "1.2.3.4.5", "1.2-beta", "1.2.0-rc1", "latest", "1,2", "1.x",
                    "-1.2", "1.2 3", "１.２", "1.99999999999", "vv1.0"] {
            XCTAssertNil(AppVersion(bad), bad)
        }
    }
}

final class ReleaseFeedTests: XCTestCase {
    let repo = "ornek-kisi/TekTik"

    func json(tag: String = "v1.2.0", draft: Bool = false, prerelease: Bool = false, assets: [[String: Any]]? = nil,
              extra: [String: Any] = [:]) -> Data {
        var object: [String: Any] = [
            "tag_name": tag, "name": "TekTık 1.2.0", "body": "- yenilik\r\n- düzeltme\n",
            "draft": draft, "prerelease": prerelease,
            "html_url": "https://github.com/ornek-kisi/TekTik/releases/tag/\(tag)",
            "published_at": "2026-12-30T10:00:00Z",
            "assets": assets ?? [asset()],
        ]
        for (key, value) in extra { object[key] = value }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    func asset(name: String = "TekTik-1.2.0.zip", url: String? = nil, size: Int = 4_000_000,
               digest: String? = nil, state: String = "uploaded") -> [String: Any] {
        var item: [String: Any] = [
            "name": name, "size": size, "state": state,
            "browser_download_url": url ?? "https://github.com/ornek-kisi/TekTik/releases/download/v1.2.0/\(name)",
        ]
        if let digest { item["digest"] = digest }
        return item
    }

    func testRepositoryValidation() {
        XCTAssertTrue(ReleaseFeed.isValidRepository("ornek-kisi/TekTik"))
        XCTAssertTrue(ReleaseFeed.isValidRepository("a/b.c_d-e"))
        for bad in ["", "tek", "a/b/c", "/b", "a/", "-a/b", "a-/b", "a b/c", "a/..", "a/.", "a/b?x=1", "a/b#c",
                    "a/b%2f", "ğ/b", "a/b c", "../x", "a\n/b"] {
            XCTAssertFalse(ReleaseFeed.isValidRepository(bad), bad)
            XCTAssertNil(ReleaseFeed.latestReleaseURL(repository: bad), bad)
        }
        XCTAssertEqual(ReleaseFeed.latestReleaseURL(repository: repo)?.absoluteString,
                       "https://api.github.com/repos/ornek-kisi/TekTik/releases/latest")
    }

    func testParsesARelease() throws {
        let digest = String(repeating: "ab", count: 32)
        let data = json(assets: [asset(digest: "sha256:" + digest.uppercased())])
        let release = try XCTUnwrap(ReleaseFeed.parse(data, repository: repo, appName: "TekTik"))
        XCTAssertEqual(release.version, AppVersion("1.2"))
        XCTAssertEqual(release.tag, "v1.2.0")
        XCTAssertEqual(release.title, "TekTık 1.2.0")
        XCTAssertEqual(release.notes, "- yenilik\n- düzeltme")
        XCTAssertEqual(release.pageURL.absoluteString, "https://github.com/ornek-kisi/TekTik/releases/tag/v1.2.0")
        XCTAssertNotNil(release.publishedAt)
        XCTAssertEqual(release.asset?.name, "TekTik-1.2.0.zip")
        XCTAssertEqual(release.asset?.size, 4_000_000)
        XCTAssertEqual(release.asset?.sha256, digest)
    }

    func testSkipsDraftsAndPrereleases() throws {
        XCTAssertNil(try ReleaseFeed.parse(json(draft: true), repository: repo, appName: "TekTik"))
        XCTAssertNil(try ReleaseFeed.parse(json(prerelease: true), repository: repo, appName: "TekTik"))
    }

    func testRejectsMalformedResponsesAndOddTags() {
        XCTAssertThrowsError(try ReleaseFeed.parse(Data("[]".utf8), repository: repo, appName: "TekTik"))
        XCTAssertThrowsError(try ReleaseFeed.parse(Data("{\"message\":\"Not Found\"}".utf8), repository: repo, appName: "TekTik"))
        XCTAssertThrowsError(try ReleaseFeed.parse(Data("<html>".utf8), repository: repo, appName: "TekTik"))
        XCTAssertThrowsError(try ReleaseFeed.parse(json(tag: "1.2.0-beta"), repository: repo, appName: "TekTik")) { error in
            XCTAssertEqual(error as? ReleaseFeed.ParseError, .unrecognizedVersion("1.2.0-beta"))
        }
        XCTAssertThrowsError(try ReleaseFeed.parse(json(), repository: "kötü depo", appName: "TekTik"))
    }

    /// Sayfa ve indirme adresleri yanıttan alınmaz; depo adı ve etiketten kurulur. Yanıt ne gösterirse
    /// göstersin (başka site, başka depo, "../" ile kaçış, kullanıcı adı, kapı) sonuç değişmez.
    func testAddressesAreBuiltNotTakenFromTheResponse() throws {
        let hostile = [
            "https://evil.example/ornek-kisi/TekTik/releases/tag/v1.2.0",
            "https://github.com/baskasi/TekTik/releases/tag/v1.2.0",
            "https://github.com/ornek-kisi/TekTik/releases/../../../evil/repo/releases/download/v1/x.dmg",
            "https://github.com/ornek-kisi/TekTik/releases/%2e%2e/%2e%2e/%2e%2e/evil/repo/releases/download/v1/x.dmg",
            "https://user:pw@github.com:8443/ornek-kisi/TekTik/releases/tag/v1.2.0",
            "javascript:alert(1)",
        ]
        for text in hostile {
            let download = text.replacingOccurrences(of: "/releases/tag/v1.2.0", with: "/releases/download/v1.2.0/TekTik-1.2.0.zip")
            let data = json(assets: [asset(url: download)], extra: ["html_url": text])
            let release = try XCTUnwrap(ReleaseFeed.parse(data, repository: repo, appName: "TekTik"))
            XCTAssertEqual(release.pageURL.absoluteString, "https://github.com/ornek-kisi/TekTik/releases/tag/v1.2.0", text)
            XCTAssertEqual(release.asset?.url.absoluteString,
                           "https://github.com/ornek-kisi/TekTik/releases/download/v1.2.0/TekTik-1.2.0.zip", text)
        }
        XCTAssertNil(ReleaseFeed.releasePageURL(repository: repo, tag: "v1/../x"))
        XCTAssertNil(ReleaseFeed.releasePageURL(repository: repo, tag: ".."))
        XCTAssertNil(ReleaseFeed.releasePageURL(repository: repo, tag: "v1 0"))
        XCTAssertNil(ReleaseFeed.assetURL(repository: repo, tag: "v1.0.0", name: "../TekTik.zip"))
        XCTAssertNil(ReleaseFeed.assetURL(repository: repo, tag: "v1.0.0", name: "TekTik?.zip"))
        XCTAssertNil(ReleaseFeed.assetURL(repository: "kötü depo", tag: "v1.0.0", name: "TekTik.zip"))
    }

    func testUnsuitableAssetsAreIgnored() throws {
        let bad: [[String: Any]] = [
            asset(name: "TekTik-1.2.0.dmg"),
            asset(name: "Baska-1.2.0.zip"),
            asset(name: "TekTik/1.2.0.zip"),
            asset(name: "TekTik-1.2.0 (1).zip"),
            asset(name: "TekTik-..%2f.zip"),
            asset(size: 0),
            asset(size: ReleaseFeed.maxAssetBytes + 1),
            asset(state: "starter"),
        ]
        for item in bad {
            let release = try XCTUnwrap(ReleaseFeed.parse(json(assets: [item]), repository: repo, appName: "TekTik"))
            XCTAssertNil(release.asset, "\(item)")
        }
        // Paket yoksa sürüm yine bildirilir (kullanıcı sayfaya yönlendirilir).
        XCTAssertNotNil(try ReleaseFeed.parse(json(assets: []), repository: repo, appName: "TekTik"))
        // Etiket adrese gömülemeyecek biçimdeyse sürüm tanınmaz.
        XCTAssertThrowsError(try ReleaseFeed.parse(json(tag: " v1.2.0"), repository: repo, appName: "TekTik"))
    }

    func testReleaseIndexRedirect() {
        XCTAssertTrue(ReleaseFeed.isReleaseIndex(location: "https://github.com/ornek-kisi/TekTik/releases", repository: repo))
        XCTAssertTrue(ReleaseFeed.isReleaseIndex(location: "https://github.com/Ornek-Kisi/tektik/releases/", repository: repo))
        for other in ["https://github.com/baskasi/TekTik/releases", "https://github.com/ornek-kisi/TekTik",
                      "https://github.com/ornek-kisi/TekTik/releases/tag/v1.0.0", "https://evil.example/ornek-kisi/TekTik/releases",
                      "http://github.com/ornek-kisi/TekTik/releases", "https://github.com/ornek-kisi/TekTik/releases?x=1",
                      "https://github.com/ornek-kisi/TekTik/releases/../../../baskasi/x/releases", ""] {
            XCTAssertFalse(ReleaseFeed.isReleaseIndex(location: other, repository: repo), other)
        }
    }

    func testAssetSelection() throws {
        // Tam adı tutan paket, diğer adaylar arasından seçilir.
        let several = json(assets: [asset(name: "TekTik-kaynak.zip"), asset(name: "tektik-1.2.0.ZIP"), asset(name: "notlar.txt")])
        XCTAssertEqual(try ReleaseFeed.parse(several, repository: repo, appName: "TekTik")?.asset?.name, "tektik-1.2.0.ZIP")
        // Tek aday varsa adı tam tutmasa da kabul edilir.
        let single = json(assets: [asset(name: "TekTik.zip"), asset(name: "notlar.txt")])
        XCTAssertEqual(try ReleaseFeed.parse(single, repository: repo, appName: "TekTik")?.asset?.name, "TekTik.zip")
        // Birden çok aday ve tam eşleşme yoksa tahmin yürütülmez.
        let ambiguous = json(assets: [asset(name: "TekTik-a.zip"), asset(name: "TekTik-b.zip")])
        XCTAssertNil(try XCTUnwrap(ReleaseFeed.parse(ambiguous, repository: repo, appName: "TekTik")).asset)
        // Bozuk özet yok sayılır, paket yine kabul edilir.
        let oddDigest = json(assets: [asset(digest: "sha256:xyz")])
        let release = try XCTUnwrap(ReleaseFeed.parse(oddDigest, repository: repo, appName: "TekTik"))
        XCTAssertNotNil(release.asset)
        XCTAssertNil(release.asset?.sha256)
    }

    func testTrustedDownloadHosts() {
        for good in ["https://github.com/a/b", "https://objects.githubusercontent.com/x",
                     "https://release-assets.githubusercontent.com/x?sig=1", "https://GitHub.com/a", "https://github.com:443/a"] {
            XCTAssertTrue(ReleaseFeed.isTrustedDownloadURL(URL(string: good)!), good)
        }
        for bad in ["http://github.com/a/b", "https://github.com.evil.example/a", "https://evilgithub.com/a",
                    "https://evilgithubusercontent.com/a", "https://api.github.com/a", "file:///tmp/a",
                    "https://x@github.com/a", "https://github.com:8443/a", "ftp://github.com/a"] {
            XCTAssertFalse(ReleaseFeed.isTrustedDownloadURL(URL(string: bad)!), bad)
        }
    }

    func testFallbackReleaseFromRedirect() {
        let release = ReleaseFeed.releaseFromRedirect(location: "https://github.com/Ornek-Kisi/tektik/releases/tag/v1.3.0",
                                                      repository: repo, appName: "TekTik")
        XCTAssertEqual(release?.version, AppVersion("1.3"))
        XCTAssertEqual(release?.tag, "v1.3.0")
        XCTAssertEqual(release?.pageURL.absoluteString, "https://github.com/ornek-kisi/TekTik/releases/tag/v1.3.0")
        XCTAssertEqual(release?.asset?.url.absoluteString, "https://github.com/ornek-kisi/TekTik/releases/download/v1.3.0/TekTik-1.3.0.zip")
        XCTAssertNil(release?.asset?.size)
        XCTAssertNil(release?.asset?.sha256)
        XCTAssertEqual(release?.notes, "")
        // Etiket "v" taşımıyorsa paket adresi yine etiketin kendisiyle kurulur.
        XCTAssertEqual(ReleaseFeed.releaseFromRedirect(location: "https://github.com/ornek-kisi/TekTik/releases/tag/2.0",
                                                       repository: repo, appName: "TekTik")?.asset?.url.absoluteString,
                       "https://github.com/ornek-kisi/TekTik/releases/download/2.0/TekTik-2.0.0.zip")
        for bad in [
            "https://github.com/ornek-kisi/TekTik/releases",                       // yayımlanmış sürüm yok
            "https://github.com/ornek-kisi/TekTik/releases/tag/",
            "https://github.com/ornek-kisi/TekTik/releases/tag/v1.3.0-beta",       // ön sürüm etiketi
            "https://github.com/ornek-kisi/TekTik/releases/tag/v1.3.0/x",
            "https://github.com/ornek-kisi/TekTik/releases/tag/v1%2F3",
            "https://github.com/baskasi/TekTik/releases/tag/v1.3.0",
            "https://github.com/ornek-kisi/TekTik-2/releases/tag/v1.3.0",
            "http://github.com/ornek-kisi/TekTik/releases/tag/v1.3.0",
            "https://evil.example/ornek-kisi/TekTik/releases/tag/v1.3.0",
            "https://github.com.evil.example/ornek-kisi/TekTik/releases/tag/v1.3.0",
            "https://github.com/ornek-kisi/TekTik/releases/tag/v1.3.0?x=1",
            "/ornek-kisi/TekTik/releases/tag/v1.3.0",
            "",
        ] {
            XCTAssertNil(ReleaseFeed.releaseFromRedirect(location: bad, repository: repo, appName: "TekTik"), bad)
        }
        XCTAssertNil(ReleaseFeed.releaseFromRedirect(location: "https://github.com/a/b/releases/tag/v1.0.0", repository: "kötü depo", appName: "TekTik"))
    }

    func testLongNotesAreTruncated() throws {
        let data = json(extra: ["body": String(repeating: "a", count: 50_000)])
        let release = try XCTUnwrap(ReleaseFeed.parse(data, repository: repo, appName: "TekTik"))
        XCTAssertEqual(release.notes.count, 20_001)
    }
}

final class UpdateScheduleTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    func testCheckIsDue() {
        XCTAssertTrue(UpdateSchedule.isCheckDue(now: now, lastSuccess: nil, lastAttempt: nil))
        XCTAssertFalse(UpdateSchedule.isCheckDue(now: now, lastSuccess: now.addingTimeInterval(-3600 * 5), lastAttempt: now.addingTimeInterval(-3600 * 5)))
        XCTAssertTrue(UpdateSchedule.isCheckDue(now: now, lastSuccess: now.addingTimeInterval(-3600 * 25), lastAttempt: now.addingTimeInterval(-3600 * 25)))
        // Son deneme başarısız olduysa bir saat beklenir, sonra yeniden denenir.
        XCTAssertFalse(UpdateSchedule.isCheckDue(now: now, lastSuccess: now.addingTimeInterval(-3600 * 48), lastAttempt: now.addingTimeInterval(-600)))
        XCTAssertTrue(UpdateSchedule.isCheckDue(now: now, lastSuccess: now.addingTimeInterval(-3600 * 48), lastAttempt: now.addingTimeInterval(-3700)))
        // Saat geri alınmışsa gelecekteki kayıtlar denetimi sonsuza dek engellemez.
        XCTAssertTrue(UpdateSchedule.isCheckDue(now: now, lastSuccess: now.addingTimeInterval(86_400 * 400), lastAttempt: now.addingTimeInterval(86_400 * 400)))
    }

    func testAnnouncement() {
        let current = AppVersion("1.0")!, newer = AppVersion("1.1")!
        XCTAssertTrue(UpdateSchedule.shouldAnnounce(latest: newer, current: current, skipped: nil, postponedUntil: nil, now: now))
        XCTAssertFalse(UpdateSchedule.shouldAnnounce(latest: current, current: current, skipped: nil, postponedUntil: nil, now: now))
        XCTAssertFalse(UpdateSchedule.shouldAnnounce(latest: AppVersion("0.9")!, current: current, skipped: nil, postponedUntil: nil, now: now))
        // Atlanan sürüm yeniden sorulmaz; ondan yenisi çıkınca sorulur.
        XCTAssertFalse(UpdateSchedule.shouldAnnounce(latest: newer, current: current, skipped: newer, postponedUntil: nil, now: now))
        XCTAssertTrue(UpdateSchedule.shouldAnnounce(latest: AppVersion("1.2")!, current: current, skipped: newer, postponedUntil: nil, now: now))
        // Yalnızca atlanan sürümün kendisi susturulur: geri çekilen yüksek numaralı bir sürüm atlandıysa
        // ondan KÜÇÜK numaralı sonraki gerçek sürümler yine duyurulur.
        let bogus = AppVersion("999.0")!
        XCTAssertFalse(UpdateSchedule.shouldAnnounce(latest: bogus, current: current, skipped: bogus, postponedUntil: nil, now: now))
        XCTAssertTrue(UpdateSchedule.shouldAnnounce(latest: newer, current: current, skipped: bogus, postponedUntil: nil, now: now))
        XCTAssertTrue(UpdateSchedule.shouldAnnounce(latest: AppVersion("2.0")!, current: current, skipped: bogus, postponedUntil: nil, now: now))
        // "Daha sonra" süresi dolana kadar hatırlatılmaz.
        XCTAssertFalse(UpdateSchedule.shouldAnnounce(latest: newer, current: current, skipped: nil, postponedUntil: now.addingTimeInterval(3600), now: now))
        XCTAssertTrue(UpdateSchedule.shouldAnnounce(latest: newer, current: current, skipped: nil, postponedUntil: now.addingTimeInterval(-1), now: now))
        // Saat geri alınmışsa akıl dışı uzak bir erteleme yok sayılır.
        XCTAssertTrue(UpdateSchedule.shouldAnnounce(latest: newer, current: current, skipped: nil, postponedUntil: now.addingTimeInterval(86_400 * 30), now: now))
    }
}

final class ZipArchiveTests: XCTestCase {
    var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("tektik-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: work)
    }

    @discardableResult
    func run(_ tool: String, _ arguments: [String], in directory: URL? = nil) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Sahte bir paket klasörü kurar ve `ditto` ile (yayın betiğinin kullandığı biçimde) sıkıştırır.
    func makeBundleZip(extra: ((URL) throws -> Void)? = nil) throws -> Data {
        let app = work.appendingPathComponent("src/TekTik.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Resources/Boş"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho merhaba\n".utf8).write(to: macOS.appendingPathComponent("TekTik"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: macOS.appendingPathComponent("TekTik").path)
        try Data(String(repeating: "sıkışan metin ", count: 5_000).utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data().write(to: app.appendingPathComponent("Contents/Resources/boş.txt"))
        var noise = Data(count: 70_000)
        noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        try noise.write(to: app.appendingPathComponent("Contents/Resources/AppIcon.icns"))
        try extra?(app)
        let zip = work.appendingPathComponent("paket-\(UUID().uuidString).zip")
        XCTAssertEqual(try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", "--noextattr", "--noqtn", "--noacl", app.path, zip.path]), 0)
        return try Data(contentsOf: zip)
    }

    func testReadsAndExtractsADittoArchive() throws {
        let archive = try ZipArchive(data: try makeBundleZip())
        XCTAssertNoThrow(try archive.validate(root: "TekTik.app"))
        XCTAssertThrowsError(try archive.validate(root: "Baska.app"))
        let out = work.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let app = try archive.extract(to: out, root: "TekTik.app")
        XCTAssertEqual(app.lastPathComponent, "TekTik.app")
        // Açılan ağaç, kaynağın birebir aynısı olmalı (içerik ve çalıştırma izni).
        XCTAssertEqual(try run("/usr/bin/diff", ["-r", work.appendingPathComponent("src/TekTik.app").path, app.path]), 0)
        let executable = app.appendingPathComponent("Contents/MacOS/TekTik").path
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable))
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/Info.plist").path))
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Resources/Boş").path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        // Var olan hedefin üzerine yazılmaz.
        XCTAssertThrowsError(try archive.extract(to: out, root: "TekTik.app"))
    }

    func testRejectsSymbolicLinks() throws {
        let data = try makeBundleZip { app in
            try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("Contents/kacak").path,
                                                       withDestinationPath: "/etc")
        }
        XCTAssertThrowsError(try ZipArchive(data: data)) { error in
            XCTAssertEqual(error as? ZipArchive.Failure, .unsafeEntry("TekTik.app/Contents/kacak"))
        }
    }

    /// Arşivdeki bir adı (dizinde ve istenirse yerel başlıkta) aynı uzunlukta başka bir adla değiştirir.
    func patch(_ data: Data, from: String, to: String, onlyDirectory: Bool = false) -> Data {
        precondition(from.utf8.count == to.utf8.count)
        var bytes = [UInt8](data)
        let needle = [UInt8](from.utf8), replacement = [UInt8](to.utf8)
        var hits: [Int] = []
        var index = 0
        while index + needle.count <= bytes.count {
            if bytes[index] == needle[0], Array(bytes[index..<index + needle.count]) == needle {
                hits.append(index)
                index += needle.count
            } else {
                index += 1
            }
        }
        precondition(!hits.isEmpty)
        for hit in onlyDirectory ? [hits.last!] : hits { bytes.replaceSubrange(hit..<hit + needle.count, with: replacement) }
        return Data(bytes)
    }

    func testRejectsPathsThatEscapeTheBundle() throws {
        let original = try makeBundleZip()
        let cases = [
            ("TekTik.app/Contents/Info.plist", "TekTik.app/Contents/../a.plist"),
            ("TekTik.app/Contents/Info.plist", "/ekTik.app/Contents/Info.plist"),
            ("TekTik.app/Contents/Info.plist", "TekTik.app/Contents\\Info.plist"),
            ("TekTik.app/Contents/Info.plist", "TekTik.app//ontents/Info.plist"),
            ("TekTik.app/Contents/Info.plist", "Baska1.app/Contents/Info.plist"),
            ("TekTik.app/Contents/Info.plist", "TekTik.app/Contents/./fo.plist"),
        ]
        for (from, to) in cases {
            let archive = try ZipArchive(data: patch(original, from: from, to: to))
            XCTAssertThrowsError(try archive.validate(root: "TekTik.app"), to)
            let out = work.appendingPathComponent("esc-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            XCTAssertThrowsError(try archive.extract(to: out, root: "TekTik.app"), to)
        }
    }

    func testRejectsCollidingNamesAndInconsistentHeaders() throws {
        let original = try makeBundleZip { app in
            try Data("a".utf8).write(to: app.appendingPathComponent("Contents/aaaa.txt"))
            try Data("b".utf8).write(to: app.appendingPathComponent("Contents/bbbb.txt"))
        }
        XCTAssertNoThrow(try ZipArchive(data: original).validate(root: "TekTik.app"))
        // Büyük/küçük harf farkıyla aynı dosyaya düşen iki kayıt.
        let caseClash = patch(original, from: "Contents/bbbb.txt", to: "Contents/AAAA.txt")
        XCTAssertThrowsError(try ZipArchive(data: caseClash).validate(root: "TekTik.app"))
        // Bir dosya, başka bir kaydın üst klasörü olamaz.
        let nested = patch(original, from: "Contents/MacOS/TekTik", to: "Contents/aaaa.txt/xyz")
        XCTAssertThrowsError(try ZipArchive(data: nested).validate(root: "TekTik.app"))
        // Dizindeki ad ile yerel başlıktaki ad farklıysa içerik okunmaz.
        let split = patch(original, from: "TekTik.app/Contents/Info.plist", to: "TekTik.app/Contents/Onfo.plist", onlyDirectory: true)
        let archive = try ZipArchive(data: split)
        XCTAssertNoThrow(try archive.validate(root: "TekTik.app"))
        let out = work.appendingPathComponent("split")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        XCTAssertThrowsError(try archive.extract(to: out, root: "TekTik.app"))
    }

    func testRejectsGarbageAndTruncatedInput() throws {
        XCTAssertThrowsError(try ZipArchive(data: Data()))
        XCTAssertThrowsError(try ZipArchive(data: Data("PK ama zip değil, yeterince uzun bir metin olsun diye yazıldı.".utf8)))
        let original = try makeBundleZip()
        XCTAssertThrowsError(try ZipArchive(data: original.prefix(original.count - 7)))
        XCTAssertThrowsError(try ZipArchive(data: original.prefix(original.count / 2)))
        // Dilim olarak verilen (başlangıç dizini 0 olmayan) veri de doğru okunur.
        let padded = Data([0, 0, 0]) + original
        XCTAssertNoThrow(try ZipArchive(data: padded.dropFirst(3)).validate(root: "TekTik.app"))
        // Bozulmuş sıkıştırılmış içerik açılırken yakalanır (boyut tutmaz ya da akış bozuk).
        var broken = [UInt8](original)
        let archive = try ZipArchive(data: original)
        let plist = try XCTUnwrap(archive.entries.first { $0.name.hasSuffix("Info.plist") })
        XCTAssertEqual(plist.method, 8)
        let start = plist.localHeaderOffset + 30 + plist.name.utf8.count
        for offset in 0..<min(40, plist.compressedSize) { broken[start + 4 + offset] = 0xFF }
        let damaged = try ZipArchive(data: Data(broken))
        let damagedEntry = try XCTUnwrap(damaged.entries.first { $0.name.hasSuffix("Info.plist") })
        if let contents = try? damaged.contentsOf(damagedEntry) {
            XCTAssertNotEqual(contents, try archive.contentsOf(plist))
        }
    }

    func testSafeComponents() {
        XCTAssertEqual(ZipArchive.safeComponents("a/b/c"), ["a", "b", "c"])
        XCTAssertEqual(ZipArchive.safeComponents("a/b/"), ["a", "b"])
        for bad in ["", "/", "/a", "a//b", "a/../b", "..", "a/.", "a\\b", "a/\u{07}b", "a/b//"] {
            XCTAssertNil(ZipArchive.safeComponents(bad), bad)
        }
    }

    // MARK: Elle kurulan arşivler (adları bayt bayt denetlemek için)

    /// Sıkıştırmasız, tek parçalı bir zip kurar. Adlar ham bayt olarak verilir.
    func storedZip(_ items: [(name: [UInt8], body: [UInt8], mode: Int)]) -> Data {
        func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }
        func le32(_ value: Int) -> [UInt8] { le16(value & 0xFFFF) + le16((value >> 16) & 0xFFFF) }
        var out: [UInt8] = []
        var directory: [UInt8] = []
        for item in items {
            let offset = out.count
            out += le32(0x0403_4b50) + le16(20) + le16(0x0800) + le16(0) + le16(0) + le16(0) + le32(0)
            out += le32(item.body.count) + le32(item.body.count) + le16(item.name.count) + le16(0)
            out += item.name + item.body
            directory += le32(0x0201_4b50) + le16((3 << 8) | 20) + le16(20) + le16(0x0800) + le16(0) + le16(0) + le16(0) + le32(0)
            directory += le32(item.body.count) + le32(item.body.count) + le16(item.name.count) + le16(0) + le16(0)
            directory += le16(0) + le16(0) + le32(item.mode << 16) + le32(offset)
            directory += item.name
        }
        let start = out.count
        out += directory
        out += le32(0x0605_4b50) + le16(0) + le16(0) + le16(items.count) + le16(items.count) + le32(directory.count) + le32(start) + le16(0)
        return Data(out)
    }

    func file(_ name: String, _ body: String = "x", mode: Int = 0o100644) -> (name: [UInt8], body: [UInt8], mode: Int) {
        (Array(name.utf8), Array(body.utf8), mode)
    }

    func folder(_ name: String) -> (name: [UInt8], body: [UInt8], mode: Int) {
        (Array(name.utf8), [], 0o040755)
    }

    /// Bir klasördeki adları ham baytlarıyla okur (Foundation adları yeniden biçimlendirebilir).
    func rawNames(in directory: URL) -> [[UInt8]] {
        guard let handle = opendir(directory.path) else { return [] }
        defer { closedir(handle) }
        var names: [[UInt8]] = []
        while let entry = readdir(handle) {
            let length = Int(entry.pointee.d_namlen)
            let name: [UInt8] = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: UInt8.self, capacity: length) { Array(UnsafeBufferPointer(start: $0, count: length)) }
            }
            if name != Array(".".utf8), name != Array("..".utf8) { names.append(name) }
        }
        return names.sorted { $0.lexicographicallyPrecedes($1) }
    }

    func testHandBuiltArchiveRoundTrips() throws {
        let zip = storedZip([folder("TekTik.app/"), folder("TekTik.app/Contents/"),
                             file("TekTik.app/Contents/Info.plist", "bilgi"),
                             file("TekTik.app/Contents/MacOS/TekTik", "#!/bin/sh\n", mode: 0o100755)])
        let out = work.appendingPathComponent("elle")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let app = try ZipArchive(data: zip).extract(to: out, root: "TekTik.app")
        XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("Contents/Info.plist"), encoding: .utf8), "bilgi")
        let attributes = try FileManager.default.attributesOfItem(atPath: app.appendingPathComponent("Contents/MacOS/TekTik").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        let plain = try FileManager.default.attributesOfItem(atPath: app.appendingPathComponent("Contents/Info.plist").path)
        XCTAssertEqual((plain[.posixPermissions] as? NSNumber)?.intValue, 0o644)
    }

    /// "/" işareti, ardından gelen birleştirici işaretle (ya da önündeki "önek" karakteriyle) tek yazı
    /// birimine kaynaşır. Ayrıştırma yazı birimiyle yapılsaydı ".." bileşenleri süzgeçten kaçardı.
    func testRejectsSeparatorsFusedIntoGraphemeClusters() throws {
        let hostile = [
            "TekTik.app/../\u{301}kotu",
            "TekTik.app/a\u{600}/../../\u{301}\u{600}/../kotu",
            "TekTik.app/a\u{600}/../..\u{2F}\u{301}\u{600}/../../\u{301}\u{600}/../Library/LaunchAgents/kotu.plist",
            "TekTik.app/../\u{301}klasor/",
            "TekTik.app/..\u{301}/../x",
            "\u{301}/../TekTik.app/x",
        ]
        for (index, name) in hostile.enumerated() {
            XCTAssertNil(ZipArchive.safeComponents(name), name.debugDescription)
            let entry = name.hasSuffix("/") ? folder(name) : file(name)
            let zip = storedZip([file("TekTik.app/Contents/Info.plist"), entry])
            // Açma klasörü iç içe: kaçan bir kayıt üst klasörlerde iz bırakırdı.
            let sandbox = work.appendingPathComponent("kum-\(index)")
            let out = sandbox.appendingPathComponent("a/b/c/yeni")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let archive = try ZipArchive(data: zip)
            XCTAssertThrowsError(try archive.validate(root: "TekTik.app"), name.debugDescription)
            XCTAssertThrowsError(try archive.extract(to: out, root: "TekTik.app"), name.debugDescription)
            XCTAssertEqual(rawNames(in: out), [], "hiçbir şey açılmamalı: \(name.debugDescription)")
            XCTAssertEqual(rawNames(in: sandbox.appendingPathComponent("a/b/c")), [Array("yeni".utf8)])
            XCTAssertEqual(rawNames(in: sandbox.appendingPathComponent("a/b")), [Array("c".utf8)])
            XCTAssertEqual(rawNames(in: sandbox.appendingPathComponent("a")), [Array("b".utf8)])
            XCTAssertEqual(rawNames(in: sandbox), [Array("a".utf8)])
        }
    }

    /// Birleştirici işaretle BAŞLAYAN ya da "önek" karakteriyle BİTEN adlar zararsızdır (tek bir bileşendir);
    /// kabul edilirlerse paketin içinde, tam o adla oluşmalıdırlar.
    func testOddButHarmlessNamesStayInsideTheBundle() throws {
        let zip = storedZip([file("TekTik.app/Contents/Info.plist"), folder("TekTik.app/x\u{600}/"),
                             file("TekTik.app/\u{301}y")])
        let out = work.appendingPathComponent("tuhaf")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let app = try ZipArchive(data: zip).extract(to: out, root: "TekTik.app")
        XCTAssertEqual(rawNames(in: out), [Array("TekTik.app".utf8)])
        XCTAssertEqual(Set(rawNames(in: app)), [Array("Contents".utf8), Array("x\u{600}".utf8), Array("\u{301}y".utf8)])
    }

    /// Adlar diske arşivdeki bayt dizilimiyle geçmeli: imza mührü dosya adını bayt bayt kaydeder; açarken
    /// Unicode biçimi değişirse (ör. "ü" → "u" + iki nokta) mühür bozulur.
    func testPreservesTheExactBytesOfNonASCIINames() throws {
        let composed: [UInt8] = Array("TekTik.app/Contents/Resources/T".utf8) + [0xC3, 0xBC] + Array("rk".utf8) + [0xC3, 0xA7] + Array("e.txt".utf8)
        let decomposed: [UInt8] = Array("TekTik.app/Contents/Resources/Go".utf8) + [0xCC, 0x88] + Array("z.txt".utf8)
        let zip = storedZip([file("TekTik.app/Contents/Info.plist"), (composed, [1], 0o100644), (decomposed, [2], 0o100644)])
        let out = work.appendingPathComponent("bayt")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let app = try ZipArchive(data: zip).extract(to: out, root: "TekTik.app")
        let names = rawNames(in: app.appendingPathComponent("Contents/Resources"))
        XCTAssertEqual(Set(names), [Array("T".utf8) + [0xC3, 0xBC] + Array("rk".utf8) + [0xC3, 0xA7] + Array("e.txt".utf8),
                                    Array("Go".utf8) + [0xCC, 0x88] + Array("z.txt".utf8)])
    }

    func testRejectsFoldersThatDifferOnlyInSpelling() throws {
        // Aynı klasör iki ayrı yazımla: büyük/küçük harfe duyarsız dosya sisteminde tek klasöre karışırdı.
        let mixed = storedZip([file("TekTik.app/Contents/a"), file("TekTik.app/contents/b")])
        XCTAssertThrowsError(try ZipArchive(data: mixed).validate(root: "TekTik.app"))
        let forms = storedZip([(Array("TekTik.app/".utf8) + [0xC3, 0xBC] + Array("/a".utf8), [1], 0o100644),
                               (Array("TekTik.app/u".utf8) + [0xCC, 0x88] + Array("/b".utf8), [2], 0o100644)])
        XCTAssertThrowsError(try ZipArchive(data: forms).validate(root: "TekTik.app"))
        // Aynı dosya, iki Unicode biçimiyle.
        let same = storedZip([(Array("TekTik.app/".utf8) + [0xC3, 0xBC], [1], 0o100644),
                              (Array("TekTik.app/u".utf8) + [0xCC, 0x88], [2], 0o100644)])
        XCTAssertThrowsError(try ZipArchive(data: same).validate(root: "TekTik.app"))
        // Bir dosya, başka bir kaydın üst klasörü olamaz (yazımı farklı olsa bile).
        let nested = storedZip([file("TekTik.app/Veri"), file("TekTik.app/veri/b")])
        XCTAssertThrowsError(try ZipArchive(data: nested).validate(root: "TekTik.app"))
    }

    func testRejectsDeepLongAndSpecialNames() throws {
        // Sınırsız derinlik: küçük bir arşivle çok sayıda klasör ve silinemeyecek uzunlukta yollar.
        let deep = "TekTik.app/" + Array(repeating: "d", count: ZipArchive.maxDepth).joined(separator: "/")
        XCTAssertThrowsError(try ZipArchive(data: storedZip([file(deep)])).validate(root: "TekTik.app"))
        let fits = "TekTik.app/" + Array(repeating: "d", count: ZipArchive.maxDepth - 1).joined(separator: "/")
        XCTAssertNoThrow(try ZipArchive(data: storedZip([file(fits)])).validate(root: "TekTik.app"))
        let long = "TekTik.app/" + String(repeating: "a", count: 200) + "/" + String(repeating: "b", count: 200)
        XCTAssertThrowsError(try ZipArchive(data: storedZip([file(long)])).validate(root: "TekTik.app"))
        // ".." ile başlayan adlar (çekirdeğin özel yorumladığı "..namedfork" dahil).
        for name in ["TekTik.app/..namedfork/rsrc", "TekTik.app/Contents/..x", "TekTik.app/...", "TekTik.app/..namedfork/"] {
            XCTAssertThrowsError(try ZipArchive(data: storedZip([file(name)])).validate(root: "TekTik.app"), name)
        }
        // Tek nokta ile başlayan olağan adlar serbest.
        XCTAssertNoThrow(try ZipArchive(data: storedZip([file("TekTik.app/.gizli")])).validate(root: "TekTik.app"))
    }

    /// Dosya sisteminin "aynı ad" saydığı ama ön süzgecin ayırt edemediği yazımlar (ß = ss, ſ = s …): iki
    /// klasör ya ayrı ayrı oluşur ya da açma durur; hiçbir durumda tek klasöre KARIŞMAZ.
    func testFoldingTheFilesystemKnowsButWeDoNotNeverMerges() throws {
        let pairs: [(String, String)] = [("straße", "strasse"), ("ſ", "s"), ("ς", "σ"), ("ǆ", "ǅ"), ("İ", "i\u{307}")]
        for (index, pair) in pairs.enumerated() {
            let zip = storedZip([file("TekTik.app/\(pair.0)/a", "1"), file("TekTik.app/\(pair.1)/b", "2")])
            let out = work.appendingPathComponent("katlama-\(index)")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            do {
                let app = try ZipArchive(data: zip).extract(to: out, root: "TekTik.app")
                let names = rawNames(in: app)
                XCTAssertEqual(names.count, 2, "\(pair): iki ayrı klasör bekleniyordu")
                for name in names {
                    XCTAssertEqual(rawNames(in: app.appendingPathComponent(String(decoding: name, as: UTF8.self))).count, 1, "\(pair)")
                }
            } catch {
                XCTAssertEqual(rawNames(in: out).count, 0, "\(pair): başarısız açma kalıntı bırakmamalı")
            }
        }
    }

    func testFailedExtractionLeavesNothingBehind() throws {
        // Çok fazla klasör: açma yarıda durur ve o ana dek yazdıklarını siler.
        var items = [file("TekTik.app/Contents/Info.plist", "bilgi")]
        for index in 0...ZipArchive.maxDirectories { items.append(folder("TekTik.app/k\(index)/")) }
        let out = work.appendingPathComponent("yarim")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        XCTAssertThrowsError(try ZipArchive(data: storedZip(items)).extract(to: out, root: "TekTik.app"))
        XCTAssertEqual(rawNames(in: out).count, 0)

        // Hedef zaten varsa DOKUNULMAZ (bizim oluşturmadığımız bir şeyi silmeyiz).
        let existing = out.appendingPathComponent("TekTik.app")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("dokunma".utf8).write(to: existing.appendingPathComponent("not"))
        XCTAssertThrowsError(try ZipArchive(data: storedZip([file("TekTik.app/a")])).extract(to: out, root: "TekTik.app"))
        XCTAssertEqual(try String(contentsOf: existing.appendingPathComponent("not"), encoding: .utf8), "dokunma")
    }

    func testPermissionsDoNotDependOnUmask() throws {
        let zip = storedZip([file("TekTik.app/Contents/Info.plist", "bilgi"),
                             file("TekTik.app/Contents/MacOS/TekTik", "x", mode: 0o100755)])
        let out = work.appendingPathComponent("umask")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let previous = umask(0o077)
        defer { umask(previous) }
        let app = try ZipArchive(data: zip).extract(to: out, root: "TekTik.app")
        func mode(_ url: URL) throws -> Int {
            ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }
        XCTAssertEqual(try mode(app), 0o755)
        XCTAssertEqual(try mode(app.appendingPathComponent("Contents")), 0o755)
        XCTAssertEqual(try mode(app.appendingPathComponent("Contents/MacOS")), 0o755)
        XCTAssertEqual(try mode(app.appendingPathComponent("Contents/MacOS/TekTik")), 0o755)
        XCTAssertEqual(try mode(app.appendingPathComponent("Contents/Info.plist")), 0o644)
    }

    func testRejectsInvalidUTF8AndControlBytes() throws {
        for bad: [UInt8] in [[0xFF, 0xFE], [0x61, 0x00, 0x62], [0x61, 0x0A], [0x61, 0x5C, 0x62], [0xC3], [0xED, 0xA0, 0x80]] {
            let zip = storedZip([file("TekTik.app/Contents/Info.plist"), (Array("TekTik.app/".utf8) + bad, [1], 0o100644)])
            XCTAssertThrowsError(try ZipArchive(data: zip).validate(root: "TekTik.app"), "\(bad)")
        }
    }
}

final class BundleContentsTests: XCTestCase {
    func bytes(_ paths: [String]) -> [[UInt8]] { paths.map { Array($0.utf8) } }

    let sealed: Set<[UInt8]> = [Array("Contents/Resources/AppIcon.icns".utf8), Array("Contents/Resources/tr.lproj/Metin.strings".utf8)]
    let files = ["Contents/Info.plist", "Contents/MacOS/TekTik", "Contents/_CodeSignature/CodeResources",
                 "Contents/Resources/AppIcon.icns", "Contents/Resources/tr.lproj/Metin.strings"]
    let directories = ["Contents", "Contents/MacOS", "Contents/_CodeSignature", "Contents/Resources", "Contents/Resources/tr.lproj"]

    func unexpected(files extraFiles: [String] = [], directories extraDirectories: [String] = [], others: [String] = []) -> String? {
        let listing = BundleContents.Listing(files: bytes(files + extraFiles), directories: bytes(directories + extraDirectories),
                                             others: bytes(others))
        return BundleContents.firstUnexpected(in: listing, sealed: sealed, executable: "TekTik")
    }

    func testAcceptsExactlyTheSealedBundle() {
        XCTAssertNil(unexpected())
    }

    /// İmza kurallarının kapsam dışı bıraktığı adlar (ve boş klasörler) imzayı bozmadan eklenebilir;
    /// burada hepsi reddedilmelidir.
    func testRejectsEverythingTheSealDoesNotName() {
        for extra in [".DS_Store", "Contents/.DS_Store", "Contents/MacOS/.DS_Store", "Contents/Resources/.DS_Store",
                      "Contents/Frameworks/.DS_Store", "Contents/Resources/a/b/c/.DS_Store", "Contents/PkgInfo",
                      "Contents/Resources/en.lproj/locversion.plist", "Contents/MacOS/tektik", "Contents/MacOS/TekTik2",
                      "Contents/Resources/appicon.icns", "Contents/info.plist"] {
            XCTAssertEqual(unexpected(files: [extra]), extra)
        }
        for extra in ["Contents/Resources/bos", "Contents/MacOS/bos", "Contents/Helpers", "Bos"] {
            XCTAssertEqual(unexpected(directories: [extra]), extra)
        }
        XCTAssertEqual(unexpected(others: ["Contents/Resources/bag"]), "Contents/Resources/bag")
    }

    func testReadsSealedNamesFromCodeResources() throws {
        let plist: [String: Any] = ["files": [:], "files2": ["Resources/AppIcon.icns": ["hash2": Data([1])], "Resources/a/b.txt": ["hash2": Data([2])]], "rules2": [:]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        XCTAssertEqual(BundleContents.sealedPaths(codeResources: data),
                       [Array("Contents/Resources/AppIcon.icns".utf8), Array("Contents/Resources/a/b.txt".utf8)])
        XCTAssertNil(BundleContents.sealedPaths(codeResources: Data("bozuk".utf8)))
        XCTAssertNil(BundleContents.sealedPaths(codeResources: try PropertyListSerialization.data(fromPropertyList: ["files": [:]], format: .xml, options: 0)))
    }

    func testListsATreeWithoutFollowingLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tektik-liste-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Contents/Bos"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("Contents/MacOS/TekTik"))
        try Data("y".utf8).write(to: root.appendingPathComponent(".DS_Store"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("Contents/bag").path, withDestinationPath: "/etc")
        let listing = try XCTUnwrap(BundleContents.list(root))
        XCTAssertEqual(Set(listing.files), Set(bytes([".DS_Store", "Contents/MacOS/TekTik"])))
        XCTAssertEqual(Set(listing.directories), Set(bytes(["Contents", "Contents/MacOS", "Contents/Bos"])))
        XCTAssertEqual(listing.others, bytes(["Contents/bag"]))
        XCTAssertNil(BundleContents.list(root.appendingPathComponent("yok")))
        XCTAssertNil(BundleContents.list(root, limit: 2))
    }
}

/// Bu testler yalnızca bayt dizileri kurar ve başlıklarını denetler; hiçbir dosya ÇALIŞTIRILMAZ.
final class MachOLayoutTests: XCTestCase {
    let arm64: UInt32 = 0x0100_000C, x86: UInt32 = 0x0100_0007

    func be(_ value: UInt32) -> [UInt8] { [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)] }
    func le(_ value: UInt32) -> [UInt8] { be(value).reversed() }

    /// `size` baytlık sahte bir dilim: 64 bit Mach-O başlığı + dolgu.
    func slice(_ cpu: UInt32, size: Int, subtype: UInt32 = 0, magic: UInt32 = 0xFEED_FACF) -> [UInt8] {
        var bytes = le(magic) + le(cpu) + le(subtype)
        bytes += [UInt8](repeating: 0xAA, count: size - bytes.count)
        return bytes
    }

    /// Verilen dilimleri verilen konumlara yerleştirerek evrensel bir dosya kurar.
    func fat(_ slices: [(cpu: UInt32, offset: Int, body: [UInt8])], align: UInt32 = 14, magic: UInt32 = 0xCAFE_BABE,
             count: UInt32? = nil, trailing: Int = 0, subtype: UInt32 = 0) -> Data {
        var out = be(magic) + be(count ?? UInt32(slices.count))
        for item in slices {
            out += be(item.cpu) + be(subtype) + be(UInt32(item.offset)) + be(UInt32(item.body.count)) + be(align)
        }
        for item in slices {
            if out.count < item.offset { out += [UInt8](repeating: 0, count: item.offset - out.count) }
            out.replaceSubrange(item.offset..<min(out.count, item.offset + item.body.count), with: [])
            out += item.body
        }
        out += [UInt8](repeating: 0, count: trailing)
        return Data(out)
    }

    func testAcceptsTheLayoutsTheToolchainProduces() {
        XCTAssertEqual(MachOLayout.architectures(of: Data(slice(arm64, size: 8192))), [.arm64])
        XCTAssertEqual(MachOLayout.architectures(of: Data(slice(x86, size: 8192))), [.x86_64])
        // Gerçek pakettekiyle aynı düzen: x86_64 16384'te, arm64 ondan sonraki ilk 16 KB sınırında.
        let first = slice(x86, size: 20_000), second = slice(arm64, size: 30_000)
        let universal = fat([(x86, 0x4000, first), (arm64, 0xC000, second)])
        XCTAssertEqual(MachOLayout.architectures(of: universal), [.x86_64, .arm64])
        XCTAssertEqual(MachOLayout.architectures(of: fat([(arm64, 0x4000, second)])), [.arm64])
        // Dilim bir veri dilimi olarak (başka bir Data'nın parçası) verildiğinde de çalışır.
        let padded = Data([1, 2, 3]) + universal
        XCTAssertEqual(MachOLayout.architectures(of: padded[3...]), [.x86_64, .arm64])
    }

    /// İmza doğrulamasından geçebilen ama açılmayan (ve macOS çekirdeğini çökertebilen) yeniden dizilimler.
    func testRejectsRearrangedUniversalFiles() {
        let a = slice(x86, size: 20_000), b = slice(arm64, size: 30_000)
        // Dilim sayfa sınırına oturmuyor (başlığın hemen ardında).
        XCTAssertNil(MachOLayout.architectures(of: fat([(arm64, 48, b), (x86, 0x8000, a)])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0xC000 + 48, b)])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x1000, a), (arm64, 0x8000, b)])))   // 4 KB sınırı yetmez
        // Aynı işlemci için ikinci (doğrulanmayan) dilim.
        XCTAssertNil(MachOLayout.architectures(of: fat([(arm64, 0x4000, b), (x86, 0xC000, a), (arm64, 0x14000, b)])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(arm64, 0x4000, b), (arm64, 0xC000, b)])))
        // Dilimler arasında hizalamadan fazla boşluk, örtüşen dilimler, sondaki fazlalık.
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0x10000, b)])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x8000, a), (arm64, 0x10000, b)])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0x4000, b)])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0xC000, b)], trailing: 1)))
        // Dizin dosyadan büyük bir dilim bildiriyor.
        var lying = fat([(x86, 0x4000, a), (arm64, 0xC000, b)])
        lying.removeLast(100)
        XCTAssertNil(MachOLayout.architectures(of: lying))
    }

    func testRejectsUnknownOrInconsistentHeaders() {
        let a = slice(x86, size: 20_000), b = slice(arm64, size: 30_000)
        XCTAssertNil(MachOLayout.architectures(of: Data()))
        XCTAssertNil(MachOLayout.architectures(of: Data("#!/bin/sh\necho merhaba, bu bir betik dosyasıdır\n".utf8)))
        XCTAssertNil(MachOLayout.architectures(of: Data(slice(arm64, size: 8192, magic: 0xFEED_FACE))))   // 32 bit
        XCTAssertNil(MachOLayout.architectures(of: Data(slice(0x0100_0012, size: 8192))))                 // başka işlemci
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0xC000, b)], magic: 0xCAFE_BABF)))   // 64 bit dizin
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0xC000, b)], count: 0)))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0xC000, b)], count: 3)))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0xC000, b)], count: 0xFFFF_FFFF)))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0xC000, b)], align: 31)))
        XCTAssertNil(MachOLayout.architectures(of: fat([(x86, 0x4000, a), (arm64, 0xC000, b)], align: 2)))
        // Dizin "arm64" diyor ama dilimin kendi başlığı başka işlemci (ya da Mach-O değil).
        XCTAssertNil(MachOLayout.architectures(of: fat([(arm64, 0x4000, a)])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(arm64, 0x4000, [UInt8](repeating: 0, count: 20_000))])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(arm64, 0x4000, slice(arm64, size: 100))])))
        XCTAssertNil(MachOLayout.architectures(of: fat([(arm64, 0x4000, slice(arm64, size: 20_000, subtype: 2))])))
        // Yalnızca başlık: dilim yok.
        XCTAssertNil(MachOLayout.architectures(of: Data(be(0xCAFE_BABE) + be(1) + [UInt8](repeating: 0, count: 40))))
    }
}
