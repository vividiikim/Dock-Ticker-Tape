
import AppKit
import UniformTypeIdentifiers
import WebKit
import UserNotifications
import ServiceManagement

// MARK: - 동시 실행 방지
// 네이티브/WebView/구 v1.0 중 하나만 실행되게 한다. 새 앱이 켜지면
// 먼저 켜져 있던 다른 버전을 종료시킨다 (설정 파일 공유 충돌 방지).
// - bundle id로 감지한다. 같은 버전의 중복 실행도 포함한다.
// - 자기보다 먼저 실행된 앱만 종료시킨다. 로그인 시 두 버전이 동시에
//   켜지는 경우 서로를 죽여 둘 다 꺼지는 일을 막고, 나중에 켜진 쪽이 남는다.
// - 먼저 정중히 종료를 요청하고(terminate), 1.5초 뒤에도 살아 있으면
//   강제 종료한다(forceTerminate).
enum SingleInstanceGuard {
    private static let bundleIDs: Set<String> = [
        "local.docktickertape.native",       // Dock TickerTape (Native)
        "local.docktickertape.webview",      // Dock TickerTape (WebView)
        "local.docktickertape.beta",         // 구 v1.0
        "local.docktickertape.native.test",  // 구 네이티브 테스트 버전
    ]

    static func terminateOtherInstances() {
        let current = NSRunningApplication.current
        let others = NSWorkspace.shared.runningApplications.filter { app in
            guard app.processIdentifier != current.processIdentifier,
                  let id = app.bundleIdentifier,
                  bundleIDs.contains(id) else { return false }
            // 나중에 켜진 쪽이 남는다 (동시 실행 시 서로 죽이는 것 방지)
            if let mine = current.launchDate, let theirs = app.launchDate {
                return theirs < mine
            }
            return true
        }
        guard !others.isEmpty else { return }
        for app in others { app.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            for app in others where !app.isTerminated {
                app.forceTerminate()
            }
        }
    }
}

// MARK: - 설정 폴더
// 설정은 ~/Library/Application Support/TickerTape 에 저장한다.
// 구버전 폴더(TickerTapeBeta)에 설정이 있으면 처음 실행할 때 한 번만 옮겨 온다.
// - 옮길 때 새 폴더에 같은 파일이 이미 있으면
//   symbols.json.pre-migration-<시각> 으로 백업한 뒤 덮어쓴다 (현재 쓰던 설정이 우선)
// - 구버전 폴더는 지우지 않는다 (확인 후 직접 삭제 가능)
// - 마이그레이션 완료 표식(.migrated-from-tickertapebeta)이 있으면 다시 옮기지 않으므로
//   이후 새 폴더에서 바꾼 설정이 구버전 파일로 되돌아가지 않는다
enum TickerTapeSupportDir {
    static let url: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("TickerTape", isDirectory: true)
        let oldDir = base.appendingPathComponent("TickerTapeBeta", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let marker = dir.appendingPathComponent(".migrated-from-tickertapebeta")
        if !fm.fileExists(atPath: marker.path) {
            var ok = true
            for name in ["symbols.json", "symbols.json.bak"] {
                let src = oldDir.appendingPathComponent(name)
                let dst = dir.appendingPathComponent(name)
                guard fm.fileExists(atPath: src.path) else { continue }
                if fm.fileExists(atPath: dst.path) {
                    let stamp = Int(Date().timeIntervalSince1970)
                    let backup = dir.appendingPathComponent("\(name).pre-migration-\(stamp)")
                    try? fm.copyItem(at: dst, to: backup)
                    try? fm.removeItem(at: dst)
                }
                do {
                    try fm.copyItem(at: src, to: dst)
                } catch {
                    ok = false
                }
            }
            if ok {
                try? Data().write(to: marker)
            }
        }
        return dir
    }()
}

struct Symbol: Codable {
    var proName: String
    var title: String
    var logo: String? = nil    // 사용자 지정 로고 URL/파일 경로 (비우면 기본 로고)
    var source: String? = nil  // 종목별 데이터 소스: auto/binance/bybit/okx/upbit/yahoo
}
func safeInt(_ v: Double) -> Int {
    if !v.isFinite { return 0 }
    return Int(min(100000, max(-100000, v)))
}
// JS 렌더 전용 종목 표현. 키/출처 라벨/로고는 Swift 매핑으로 계산해 넣는다.
// 설정 파일의 Symbol과는 별개라 저장 형식은 바뀌지 않는다.
struct RenderSymbol: Encodable {
    var proName: String
    var title: String
    var logo: String?
    var key: String
    var srcLabel: String
}
struct Preset: Codable {
    var name: String
    var left: [Symbol]
    var row1: [Symbol]
    var row2: [Symbol]
    // 전체 설정(종목+옵션) 스냅샷 JSON. 프리셋 목록 자체는 빼고 저장해 재귀/중복을 막는다.
    // 구버전 프리셋(종목만)에는 없어서 nil -> 불러올 때 종목만 적용.
    var settings: String? = nil
}
struct Config: Codable {
    var left: [Symbol]
    var row1: [Symbol]
    var row2: [Symbol]
    var speedLeft: Double = 120
    var speedRow1: Double = 80
    var speedRow2: Double = 100
    var heightAdjust: Double = 0
    var brightness: Double = 1.0
    var bgOpacity: Double = 0  // 티커 배경 불투명도 0=완전 투명, 1=선택한 배경색 그대로
    var bgColor: String = "#000000"  // 티커 배경색 (투명도는 bgOpacity와 곱해짐)
    var offsetLeft: Double = 0
    var offsetRow1: Double = 6
    var offsetRow2: Double = 6
    var logoLeft: Bool = true
    var logoRow1: Bool = true
    var logoRow2: Bool = true
    var widthRow1: Double = 365
    var widthRow2: Double = 325
    var logoSizeLeft: Double = 30
    var logoSizeRow1: Double = 30
    var logoSizeRow2: Double = 30
    var fontSizeLeft: Double = 13
    var fontSizeRow1: Double = 13
    var fontSizeRow2: Double = 13
    var gapLeft: Double = 16
    var gapRow1: Double = 16
    var gapRow2: Double = 16
    var srcLeft: Bool = true
    var srcRow1: Bool = true
    var srcRow2: Bool = true
    // 출처 글씨 색깔 (연결 상태별). 기본값은 기존 고정 색상과 동일하다.
    var srcLiveColor: String = "#35d07f"       // 실시간
    var srcPollingColor: String = "#64b5f6"    // 폴링
    var srcWaitingColor: String = "#ffbe50c7"  // 대기 (기존 rgba(255,190,80,.78))
    var srcStaleColor: String = "#ff6b6b"      // 오래됨/실패
    var leftLayout: String = "top"  // top=윗줄 로고+이름+출처, big=로고 두 줄 높이
    var layoutMode: String = "mixed"  // mixed=기본 모드, big=큰 글씨 모드, rows=2줄 모드
    var tickerPosition: String = "bottom"  // bottom=아래(독), top=위(메뉴바 아래)
    var alertEnabled: Bool = true
    var alertDuration: Double = 30
    var badgeLeft: Bool = true
    var badgeRow1: Bool = true
    var badgeRow2: Bool = true
    var alertUpColor: String = "#ff3b30"
    var alertDownColor: String = "#0a84ff"
    var dataSource: String = "auto"
    var sectionFlash: Bool = false
    var badgeSize: Double = 12
    var notifyEnabled: Bool = false
    var menuFlashEnabled: Bool = false
    var borderGlowEnabled: Bool = false
    var sectionFlashSmooth: Bool = false  // 구역 배경/테두리 급등·급락 교대를 깜빡임 주기 경계(가장 어두운 지점)에서만 스무스하게
    var menuTicker: Bool = false
    var menuSymbols: String = ""
    var menuWidth: Double = 220
    var menuSpeed: Double = 40
    var menuFontSize: Double = 11
    var menuSpacing: Double = 3
    var menuStyle: String = "scroll"
    var menuFlipCount: Double = 2
    var menuY: Double = 0
    var language: String = "en"
    // 배지 방향별 위치 (급등/급락 따로). 구버전 구역별 공통 위치(badgeXLeft 등)는
    // 디코딩 마이그레이션용 레거시 키로만 읽고 저장하지 않는다 (방향별 값과 중복이라 제거).
    var badgeXLeftUp: Double = 0
    var badgeYLeftUp: Double = 0
    var badgeXLeftDown: Double = 0
    var badgeYLeftDown: Double = 0
    var badgeXRow1Up: Double = 0
    var badgeYRow1Up: Double = 0
    var badgeXRow1Down: Double = 0
    var badgeYRow1Down: Double = 0
    var badgeXRow2Up: Double = 0
    var badgeYRow2Up: Double = 0
    var badgeXRow2Down: Double = 0
    var badgeYRow2Down: Double = 0
    var badgePositionLinked: Bool = false  // 켜면 급등/급락 배지 위치를 구역별로 연동
    var flashUpColor: String = "#ff3b30"
    var flashDownColor: String = "#0a84ff"
    var badgeTextUp: String = "#000000"
    var badgeTextDown: String = "#ffffff"
    var badgeOpacity: Double = 0.92
    var alertSpeed: Double = 1.0  // 티커별 깜빡이는 속도
    var tickerFlashDuration: Double = 0  // 티커 깜빡임 유지 시간: 0=계속 유지, -1=끔, 그 외 5초 단위
    var badgeEnabled: Bool = true
    var badgeSpeed: Double = 1.0  // 배지 깜빡이는 속도
    var tickerUp: Double = 5     // 티커별 변동율 기준 +
    var tickerDown: Double = 5   // 티커별 변동율 기준 -
    var badgeUp: Double = 5      // 배지 변동율 기준 +
    var badgeDown: Double = 5    // 배지 변동율 기준 -
    var badgeIdleEnabled: Bool = false  // 급등/급락 배지가 없을 때 문구 배지 표시
    var badgeIdleText: String = ""      // 배지 없을 때 표시할 문구
    var badgeIdleColor: String = "#2a2e39"      // 문구 배지 배경색 (방향 색과 구분되는 중립색)
    var badgeIdleTextColor: String = "#ffffff"  // 문구 배지 글씨 색깔
    var badgeIdleBlinkEnabled: Bool = false  // 문구 배지 깜빡임 켜기/끄기
    var badgeIdleBlinkSpeed: Double = 1.0    // 문구 배지 깜빡이는 속도 (주기, 초)
    var refreshInterval: Double = 15  // 가격 갱신 주기(초) 5~300
    // 저사양 최적화 (설정창 항목, 실시간 적용). 기본값은 최적화 쪽이되
    // 배지 깜빡임 정지만 기본 체크 해제(배지가 깜빡임). 구버전 설정은
    // 디코딩 마이그레이션으로 한 번 강제 적용된다.
    var optFrameRateLeft: Int = 30          // 왼쪽 섹션 프레임률 (30/60fps)
    var optFrameRateRow1: Int = 30          // 오른쪽 위 섹션 프레임률 (30/60fps)
    var optFrameRateRow2: Int = 30          // 오른쪽 아래 섹션 프레임률 (30/60fps)
    var optNoTextShadow: Bool = true        // 글자 그림자(text-shadow) 제거
    var optNoBrightnessFilter: Bool = true  // 종목 밝기 필터(brightness) 제거
    var optSlowDomUpdate: Bool = true       // 가격 DOM 반영 초당 5회 -> 2회
    var optOpaqueBackground: Bool = true    // 배경 불투명 (투명 합성 비용 축소)
    var optStopBadgeBlink: Bool = false     // 배지 깜빡임 정지 (기본 체크 해제)
    var optFrameRateMenu: Int = 30          // 메뉴바 티커 프레임률 (30/60fps)
    var resourceOptVersion: Int = 3         // 최적화 마이그레이션 버전
    var alertCooldown: Double = 0     // 알림 쿨다운(초) 0=기준 돌파 시 1회만, 그 외 같은 종목 반복 알림 최소 간격
    var presets: [Preset] = []        // 종목 구성 프리셋

    mutating func sanitized() {
        func cl(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
            v.isFinite ? min(hi, max(lo, v)) : lo
        }
        speedLeft = cl(speedLeft, 10, 3600); speedRow1 = cl(speedRow1, 10, 3600); speedRow2 = cl(speedRow2, 10, 3600)
        heightAdjust = cl(heightAdjust, -200, 200); brightness = cl(brightness, 0.2, 2)
        bgOpacity = cl(bgOpacity, 0, 1)
        offsetLeft = cl(offsetLeft, -500, 500); offsetRow1 = cl(offsetRow1, -500, 500); offsetRow2 = cl(offsetRow2, -500, 500)
        widthRow1 = cl(widthRow1, 50, 2000); widthRow2 = cl(widthRow2, 50, 2000)
        logoSizeLeft = cl(logoSizeLeft, 8, 80); logoSizeRow1 = cl(logoSizeRow1, 8, 80); logoSizeRow2 = cl(logoSizeRow2, 8, 80)
        fontSizeLeft = cl(fontSizeLeft, 8, 40); fontSizeRow1 = cl(fontSizeRow1, 8, 40); fontSizeRow2 = cl(fontSizeRow2, 8, 40)
        gapLeft = cl(gapLeft, 0, 120); gapRow1 = cl(gapRow1, 0, 120); gapRow2 = cl(gapRow2, 0, 120)
        alertDuration = cl(alertDuration, 0, 86400); badgeSize = cl(badgeSize, 1, 100)
        menuWidth = cl(menuWidth, 80, 2000); menuSpeed = cl(menuSpeed, 1, 500)
        menuFontSize = cl(menuFontSize, 8, 40); menuSpacing = cl(menuSpacing, 0, 50)
        menuFlipCount = cl(menuFlipCount, 1, 4); menuY = cl(menuY, -100, 100)
        badgeXLeftUp = cl(badgeXLeftUp, -2000, 2000); badgeYLeftUp = cl(badgeYLeftUp, -2000, 2000)
        badgeXLeftDown = cl(badgeXLeftDown, -2000, 2000); badgeYLeftDown = cl(badgeYLeftDown, -2000, 2000)
        badgeXRow1Up = cl(badgeXRow1Up, -2000, 2000); badgeYRow1Up = cl(badgeYRow1Up, -2000, 2000)
        badgeXRow1Down = cl(badgeXRow1Down, -2000, 2000); badgeYRow1Down = cl(badgeYRow1Down, -2000, 2000)
        badgeXRow2Up = cl(badgeXRow2Up, -2000, 2000); badgeYRow2Up = cl(badgeYRow2Up, -2000, 2000)
        badgeXRow2Down = cl(badgeXRow2Down, -2000, 2000); badgeYRow2Down = cl(badgeYRow2Down, -2000, 2000)
        badgeOpacity = cl(badgeOpacity, 0.1, 1)
        alertSpeed = cl(alertSpeed, 0.2, 60); badgeSpeed = cl(badgeSpeed, 0.2, 60)
        badgeIdleBlinkSpeed = cl(badgeIdleBlinkSpeed, 0.2, 60)
        tickerFlashDuration = cl(tickerFlashDuration, -1, 86400)
        tickerUp = cl(tickerUp, 1, 30); tickerDown = cl(tickerDown, 1, 30)
        badgeUp = cl(badgeUp, 1, 30); badgeDown = cl(badgeDown, 1, 30)
        refreshInterval = cl(refreshInterval, 5, 300); alertCooldown = cl(alertCooldown, 0, 86400)
        // 프레임률은 선택 가능한 두 값만 허용한다 (그 외 값은 낮은 쪽으로 정리)
        optFrameRateLeft = optFrameRateLeft >= 60 ? 60 : 30
        optFrameRateRow1 = optFrameRateRow1 >= 60 ? 60 : 30
        optFrameRateRow2 = optFrameRateRow2 >= 60 ? 60 : 30
        optFrameRateMenu = optFrameRateMenu >= 60 ? 60 : 30
        // 레이아웃 모드는 선택 가능한 세 값만 허용한다
        if !["mixed", "big", "rows"].contains(layoutMode) { layoutMode = "mixed" }
        // 티커 위치는 선택 가능한 두 값만 허용한다 (그 외 값은 기존 위치인 아래로 정리)
        if !["bottom", "top"].contains(tickerPosition) { tickerPosition = "bottom" }
        // 문구 배지는 한 줄 표시라 줄바꿈은 공백으로 바꾸고 길이를 제한한다
        badgeIdleText = String(badgeIdleText
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .prefix(200))
        // 제거된 소스 마이그레이션: 기존 설정/프리셋에 제거된 소스가 지정돼 있어도
        // 자동(auto)으로 처리해 종목 종류에 맞는 소스(주식 등은 Yahoo)를 쓴다.
        let allowedSources: Set<String> = ["auto", "binance", "bybit", "okx", "upbit", "yahoo"]
        let globalSource = dataSource.lowercased()
        dataSource = allowedSources.contains(globalSource) ? globalSource : "auto"
        func cleanSymbols(_ symbols: [Symbol]) -> [Symbol] {
            symbols.map { symbol in
                var cleaned = symbol
                let own = (symbol.source ?? "").lowercased()
                cleaned.source = (allowedSources.contains(own) && own != "auto") ? own : nil
                return cleaned
            }
        }
        left = cleanSymbols(left)
        row1 = cleanSymbols(row1)
        row2 = cleanSymbols(row2)
        presets = presets.map { preset in
            var cleaned = preset
            cleaned.left = cleanSymbols(preset.left)
            cleaned.row1 = cleanSymbols(preset.row1)
            cleaned.row2 = cleanSymbols(preset.row2)
            return cleaned
        }
    }
    // offsetY/widthLeft/alertPercent/alertUp/alertDown/renderMode/badgeX/badgeY/badgeXLeft/badgeYLeft/badgeXRow1/badgeYRow1/badgeXRow2/badgeYRow2/menuLogo/badgePush/tickerFlashEnabled/alertColor는
    // 구버전 설정 마이그레이션용 레거시 키 (저장 시에는 기록되지 않음)
    enum CodingKeys: String, CodingKey { case left, row1, row2, speedLeft, speedRow1, speedRow2, heightAdjust, offsetY, brightness, bgOpacity, bgColor, offsetLeft, offsetRow1, offsetRow2, logoLeft, logoRow1, logoRow2, widthLeft, widthRow1, widthRow2, logoSizeLeft, logoSizeRow1, logoSizeRow2, fontSizeLeft, fontSizeRow1, fontSizeRow2, gapLeft, gapRow1, gapRow2, srcLeft, srcRow1, srcRow2, leftLayout, layoutMode, tickerPosition, alertEnabled, alertPercent, alertSpeed, alertColor, alertUp, alertDown, alertDuration, badgeLeft, badgeRow1, badgeRow2, alertUpColor, alertDownColor, renderMode, sectionFlash, badgeSize, badgeX, badgeY, notifyEnabled, menuFlashEnabled, borderGlowEnabled, sectionFlashSmooth, menuTicker, menuSymbols, menuLogo, menuWidth, menuSpeed, menuFontSize, menuSpacing, menuStyle, menuFlipCount, menuY, language, badgeXLeft, badgeYLeft, badgeXRow1, badgeYRow1, badgeXRow2, badgeYRow2, badgeXLeftUp, badgeYLeftUp, badgeXLeftDown, badgeYLeftDown, badgeXRow1Up, badgeYRow1Up, badgeXRow1Down, badgeYRow1Down, badgeXRow2Up, badgeYRow2Up, badgeXRow2Down, badgeYRow2Down, badgePositionLinked, badgeTextUp, badgeTextDown, badgeOpacity, badgePush, dataSource, flashUpColor, flashDownColor, tickerFlashEnabled, tickerFlashDuration, badgeEnabled, badgeSpeed, tickerUp, tickerDown, badgeUp, badgeDown, refreshInterval, alertCooldown, srcLiveColor, srcPollingColor, srcWaitingColor, srcStaleColor, badgeIdleEnabled, badgeIdleText, badgeIdleColor, badgeIdleTextColor, badgeIdleBlinkEnabled, badgeIdleBlinkSpeed, optFrameCap30, optFrameRateLeft, optFrameRateRow1, optFrameRateRow2, optNoTextShadow, optNoBrightnessFilter, optSlowDomUpdate, optOpaqueBackground, optStopBadgeBlink, optMenuFrameCap, optFrameRateMenu, resourceOptVersion, presets }
    init(left: [Symbol], row1: [Symbol], row2: [Symbol],
         speedLeft: Double = 120, speedRow1: Double = 80, speedRow2: Double = 100,
         heightAdjust: Double = 0, brightness: Double = 1.0,
         offsetLeft: Double = 0, offsetRow1: Double = 6, offsetRow2: Double = 6,
         logoLeft: Bool = true, logoRow1: Bool = true, logoRow2: Bool = true,
         widthRow1: Double = 365, widthRow2: Double = 325,
         alertEnabled: Bool = true,
         alertSpeed: Double = 1.0, alertDuration: Double = 30,
         badgeLeft: Bool = true, badgeRow1: Bool = true, badgeRow2: Bool = true,
         alertUpColor: String = "#ff3b30", alertDownColor: String = "#0a84ff",
         sectionFlash: Bool = false,
         badgeSize: Double = 12,
         notifyEnabled: Bool = false, menuFlashEnabled: Bool = false,
         borderGlowEnabled: Bool = false,
         badgeTextUp: String = "#000000", badgeTextDown: String = "#ffffff",
         badgeOpacity: Double = 0.92) {
        self.left = left; self.row1 = row1; self.row2 = row2
        self.speedLeft = speedLeft; self.speedRow1 = speedRow1; self.speedRow2 = speedRow2
        self.heightAdjust = heightAdjust; self.brightness = brightness
        self.offsetLeft = offsetLeft; self.offsetRow1 = offsetRow1; self.offsetRow2 = offsetRow2
        self.logoLeft = logoLeft; self.logoRow1 = logoRow1; self.logoRow2 = logoRow2
        self.widthRow1 = widthRow1; self.widthRow2 = widthRow2
        self.alertEnabled = alertEnabled
        self.alertSpeed = alertSpeed; self.alertDuration = alertDuration
        self.badgeLeft = badgeLeft; self.badgeRow1 = badgeRow1; self.badgeRow2 = badgeRow2
        self.alertUpColor = alertUpColor; self.alertDownColor = alertDownColor
        self.sectionFlash = sectionFlash; self.badgeSize = badgeSize
        self.notifyEnabled = notifyEnabled; self.menuFlashEnabled = menuFlashEnabled
        self.borderGlowEnabled = borderGlowEnabled
        self.badgeTextUp = badgeTextUp; self.badgeTextDown = badgeTextDown
        self.badgeOpacity = badgeOpacity
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(left, forKey: .left)
        try c.encode(row1, forKey: .row1)
        try c.encode(row2, forKey: .row2)
        try c.encode(speedLeft, forKey: .speedLeft)
        try c.encode(speedRow1, forKey: .speedRow1)
        try c.encode(speedRow2, forKey: .speedRow2)
        try c.encode(heightAdjust, forKey: .heightAdjust)
        try c.encode(brightness, forKey: .brightness)
        try c.encode(bgOpacity, forKey: .bgOpacity)
        try c.encode(bgColor, forKey: .bgColor)
        try c.encode(offsetLeft, forKey: .offsetLeft)
        try c.encode(offsetRow1, forKey: .offsetRow1)
        try c.encode(offsetRow2, forKey: .offsetRow2)
        try c.encode(logoLeft, forKey: .logoLeft)
        try c.encode(logoRow1, forKey: .logoRow1)
        try c.encode(logoRow2, forKey: .logoRow2)
        try c.encode(widthRow1, forKey: .widthRow1)
        try c.encode(widthRow2, forKey: .widthRow2)
        try c.encode(logoSizeLeft, forKey: .logoSizeLeft)
        try c.encode(logoSizeRow1, forKey: .logoSizeRow1)
        try c.encode(logoSizeRow2, forKey: .logoSizeRow2)
        try c.encode(fontSizeLeft, forKey: .fontSizeLeft)
        try c.encode(fontSizeRow1, forKey: .fontSizeRow1)
        try c.encode(fontSizeRow2, forKey: .fontSizeRow2)
        try c.encode(gapLeft, forKey: .gapLeft)
        try c.encode(gapRow1, forKey: .gapRow1)
        try c.encode(gapRow2, forKey: .gapRow2)
        try c.encode(srcLeft, forKey: .srcLeft)
        try c.encode(srcRow1, forKey: .srcRow1)
        try c.encode(srcRow2, forKey: .srcRow2)
        try c.encode(leftLayout, forKey: .leftLayout)
        try c.encode(layoutMode, forKey: .layoutMode)
        try c.encode(tickerPosition, forKey: .tickerPosition)
        try c.encode(alertEnabled, forKey: .alertEnabled)
        try c.encode(alertDuration, forKey: .alertDuration)
        try c.encode(badgeLeft, forKey: .badgeLeft)
        try c.encode(badgeRow1, forKey: .badgeRow1)
        try c.encode(badgeRow2, forKey: .badgeRow2)
        try c.encode(alertUpColor, forKey: .alertUpColor)
        try c.encode(alertDownColor, forKey: .alertDownColor)
        try c.encode(dataSource, forKey: .dataSource)
        try c.encode(sectionFlash, forKey: .sectionFlash)
        try c.encode(badgeSize, forKey: .badgeSize)
        try c.encode(notifyEnabled, forKey: .notifyEnabled)
        try c.encode(menuFlashEnabled, forKey: .menuFlashEnabled)
        try c.encode(borderGlowEnabled, forKey: .borderGlowEnabled)
        try c.encode(sectionFlashSmooth, forKey: .sectionFlashSmooth)
        try c.encode(menuTicker, forKey: .menuTicker)
        try c.encode(menuSymbols, forKey: .menuSymbols)
        try c.encode(menuWidth, forKey: .menuWidth)
        try c.encode(menuSpeed, forKey: .menuSpeed)
        try c.encode(menuFontSize, forKey: .menuFontSize)
        try c.encode(menuSpacing, forKey: .menuSpacing)
        try c.encode(menuStyle, forKey: .menuStyle)
        try c.encode(menuFlipCount, forKey: .menuFlipCount)
        try c.encode(menuY, forKey: .menuY)
        try c.encode(language, forKey: .language)
        try c.encode(badgeXLeftUp, forKey: .badgeXLeftUp)
        try c.encode(badgeYLeftUp, forKey: .badgeYLeftUp)
        try c.encode(badgeXLeftDown, forKey: .badgeXLeftDown)
        try c.encode(badgeYLeftDown, forKey: .badgeYLeftDown)
        try c.encode(badgeXRow1Up, forKey: .badgeXRow1Up)
        try c.encode(badgeYRow1Up, forKey: .badgeYRow1Up)
        try c.encode(badgeXRow1Down, forKey: .badgeXRow1Down)
        try c.encode(badgeYRow1Down, forKey: .badgeYRow1Down)
        try c.encode(badgeXRow2Up, forKey: .badgeXRow2Up)
        try c.encode(badgeYRow2Up, forKey: .badgeYRow2Up)
        try c.encode(badgeXRow2Down, forKey: .badgeXRow2Down)
        try c.encode(badgeYRow2Down, forKey: .badgeYRow2Down)
        try c.encode(badgePositionLinked, forKey: .badgePositionLinked)
        try c.encode(flashUpColor, forKey: .flashUpColor)
        try c.encode(flashDownColor, forKey: .flashDownColor)
        try c.encode(badgeTextUp, forKey: .badgeTextUp)
        try c.encode(badgeTextDown, forKey: .badgeTextDown)
        try c.encode(badgeOpacity, forKey: .badgeOpacity)
        try c.encode(alertSpeed, forKey: .alertSpeed)
        try c.encode(tickerFlashDuration, forKey: .tickerFlashDuration)
        try c.encode(badgeEnabled, forKey: .badgeEnabled)
        try c.encode(badgeSpeed, forKey: .badgeSpeed)
        try c.encode(tickerUp, forKey: .tickerUp)
        try c.encode(tickerDown, forKey: .tickerDown)
        try c.encode(badgeUp, forKey: .badgeUp)
        try c.encode(badgeDown, forKey: .badgeDown)
        try c.encode(refreshInterval, forKey: .refreshInterval)
        try c.encode(alertCooldown, forKey: .alertCooldown)
        try c.encode(srcLiveColor, forKey: .srcLiveColor)
        try c.encode(srcPollingColor, forKey: .srcPollingColor)
        try c.encode(srcWaitingColor, forKey: .srcWaitingColor)
        try c.encode(srcStaleColor, forKey: .srcStaleColor)
        try c.encode(badgeIdleEnabled, forKey: .badgeIdleEnabled)
        try c.encode(badgeIdleText, forKey: .badgeIdleText)
        try c.encode(badgeIdleColor, forKey: .badgeIdleColor)
        try c.encode(badgeIdleTextColor, forKey: .badgeIdleTextColor)
        try c.encode(badgeIdleBlinkEnabled, forKey: .badgeIdleBlinkEnabled)
        try c.encode(badgeIdleBlinkSpeed, forKey: .badgeIdleBlinkSpeed)
        // 구버전 키는 세 섹션이 모두 30fps일 때만 캡 켜짐으로 기록해 호환성을 유지한다
        try c.encode(optFrameRateLeft == 30 && optFrameRateRow1 == 30 && optFrameRateRow2 == 30,
                     forKey: .optFrameCap30)
        try c.encode(optFrameRateLeft, forKey: .optFrameRateLeft)
        try c.encode(optFrameRateRow1, forKey: .optFrameRateRow1)
        try c.encode(optFrameRateRow2, forKey: .optFrameRateRow2)
        try c.encode(optNoTextShadow, forKey: .optNoTextShadow)
        try c.encode(optNoBrightnessFilter, forKey: .optNoBrightnessFilter)
        try c.encode(optSlowDomUpdate, forKey: .optSlowDomUpdate)
        try c.encode(optOpaqueBackground, forKey: .optOpaqueBackground)
        try c.encode(optStopBadgeBlink, forKey: .optStopBadgeBlink)
        try c.encode(optFrameRateMenu == 30, forKey: .optMenuFrameCap)
        try c.encode(optFrameRateMenu, forKey: .optFrameRateMenu)
        try c.encode(resourceOptVersion, forKey: .resourceOptVersion)
        try c.encode(presets, forKey: .presets)
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        left = try c.decode([Symbol].self, forKey: .left)
        row1 = try c.decode([Symbol].self, forKey: .row1)
        row2 = try c.decode([Symbol].self, forKey: .row2)
        speedLeft = try c.decodeIfPresent(Double.self, forKey: .speedLeft) ?? 120
        speedRow1 = try c.decodeIfPresent(Double.self, forKey: .speedRow1) ?? 80
        speedRow2 = try c.decodeIfPresent(Double.self, forKey: .speedRow2) ?? 100
        heightAdjust = try c.decodeIfPresent(Double.self, forKey: .heightAdjust) ?? 0
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 1.0
        bgOpacity = min(1, max(0, try c.decodeIfPresent(Double.self, forKey: .bgOpacity) ?? 0))
        bgColor = try c.decodeIfPresent(String.self, forKey: .bgColor) ?? "#000000"
        offsetLeft = try c.decodeIfPresent(Double.self, forKey: .offsetLeft) ?? 0
        offsetRow1 = try c.decodeIfPresent(Double.self, forKey: .offsetRow1) ?? 6
        offsetRow2 = try c.decodeIfPresent(Double.self, forKey: .offsetRow2) ?? 6
        logoLeft = try c.decodeIfPresent(Bool.self, forKey: .logoLeft) ?? true
        logoRow1 = try c.decodeIfPresent(Bool.self, forKey: .logoRow1) ?? true
        logoRow2 = try c.decodeIfPresent(Bool.self, forKey: .logoRow2) ?? true
        widthRow1 = try c.decodeIfPresent(Double.self, forKey: .widthRow1) ?? 365
        widthRow2 = try c.decodeIfPresent(Double.self, forKey: .widthRow2) ?? 325
        logoSizeLeft = try c.decodeIfPresent(Double.self, forKey: .logoSizeLeft) ?? 30
        logoSizeRow1 = try c.decodeIfPresent(Double.self, forKey: .logoSizeRow1) ?? 30
        logoSizeRow2 = try c.decodeIfPresent(Double.self, forKey: .logoSizeRow2) ?? 30
        fontSizeLeft = try c.decodeIfPresent(Double.self, forKey: .fontSizeLeft) ?? 13
        fontSizeRow1 = try c.decodeIfPresent(Double.self, forKey: .fontSizeRow1) ?? 13
        fontSizeRow2 = try c.decodeIfPresent(Double.self, forKey: .fontSizeRow2) ?? 13
        gapLeft = try c.decodeIfPresent(Double.self, forKey: .gapLeft) ?? 16
        gapRow1 = try c.decodeIfPresent(Double.self, forKey: .gapRow1) ?? 16
        gapRow2 = try c.decodeIfPresent(Double.self, forKey: .gapRow2) ?? 16
        srcLeft = try c.decodeIfPresent(Bool.self, forKey: .srcLeft) ?? true
        srcRow1 = try c.decodeIfPresent(Bool.self, forKey: .srcRow1) ?? true
        srcRow2 = try c.decodeIfPresent(Bool.self, forKey: .srcRow2) ?? true
        leftLayout = try c.decodeIfPresent(String.self, forKey: .leftLayout) ?? "top"
        layoutMode = try c.decodeIfPresent(String.self, forKey: .layoutMode) ?? "mixed"
        tickerPosition = try c.decodeIfPresent(String.self, forKey: .tickerPosition) ?? "bottom"
        alertEnabled = try c.decodeIfPresent(Bool.self, forKey: .alertEnabled) ?? true
        alertSpeed = try c.decodeIfPresent(Double.self, forKey: .alertSpeed) ?? 1.0
        // 레거시 기준값: 티커/배지 기준이 따로 없던 구버전 설정 마이그레이션용
        let legacyPercent = try c.decodeIfPresent(Double.self, forKey: .alertPercent) ?? 5
        let legacyUp = try c.decodeIfPresent(Double.self, forKey: .alertUp) ?? legacyPercent
        let legacyDown = try c.decodeIfPresent(Double.self, forKey: .alertDown) ?? legacyPercent
        alertDuration = try c.decodeIfPresent(Double.self, forKey: .alertDuration) ?? 30
        badgeLeft = try c.decodeIfPresent(Bool.self, forKey: .badgeLeft) ?? true
        badgeRow1 = try c.decodeIfPresent(Bool.self, forKey: .badgeRow1) ?? true
        badgeRow2 = try c.decodeIfPresent(Bool.self, forKey: .badgeRow2) ?? true
        alertUpColor = try c.decodeIfPresent(String.self, forKey: .alertUpColor) ?? "#ff3b30"
        alertDownColor = try c.decodeIfPresent(String.self, forKey: .alertDownColor) ?? "#0a84ff"
        dataSource = try c.decodeIfPresent(String.self, forKey: .dataSource) ?? "auto"
        sectionFlash = try c.decodeIfPresent(Bool.self, forKey: .sectionFlash) ?? false
        badgeSize = try c.decodeIfPresent(Double.self, forKey: .badgeSize) ?? 12
        // 레거시 공통 배지 위치: 구역별 위치가 없던 구버전 설정 마이그레이션용
        let legacyBadgeX = try c.decodeIfPresent(Double.self, forKey: .badgeX) ?? 0
        let legacyBadgeY = try c.decodeIfPresent(Double.self, forKey: .badgeY) ?? 0
        notifyEnabled = try c.decodeIfPresent(Bool.self, forKey: .notifyEnabled) ?? false
        menuFlashEnabled = try c.decodeIfPresent(Bool.self, forKey: .menuFlashEnabled) ?? false
        borderGlowEnabled = try c.decodeIfPresent(Bool.self, forKey: .borderGlowEnabled) ?? false
        sectionFlashSmooth = try c.decodeIfPresent(Bool.self, forKey: .sectionFlashSmooth) ?? false
        menuTicker = try c.decodeIfPresent(Bool.self, forKey: .menuTicker) ?? false
        menuSymbols = try c.decodeIfPresent(String.self, forKey: .menuSymbols) ?? ""
        menuWidth = try c.decodeIfPresent(Double.self, forKey: .menuWidth) ?? 220
        menuSpeed = try c.decodeIfPresent(Double.self, forKey: .menuSpeed) ?? 40
        menuFontSize = try c.decodeIfPresent(Double.self, forKey: .menuFontSize) ?? 11
        menuSpacing = try c.decodeIfPresent(Double.self, forKey: .menuSpacing) ?? 3
        menuStyle = try c.decodeIfPresent(String.self, forKey: .menuStyle) ?? "scroll"
        menuFlipCount = try c.decodeIfPresent(Double.self, forKey: .menuFlipCount) ?? 2
        menuY = try c.decodeIfPresent(Double.self, forKey: .menuY) ?? 0
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "en"
        let badgeXLeft = try c.decodeIfPresent(Double.self, forKey: .badgeXLeft) ?? legacyBadgeX
        let badgeYLeft = try c.decodeIfPresent(Double.self, forKey: .badgeYLeft) ?? legacyBadgeY
        let badgeXRow1 = try c.decodeIfPresent(Double.self, forKey: .badgeXRow1) ?? legacyBadgeX
        let badgeYRow1 = try c.decodeIfPresent(Double.self, forKey: .badgeYRow1) ?? legacyBadgeY
        let badgeXRow2 = try c.decodeIfPresent(Double.self, forKey: .badgeXRow2) ?? legacyBadgeX
        let badgeYRow2 = try c.decodeIfPresent(Double.self, forKey: .badgeYRow2) ?? legacyBadgeY
        // 방향별 위치가 없던 구버전은 구역별 공통 위치를 급등/급락 양쪽 기본값으로 쓴다
        badgeXLeftUp = try c.decodeIfPresent(Double.self, forKey: .badgeXLeftUp) ?? badgeXLeft
        badgeYLeftUp = try c.decodeIfPresent(Double.self, forKey: .badgeYLeftUp) ?? badgeYLeft
        badgeXLeftDown = try c.decodeIfPresent(Double.self, forKey: .badgeXLeftDown) ?? badgeXLeft
        badgeYLeftDown = try c.decodeIfPresent(Double.self, forKey: .badgeYLeftDown) ?? badgeYLeft
        badgeXRow1Up = try c.decodeIfPresent(Double.self, forKey: .badgeXRow1Up) ?? badgeXRow1
        badgeYRow1Up = try c.decodeIfPresent(Double.self, forKey: .badgeYRow1Up) ?? badgeYRow1
        badgeXRow1Down = try c.decodeIfPresent(Double.self, forKey: .badgeXRow1Down) ?? badgeXRow1
        badgeYRow1Down = try c.decodeIfPresent(Double.self, forKey: .badgeYRow1Down) ?? badgeYRow1
        badgeXRow2Up = try c.decodeIfPresent(Double.self, forKey: .badgeXRow2Up) ?? badgeXRow2
        badgeYRow2Up = try c.decodeIfPresent(Double.self, forKey: .badgeYRow2Up) ?? badgeYRow2
        badgeXRow2Down = try c.decodeIfPresent(Double.self, forKey: .badgeXRow2Down) ?? badgeXRow2
        badgeYRow2Down = try c.decodeIfPresent(Double.self, forKey: .badgeYRow2Down) ?? badgeYRow2
        badgePositionLinked = try c.decodeIfPresent(Bool.self, forKey: .badgePositionLinked) ?? false
        flashUpColor = try c.decodeIfPresent(String.self, forKey: .flashUpColor) ?? alertUpColor
        flashDownColor = try c.decodeIfPresent(String.self, forKey: .flashDownColor) ?? alertDownColor
        badgeTextUp = try c.decodeIfPresent(String.self, forKey: .badgeTextUp) ?? "#000000"
        badgeTextDown = try c.decodeIfPresent(String.self, forKey: .badgeTextDown) ?? "#ffffff"
        badgeOpacity = try c.decodeIfPresent(Double.self, forKey: .badgeOpacity) ?? 0.92
        // 구버전 설정 마이그레이션: 체크 켜짐=계속 유지(0), 꺼짐=끔(-1)
        let legacyTickerFlash = try c.decodeIfPresent(Bool.self, forKey: .tickerFlashEnabled) ?? true
        tickerFlashDuration = try c.decodeIfPresent(Double.self, forKey: .tickerFlashDuration) ?? (legacyTickerFlash ? 0 : -1)
        badgeEnabled = try c.decodeIfPresent(Bool.self, forKey: .badgeEnabled) ?? true
        badgeSpeed = try c.decodeIfPresent(Double.self, forKey: .badgeSpeed) ?? alertSpeed
        tickerUp = try c.decodeIfPresent(Double.self, forKey: .tickerUp) ?? legacyUp
        tickerDown = try c.decodeIfPresent(Double.self, forKey: .tickerDown) ?? legacyDown
        badgeUp = try c.decodeIfPresent(Double.self, forKey: .badgeUp) ?? legacyUp
        badgeDown = try c.decodeIfPresent(Double.self, forKey: .badgeDown) ?? legacyDown
        refreshInterval = try c.decodeIfPresent(Double.self, forKey: .refreshInterval) ?? 15
        alertCooldown = try c.decodeIfPresent(Double.self, forKey: .alertCooldown) ?? 0
        srcLiveColor = try c.decodeIfPresent(String.self, forKey: .srcLiveColor) ?? "#35d07f"
        srcPollingColor = try c.decodeIfPresent(String.self, forKey: .srcPollingColor) ?? "#64b5f6"
        srcWaitingColor = try c.decodeIfPresent(String.self, forKey: .srcWaitingColor) ?? "#ffbe50c7"
        srcStaleColor = try c.decodeIfPresent(String.self, forKey: .srcStaleColor) ?? "#ff6b6b"
        badgeIdleEnabled = try c.decodeIfPresent(Bool.self, forKey: .badgeIdleEnabled) ?? false
        badgeIdleText = try c.decodeIfPresent(String.self, forKey: .badgeIdleText) ?? ""
        badgeIdleColor = try c.decodeIfPresent(String.self, forKey: .badgeIdleColor) ?? "#2a2e39"
        badgeIdleTextColor = try c.decodeIfPresent(String.self, forKey: .badgeIdleTextColor) ?? "#ffffff"
        badgeIdleBlinkEnabled = try c.decodeIfPresent(Bool.self, forKey: .badgeIdleBlinkEnabled) ?? false
        badgeIdleBlinkSpeed = try c.decodeIfPresent(Double.self, forKey: .badgeIdleBlinkSpeed) ?? badgeSpeed
        // 저사양 최적화 마이그레이션: 구버전 설정(버전 키 없음)은 한 번 최적화
        // 기본값으로 강제 적용한다 (배지 깜빡임 정지만 체크 해제).
        // 버전 2 이하 설정도 배지 깜빡임 정지를 한 번 체크 해제한다.
        // 이후 사용자가 다시 체크하면 그 선택이 저장돼 유지된다.
        // Native/WebView가 설정 파일을 공유하고 동시 실행이 차단되므로
        // 마이그레이션은 어느 쪽이 먼저 켜져도 한 번만, 같은 결과로 적용된다.
        let optVersion = try c.decodeIfPresent(Int.self, forKey: .resourceOptVersion) ?? 0
        if optVersion < 1 {
            optFrameRateLeft = 30
            optFrameRateRow1 = 30
            optFrameRateRow2 = 30
            optNoTextShadow = true
            optNoBrightnessFilter = true
            optSlowDomUpdate = true
            optOpaqueBackground = true
            optStopBadgeBlink = false
            optFrameRateMenu = 30
        } else {
            let legacyFrameRate = (try c.decodeIfPresent(Bool.self, forKey: .optFrameCap30) ?? true) ? 30 : 60
            optFrameRateLeft = try c.decodeIfPresent(Int.self, forKey: .optFrameRateLeft) ?? legacyFrameRate
            optFrameRateRow1 = try c.decodeIfPresent(Int.self, forKey: .optFrameRateRow1) ?? legacyFrameRate
            optFrameRateRow2 = try c.decodeIfPresent(Int.self, forKey: .optFrameRateRow2) ?? legacyFrameRate
            optNoTextShadow = try c.decodeIfPresent(Bool.self, forKey: .optNoTextShadow) ?? true
            optNoBrightnessFilter = try c.decodeIfPresent(Bool.self, forKey: .optNoBrightnessFilter) ?? true
            optSlowDomUpdate = try c.decodeIfPresent(Bool.self, forKey: .optSlowDomUpdate) ?? true
            optOpaqueBackground = try c.decodeIfPresent(Bool.self, forKey: .optOpaqueBackground) ?? true
            optStopBadgeBlink = try c.decodeIfPresent(Bool.self, forKey: .optStopBadgeBlink) ?? false
            if optVersion < 3 { optStopBadgeBlink = false }
            let legacyMenuFrameRate = (try c.decodeIfPresent(Bool.self, forKey: .optMenuFrameCap) ?? true) ? 30 : 60
            optFrameRateMenu = try c.decodeIfPresent(Int.self, forKey: .optFrameRateMenu) ?? legacyMenuFrameRate
        }
        resourceOptVersion = 3
        presets = try c.decodeIfPresent([Preset].self, forKey: .presets) ?? []
        sanitized()
    }
}

func decodeB64(_ s: String) -> String {
    guard let d = Data(base64Encoded: s) else { return "" }
    return String(data: d, encoding: .utf8) ?? ""
}

// 화면 템플릿은 별도 파일(ticker_template.html)로 분리되어 있다.
// 빌드 시 앱 번들 Resources에 복사되고, 개발 중에는 작업 폴더에서도 찾는다.
let templateHTML: String = {
    var candidates: [String] = []
    if let path = Bundle.main.path(forResource: "ticker_template", ofType: "html") {
        candidates.append(path)
    }
    if let exe = Bundle.main.executablePath {
        let exeDir = (exe as NSString).deletingLastPathComponent
        candidates.append(exeDir + "/../Resources/ticker_template.html")
        candidates.append(exeDir + "/ticker_template.html")
    }
    let cwd = FileManager.default.currentDirectoryPath
    candidates.append(cwd + "/ticker_template.html")
    candidates.append(cwd + "/DockTickerTapeApp/ticker_template.html")
    candidates.append(cwd + "/TickerTapeBetaApp/ticker_template.html")
    for path in candidates {
        if let text = try? String(contentsOfFile: path, encoding: .utf8), !text.isEmpty {
            return text
        }
    }
    return "<html><body style=\"color:#fff;font-family:-apple-system\">ticker_template.html not found</body></html>"
}()

let defaultConfigJSON = decodeB64(
        "eyJhbGVydENvb2xkb3duIjowLCJhbGVydERvd25Db2xvciI6IiNjMDU2YTNiMSIsImFsZXJ0RHVyYXRpb24iOjAsImFsZXJ0RW5h" +
        "YmxlZCI6dHJ1ZSwiYWxlcnRTcGVlZCI6MiwiYWxlcnRVcENvbG9yIjoiIzAwYTY0NzlhIiwiYmFkZ2VEb3duIjoxMCwiYmFkZ2VF" +
        "bmFibGVkIjp0cnVlLCJiYWRnZUlkbGVCbGlua0VuYWJsZWQiOnRydWUsImJhZGdlSWRsZUJsaW5rU3BlZWQiOjgsImJhZGdlSWRs" +
        "ZUNvbG9yIjoiI2VjZDgwMGIzIiwiYmFkZ2VJZGxlRW5hYmxlZCI6dHJ1ZSwiYmFkZ2VJZGxlVGV4dCI6IkJBRCBMVUNLIElTIEJF" +
        "VFRFUiBUSEFOIE5PIExVQ0siLCJiYWRnZUlkbGVUZXh0Q29sb3IiOiIjZmYyMWI0IiwiYmFkZ2VMZWZ0Ijp0cnVlLCJiYWRnZU9w" +
        "YWNpdHkiOjAuOTIsImJhZGdlUG9zaXRpb25MaW5rZWQiOmZhbHNlLCJiYWRnZVJvdzEiOnRydWUsImJhZGdlUm93MiI6dHJ1ZSwi" +
        "YmFkZ2VTaXplIjo4LCJiYWRnZVNwZWVkIjo4LCJiYWRnZVRleHREb3duIjoiI2ZmZmZmZjk5IiwiYmFkZ2VUZXh0VXAiOiIjZmVm" +
        "ZmZmOTgiLCJiYWRnZVVwIjoxMCwiYmFkZ2VYTGVmdERvd24iOjAsImJhZGdlWExlZnRVcCI6MCwiYmFkZ2VYUm93MURvd24iOjAs" +
        "ImJhZGdlWFJvdzFVcCI6MCwiYmFkZ2VYUm93MkRvd24iOjAsImJhZGdlWFJvdzJVcCI6MCwiYmFkZ2VZTGVmdERvd24iOjAsImJh" +
        "ZGdlWUxlZnRVcCI6MCwiYmFkZ2VZUm93MURvd24iOjAsImJhZGdlWVJvdzFVcCI6MCwiYmFkZ2VZUm93MkRvd24iOjAsImJhZGdl" +
        "WVJvdzJVcCI6MSwiYmdDb2xvciI6IiMwMDAwMDAiLCJiZ09wYWNpdHkiOjAsImJvcmRlckdsb3dFbmFibGVkIjpmYWxzZSwiYnJp" +
        "Z2h0bmVzcyI6MSwiZGF0YVNvdXJjZSI6ImF1dG8iLCJmbGFzaERvd25Db2xvciI6IiNjMDU2YTM5YSIsImZsYXNoVXBDb2xvciI6" +
        "IiMwMGE2NDc4MCIsImZvbnRTaXplTGVmdCI6MTksImZvbnRTaXplUm93MSI6MTYsImZvbnRTaXplUm93MiI6MTYsImdhcExlZnQi" +
        "OjEwLCJnYXBSb3cxIjoxMCwiZ2FwUm93MiI6MTAsImhlaWdodEFkanVzdCI6MCwibGFuZ3VhZ2UiOiJlbiIsImxlZnQiOlt7InBy" +
        "b05hbWUiOiJDQVBJVEFMQ09NOlVTNTAwIiwidGl0bGUiOiJTJlA1MDAifSx7InByb05hbWUiOiJFQVNZTUFSS0VUUzpET1dVU0Qi" +
        "LCJ0aXRsZSI6IkRKSSJ9LHsicHJvTmFtZSI6IklHOk5BU0RBUSIsInRpdGxlIjoiTkFTREFRIn0seyJwcm9OYW1lIjoiSUc6UlVT" +
        "U0VMTCIsInRpdGxlIjoiUlVTU0VMTCJ9LHsicHJvTmFtZSI6IlBZVEg6VVMxMFkiLCJ0aXRsZSI6IlVTMTBZIn0seyJwcm9OYW1l" +
        "IjoiUFlUSDpVUzMwWSIsInRpdGxlIjoiVVMzMFkifSx7InByb05hbWUiOiJDQVBJVEFMQ09NOlZJWCIsInRpdGxlIjoiVklYIn0s" +
        "eyJwcm9OYW1lIjoiU1BSRUFERVg6TklLS0VJIiwidGl0bGUiOiJOSUtLRUkifSx7InByb05hbWUiOiJCSU5BTkNFOkVXWVVTRFQu" +
        "UCIsInRpdGxlIjoiRVdZLlAifSx7InByb05hbWUiOiJCSU5BTkNFOkJUQ1VTRFQuUCIsInRpdGxlIjoiQlRDLlAifSx7InByb05h" +
        "bWUiOiJCSU5BTkNFOkVUSFVTRFQuUCIsInRpdGxlIjoiRVRILlAifSx7InByb05hbWUiOiJVUEJJVDpCVENLUlciLCJ0aXRsZSI6" +
        "IkJUQy9LUlcifSx7InByb05hbWUiOiJVUEJJVDpFVEhLUlciLCJ0aXRsZSI6IkVUSC9LUlcifSx7InByb05hbWUiOiJVUEJJVDpY" +
        "QVVUS1JXIiwidGl0bGUiOiJYQVVUL0tSVyJ9LHsicHJvTmFtZSI6IkJZQklUOlhBVVRVU0RULlAiLCJ0aXRsZSI6IlhBVVQifSx7" +
        "InByb05hbWUiOiJUVkM6R09MRCIsInRpdGxlIjoiR09MRCJ9LHsicHJvTmFtZSI6IlRWQzpTSUxWRVIiLCJ0aXRsZSI6IlNJTFZF" +
        "UiJ9LHsicHJvTmFtZSI6Ik9BTkRBOlhDVVVTRCIsInRpdGxlIjoiQ09QUEVSIn0seyJwcm9OYW1lIjoiQkxBQ0tCVUxMOlVTT0lM" +
        "LkYiLCJ0aXRsZSI6IldUSS5QIn0seyJwcm9OYW1lIjoiQkxBQ0tCVUxMOlVLQlJFTlQuRiIsInRpdGxlIjoiQlJFTlQuUCJ9LHsi" +
        "cHJvTmFtZSI6IkNBUElUQUxDT006RFhZIiwidGl0bGUiOiJEWFkifSx7InByb05hbWUiOiJGWDpFVVJVU0QiLCJ0aXRsZSI6IkVV" +
        "Ui9VU0QifSx7InByb05hbWUiOiJGWDpVU0RKUFkiLCJ0aXRsZSI6IlVTRC9KUFkifSx7InByb05hbWUiOiJVUEJJVDpVU0RUS1JX" +
        "IiwidGl0bGUiOiJVU0RUL0tSVyJ9LHsicHJvTmFtZSI6IkZYX0lEQzpVU0RLUlciLCJ0aXRsZSI6IlVTRC9LUlcifSx7InByb05h" +
        "bWUiOiJGWF9JREM6SlBZS1JXIiwidGl0bGUiOiJKUFkvS1JXIn0seyJwcm9OYW1lIjoiRlhfSURDOlRXREtSVyIsInRpdGxlIjoi" +
        "VFdEL0tSVyJ9XSwibGVmdExheW91dCI6InRvcCIsImxvZ29MZWZ0Ijp0cnVlLCJsb2dvUm93MSI6dHJ1ZSwibG9nb1JvdzIiOnRy" +
        "dWUsImxvZ29TaXplTGVmdCI6MTYsImxvZ29TaXplUm93MSI6MTYsImxvZ29TaXplUm93MiI6MTYsIm1lbnVGbGFzaEVuYWJsZWQi" +
        "OmZhbHNlLCJtZW51RmxpcENvdW50Ijo0LCJtZW51Rm9udFNpemUiOjEyLCJtZW51U3BhY2luZyI6MCwibWVudVNwZWVkIjo2LCJt" +
        "ZW51U3R5bGUiOiJmbGlwIiwibWVudVN5bWJvbHMiOiJJRzpOQVNEQVEgfCBOU0RRXG5DQVBJVEFMQ09NOlVTNTAwIHwgUyZQXG5C" +
        "TEFDS0JVTEw6VVNPSUwuRiB8IFdUSVxuVFZDOkdPTEQgfCBHTERcblxuXG5DQVBJVEFMQ09NOkRYWSB8IERYWVxuRlg6VVNESlBZ" +
        "IHwgVVMvSlBcbkZYOkVVUlVTRCB8IEVVL1VTXG5GWF9JREM6VVNES1JXIHwgVVMvS1JcblxuXG5CSU5BTkNFOkJUQ1VTRFQuUCB8" +
        "IEJUQ1xuQklOQU5DRTpFVEhVU0RULlAgfCBFVEhcbkJJTkFOQ0U6Qk5CVVNEVC5QIHwgQk5CXG5CSU5BTkNFOkhZUEVVU0RULlAg" +
        "fCBIWVBFXG5cbiIsIm1lbnVUaWNrZXIiOnRydWUsIm1lbnVXaWR0aCI6NDAwLCJtZW51WSI6LTQsIm5vdGlmeUVuYWJsZWQiOmZh" +
        "bHNlLCJvZmZzZXRMZWZ0Ijo3LCJvZmZzZXRSb3cxIjo3LCJvZmZzZXRSb3cyIjo2LCJwcmVzZXRzIjpbXSwicmVmcmVzaEludGVy" +
        "dmFsIjoxNSwicm93MSI6W3sicHJvTmFtZSI6IkJJTkFOQ0U6QlRDVVNEVC5QIiwidGl0bGUiOiJCVEMuUCJ9LHsicHJvTmFtZSI6" +
        "IkJJTkFOQ0U6RVRIVVNEVC5QIiwidGl0bGUiOiJFVEguUCJ9LHsicHJvTmFtZSI6IkJJTkFOQ0U6Qk5CVVNEVC5QIiwidGl0bGUi" +
        "OiJCTkIuUCJ9LHsicHJvTmFtZSI6IkJJTkFOQ0U6SFlQRVVTRFQuUCIsInRpdGxlIjoiSFlQRS5QIn0seyJwcm9OYW1lIjoiQklO" +
        "QU5DRTpYUlBVU0RULlAiLCJ0aXRsZSI6IlhSUC5QIn0seyJwcm9OYW1lIjoiQklOQU5DRTpTT0xVU0RULlAiLCJ0aXRsZSI6IlNP" +
        "TC5QIn0seyJwcm9OYW1lIjoiQklOQU5DRTpET0dFVVNEVC5QIiwidGl0bGUiOiJET0dFLlAifSx7InByb05hbWUiOiJCWUJJVDpY" +
        "QVVUVVNEVC5QIiwidGl0bGUiOiJYQVVULlAifSx7InByb05hbWUiOiJCSU5BTkNFOlhBVVVTRFQiLCJ0aXRsZSI6IlhBVSJ9LHsi" +
        "cHJvTmFtZSI6IlVQQklUOlhBVVRLUlciLCJ0aXRsZSI6IlhBVVQvS1JXIn0seyJwcm9OYW1lIjoiRlhfSURDOlVTREtSVyIsInRp" +
        "dGxlIjoiVVNEL0tSVyJ9LHsicHJvTmFtZSI6IlVQQklUOlVTRFRLUlciLCJ0aXRsZSI6IlVTRFQvS1JXIn0seyJwcm9OYW1lIjoi" +
        "VVBCSVQ6QlRDS1JXIiwidGl0bGUiOiJCVEMoVVBCSVQpIn0seyJwcm9OYW1lIjoiQklUSFVNQjpCVENLUlciLCJ0aXRsZSI6IkJU" +
        "QyhUSE1CKSJ9LHsicHJvTmFtZSI6IlVQQklUOkVUSEtSVyIsInRpdGxlIjoiRVRIL0tSVyJ9LHsicHJvTmFtZSI6IlVQQklUOlNP" +
        "TEtSVyIsInRpdGxlIjoiU09ML0tSVyJ9XSwicm93MiI6W3sicHJvTmFtZSI6IkNBUElUQUxDT006VVM1MDAiLCJ0aXRsZSI6IlMm" +
        "UDUwMCJ9LHsicHJvTmFtZSI6IkVBU1lNQVJLRVRTOkRPV1VTRCIsInRpdGxlIjoiREpJIn0seyJwcm9OYW1lIjoiSUc6TkFTREFR" +
        "IiwidGl0bGUiOiJOQVNEQVEifSx7InByb05hbWUiOiJJRzpSVVNTRUxMIiwidGl0bGUiOiJSVVNTRUxMIn0seyJwcm9OYW1lIjoi" +
        "UFlUSDpWT08iLCJ0aXRsZSI6IlZPTyJ9LHsicHJvTmFtZSI6IlBZVEg6UVFRIiwidGl0bGUiOiJRUVEifSx7InByb05hbWUiOiJQ" +
        "WVRIOlNPWFgiLCJ0aXRsZSI6IlNPWFgifSx7InByb05hbWUiOiJQWVRIOlVGTyIsInRpdGxlIjoiVUZPIn0seyJwcm9OYW1lIjoi" +
        "UFlUSDpJVEEiLCJ0aXRsZSI6IklUQSJ9LHsicHJvTmFtZSI6IlBZVEg6R0xEIiwidGl0bGUiOiJHTEQifSx7InByb05hbWUiOiJQ" +
        "WVRIOkdPT0dMIiwidGl0bGUiOiJHT09HTCJ9LHsicHJvTmFtZSI6IlBZVEg6R09PRyIsInRpdGxlIjoiR09PRyJ9LHsicHJvTmFt" +
        "ZSI6IlBZVEg6QUFQTCIsInRpdGxlIjoiQUFQTCJ9LHsicHJvTmFtZSI6IlBZVEg6QU1aTiIsInRpdGxlIjoiQU1aTiJ9LHsicHJv" +
        "TmFtZSI6IlBZVEg6VFNMQSIsInRpdGxlIjoiVFNMQSJ9LHsicHJvTmFtZSI6IkJJTkFOQ0U6U1BDWFVTRFQuUCIsInRpdGxlIjoi" +
        "U1BDWC5QIn0seyJwcm9OYW1lIjoiUFlUSDpNRVRBIiwidGl0bGUiOiJNRVRBIn0seyJwcm9OYW1lIjoiUFlUSDpNU0ZUIiwidGl0" +
        "bGUiOiJNU0ZUIn0seyJwcm9OYW1lIjoiUFlUSDpOVkRBIiwidGl0bGUiOiJOVkRBIn0seyJwcm9OYW1lIjoiUFlUSDpUU00iLCJ0" +
        "aXRsZSI6IlRTTUMifSx7InByb05hbWUiOiJQWVRIOk1VIiwidGl0bGUiOiJNVSJ9LHsicHJvTmFtZSI6IlBZVEg6U05ESyIsInRp" +
        "dGxlIjoiU05ESyJ9LHsicHJvTmFtZSI6IkJJTkFOQ0U6U0tIWU5JWFVTRFQuUCIsInRpdGxlIjoiU0tIWS5QIn0seyJwcm9OYW1l" +
        "IjoiQklOQU5DRTpTQU1TVU5HVVNEVC5QIiwidGl0bGUiOiJTQU1TVU5HLlAifSx7InByb05hbWUiOiJQWVRIOklOVEMiLCJ0aXRs" +
        "ZSI6IklOVEMifSx7InByb05hbWUiOiJQWVRIOkFNRCIsInRpdGxlIjoiQU1EIn0seyJwcm9OYW1lIjoiUFlUSDpBVkdPIiwidGl0" +
        "bGUiOiJBVkdPIn0seyJwcm9OYW1lIjoiUFlUSDpQTFRSIiwidGl0bGUiOiJQTFRSIn0seyJwcm9OYW1lIjoiUFlUSDpJUkVOIiwi" +
        "dGl0bGUiOiJJUkVOIn0seyJwcm9OYW1lIjoiUFlUSDpSS0xCIiwidGl0bGUiOiJSS0xCIn0seyJwcm9OYW1lIjoiTllTRTpSRFci" +
        "LCJ0aXRsZSI6IlJEVyhEKSJ9LHsicHJvTmFtZSI6Ik5BU0RBUTpURU0iLCJ0aXRsZSI6IlRFTShEKSJ9LHsicHJvTmFtZSI6IlBZ" +
        "VEg6Q1ZYIiwidGl0bGUiOiJDVlgifSx7InByb05hbWUiOiJQWVRIOlhPTSIsInRpdGxlIjoiWE9NIn0seyJwcm9OYW1lIjoiUFlU" +
        "SDpDT0lOIiwidGl0bGUiOiJDT0lOIn0seyJwcm9OYW1lIjoiUFlUSDpIT09EIiwidGl0bGUiOiJIT09EIn0seyJwcm9OYW1lIjoi" +
        "QklOQU5DRTpCVENVU0RULlAiLCJ0aXRsZSI6IkJUQy5QIn0seyJwcm9OYW1lIjoiQklOQU5DRTpFVEhVU0RULlAiLCJ0aXRsZSI6" +
        "IkVUSC5QIn0seyJwcm9OYW1lIjoiUFlUSDpNU1RSIiwidGl0bGUiOiJNU1RSIn0seyJwcm9OYW1lIjoiUFlUSDpCTU5SIiwidGl0" +
        "bGUiOiJCTU5SIn0seyJwcm9OYW1lIjoiUFlUSDpPUkNMIiwidGl0bGUiOiJPUkNMIn0seyJwcm9OYW1lIjoiTllTRTpJT05RIiwi" +
        "dGl0bGUiOiJJT05RKEQpIn0seyJwcm9OYW1lIjoiUFlUSDpJQk0iLCJ0aXRsZSI6IklCTSJ9LHsicHJvTmFtZSI6Ik5ZU0U6U01S" +
        "IiwidGl0bGUiOiJTTVIoRCkifSx7InByb05hbWUiOiJOWVNFOk9LTE8iLCJ0aXRsZSI6Ik9LTE8oRCkifSx7InByb05hbWUiOiJQ" +
        "WVRIOlBGRSIsInRpdGxlIjoiUEZFIn0seyJwcm9OYW1lIjoiUFlUSDpMTFkiLCJ0aXRsZSI6IkxMWSJ9LHsicHJvTmFtZSI6IlBZ" +
        "VEg6VU5IIiwidGl0bGUiOiJVTkgifSx7InByb05hbWUiOiJQWVRIOkpOSiIsInRpdGxlIjoiSk5KIn0seyJwcm9OYW1lIjoiUFlU" +
        "SDpKUE0iLCJ0aXRsZSI6IkpQTSJ9LHsicHJvTmFtZSI6IlBZVEg6QlJLLkIiLCJ0aXRsZSI6IkJSSy5CIn0seyJwcm9OYW1lIjoi" +
        "UFlUSDpCTEsiLCJ0aXRsZSI6IkJMSyJ9LHsicHJvTmFtZSI6IlBZVEg6QkFDIiwidGl0bGUiOiJCQUMifSx7InByb05hbWUiOiJQ" +
        "WVRIOkdTIiwidGl0bGUiOiJHUyJ9LHsicHJvTmFtZSI6IlBZVEg6QyIsInRpdGxlIjoiQyJ9LHsicHJvTmFtZSI6IlBZVEg6ViIs" +
        "InRpdGxlIjoiVklTQSJ9LHsicHJvTmFtZSI6IlBZVEg6TktFIiwidGl0bGUiOiJOS0UifSx7InByb05hbWUiOiJQWVRIOkxVTFUi" +
        "LCJ0aXRsZSI6IkxVTFUifSx7InByb05hbWUiOiJQWVRIOktPIiwidGl0bGUiOiJLTyJ9LHsicHJvTmFtZSI6IlBZVEg6V01UIiwi" +
        "dGl0bGUiOiJXTVQifSx7InByb05hbWUiOiJQWVRIOkNPU1QiLCJ0aXRsZSI6IkNPU1QifV0sInNlY3Rpb25GbGFzaCI6ZmFsc2Us" +
        "InNlY3Rpb25GbGFzaFNtb290aCI6ZmFsc2UsInNwZWVkTGVmdCI6MTIwLCJzcGVlZFJvdzEiOjgwLCJzcGVlZFJvdzIiOjEwMCwi" +
        "c3JjTGVmdCI6dHJ1ZSwic3JjTGl2ZUNvbG9yIjoiIzIzN2Y0ZWIyIiwic3JjUG9sbGluZ0NvbG9yIjoiIzMyNWM3ZWIyIiwic3Jj" +
        "Um93MSI6dHJ1ZSwic3JjUm93MiI6dHJ1ZSwic3JjU3RhbGVDb2xvciI6IiM4OTNhM2FiMiIsInNyY1dhaXRpbmdDb2xvciI6IiM4" +
        "MTYwMmFiMiIsInRpY2tlckRvd24iOjEwLCJ0aWNrZXJGbGFzaER1cmF0aW9uIjowLCJ0aWNrZXJVcCI6MTAsIndpZHRoUm93MSI6" +
        "MzY1LCJ3aWR0aFJvdzIiOjMyNX0=")

let buyMeACoffeeURL = "https://buymeacoffee.com/vividiikim"
let homepageURL = "https://muse.ai/s/dock-tickertape-baepo-hompeiji-xkl74xgxoxqqkxmxm/MvNK5q5lmoSAE3G9UBtJI2PZ9eEe0vVyL83fRo_ybj0"

extension NSColor {
    convenience init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
        if h.count == 8 {
            self.init(red: CGFloat((v >> 24) & 0xff) / 255,
                      green: CGFloat((v >> 16) & 0xff) / 255,
                      blue: CGFloat((v >> 8) & 0xff) / 255,
                      alpha: CGFloat(v & 0xff) / 255)
        } else {
            self.init(red: CGFloat((v >> 16) & 0xff) / 255,
                      green: CGFloat((v >> 8) & 0xff) / 255,
                      blue: CGFloat(v & 0xff) / 255, alpha: 1)
        }
    }
    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        if c.alphaComponent < 0.999 {
            return String(format: "#%02x%02x%02x%02x",
                          Int(c.redComponent * 255), Int(c.greenComponent * 255),
                          Int(c.blueComponent * 255), Int(c.alphaComponent * 255))
        }
        return String(format: "#%02x%02x%02x",
                      Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

var appLanguage = "en"
func L(_ en: String, _ ko: String) -> String { appLanguage == "ko" ? ko : en }
let TR: [String: String] = [
    "Settings…": "설정…",
    "Refresh": "새로고침",
    "Launch at Login": "로그인 시 자동 실행",
    "Reset to Defaults": "기본값으로 리셋",
    "About Dock TickerTape (WebView)": "Dock TickerTape (WebView) 정보",
    "Homepage": "홈페이지",
    "Support on Buy Me a Coffee": "Buy Me a Coffee로 후원하기",
    "Support / Homepage": "후원 / 홈페이지",
    "Quit Dock TickerTape (WebView)": "Dock TickerTape (WebView) 종료",
    "Left (Single Row)": "왼쪽 (단일 행)",
    "Right Top Row": "오른쪽 위 행",
    "Right Bottom Row": "오른쪽 아래 행",
    "Scroll Speed (per loop, smaller = faster)": "움직이는 속도 (한 바퀴, 작을수록 빠름)",
    "Left Speed": "왼쪽 속도",
    "Right-Top Speed": "오른쪽 위 속도",
    "Right-Bottom Speed": "오른쪽 아래 속도",
    "Frame / Brightness": "프레임 / 밝기",
    "Height Adjust (vs Dock ±)": "높이 조절 (독 기준 ±)",
    "Brightness (0.2-2.0)": "밝기 (0.2~2.0)",
    "Background Color": "배경색",
    "Background Opacity (0-1)": "배경 투명도 (0=투명, 1=불투명)",
    "Section Position (+down / -up)": "구역별 위치 (+아래 / -위)",
    "Left Position": "왼쪽 위치",
    "Right-Top Position": "오른쪽 위 위치",
    "Right-Bottom Position": "오른쪽 아래 위치",
    "Section Length (width per symbol)": "구역별 길이 (종목 1개당 너비)",
    "Right-Top Width/Symbol": "오른쪽 위 종목당 너비(길이)",
    "Right-Bottom Width/Symbol": "오른쪽 아래 종목당 너비(길이)",
    "Left Section": "왼쪽 섹션",
    "Right-Top Section": "오른쪽 위 섹션",
    "Right-Bottom Section": "오른쪽 아래 섹션",
    "Left Logo Size": "왼쪽 로고 크기",
    "Right-Top Logo Size": "오른쪽 위 로고 크기",
    "Right-Bottom Logo Size": "오른쪽 아래 로고 크기",
    "Left Ticker Gap": "왼쪽 티커 간격",
    "Right-Top Ticker Gap": "오른쪽 위 티커 간격",
    "Right-Bottom Ticker Gap": "오른쪽 아래 티커 간격",
    "Left Ticker Size (font)": "왼쪽 티커 크기 (글자)",
    "Right-Top Ticker Size (font)": "오른쪽 위 티커 크기 (글자)",
    "Right-Bottom Ticker Size (font)": "오른쪽 아래 티커 크기 (글자)",
    "Data Source (free sources only)": "데이터 소스 (무료 소스만)",
    "Left Source": "왼쪽 출처 표시",
    "Right-Top Source": "오른쪽 위 출처 표시",
    "Right-Bottom Source": "오른쪽 아래 출처 표시",
    "Left Layout": "왼쪽 티커 구성",
    "Logo on top line": "윗줄 로고+티커명+출처 / 아랫줄 가격",
    "Big logo (two lines)": "큰 로고(두 줄 높이) + 티커명/가격",
    "Left Logo": "왼쪽 로고 표시",
    "Right-Top Logo": "오른쪽 위 로고 표시",
    "Right-Bottom Logo": "오른쪽 아래 로고 표시",
    "Volatility Alerts": "변동율 알림",
    "Enable Alerts": "변동율 알림 사용",
    "Ticker Surge Threshold + (1-30)": "티커별 급등 기준 + (1~30)",
    "Ticker Drop Threshold - (1-30)": "티커별 급락 기준 - (1~30)",
    "Badge Surge Threshold + (1-30)": "배지 급등 기준 + (1~30)",
    "Badge Drop Threshold - (1-30)": "배지 급락 기준 - (1~30)",
    "Badge": "배지",
    "Stock Refresh Interval (5-300, crypto is realtime)": "주식 갱신 주기 (5~300, 코인은 실시간)",
    "Connection Diagnostics": "연결 상태 / 마지막 갱신",
    "Source Text Colors": "출처 글씨 색깔 (연결 상태별)",
    "Live Source Color": "실시간 출처 색깔",
    "Polling Source Color": "폴링 출처 색깔",
    "Waiting Source Color": "대기 출처 색깔",
    "Stale/Failed Source Color": "오래됨/실패 출처 색깔",
    "Reset Source Colors to Defaults": "출처 색상만 기본값으로",
    "Alert Cooldown (0=once per crossing)": "알림 쿨다운 (0=돌파 시 1회만)",
    "Presets (full settings)": "프리셋 (종목+옵션 전체)",
    "Save Preset": "프리셋 저장",
    "Save to Current Preset": "현재 프리셋에 저장",
    "Load Preset": "프리셋 불러오기",
    "Delete Preset": "프리셋 삭제",
    "Settings Transfer": "설정 이동 (다른 맥)",
    "Export Settings…": "설정 내보내기…",
    "Import Settings…": "설정 가져오기…",
    "Layout Mode": "레이아웃 모드",
    "Default Mode": "기본 모드",
    "Large Text Mode": "큰 글씨 모드",
    "Two-Line Mode": "2줄 모드",
    "Ticker Position": "티커테이프 위치",
    "Bottom (Dock)": "아래 (독)",
    "Top (below menu bar)": "위 (메뉴바 아래)",
    "Badge Blink Duration (0=keep)": "배지 깜빡임 유지 (0=계속 유지)",
    "Ticker Flash": "티커별 깜빡임",
    "Ticker Blink Duration (0=keep, -1=off)": "티커 깜빡임 유지 (0=계속·-1=끔)",
    "Ticker Blink Speed (cycle)": "티커 깜빡이는 속도 (주기)",
    "Show Surge/Drop Badges": "급등/급락 배지 표시",
    "Badge Blink Speed (cycle)": "배지 깜빡이는 속도 (주기)",
    "Left Section Badge": "왼쪽 구역 배지 표시",
    "Right-Top Section Badge": "오른쪽 위 구역 배지 표시",
    "Right-Bottom Section Badge": "오른쪽 아래 구역 배지 표시",
    "Surge (+) Badge Background Color": "급등(+) 배지 배경 색깔",
    "Drop (-) Badge Background Color": "급락(-) 배지 배경 색깔",
    "Surge (+) Ticker Flash Color": "급등(+) 티커 깜빡임 색깔",
    "Drop (-) Ticker Flash Color": "급락(-) 티커 깜빡임 색깔",
    "Alert Styles (toggle each)": "알림 방식 (각각 선택)",
    "Section Background Flash": "구역 전체 배경 깜빡임",
    "Border Glow": "테두리 빛남",
    "Smooth Section Flash/Glow Alternation": "구역 배경/테두리 교대 스무스하게",
    "macOS Notification + Sound": "맥 알림 + 소리",
    "Menu Bar Icon Flash": "메뉴바 아이콘 깜빡임",
    "Badge Font Size": "배지 글자 크기",
    "Badge Opacity (0.1-1.0)": "배지 투명도 (0.1~1.0)",
    "Badge Position by Section & Direction (x +right / y +down)": "배지 위치 구역·급등/급락별 (가로 +오른쪽 / 세로 +아래)",
    "Link Surge/Drop Badge Positions": "급등/급락 배지 위치 연동",
    "Left Surge Badge X": "왼쪽 급등 배지 가로",
    "Left Surge Badge Y": "왼쪽 급등 배지 세로",
    "Left Drop Badge X": "왼쪽 급락 배지 가로",
    "Left Drop Badge Y": "왼쪽 급락 배지 세로",
    "Right-Top Surge Badge X": "오른쪽 위 급등 배지 가로",
    "Right-Top Surge Badge Y": "오른쪽 위 급등 배지 세로",
    "Right-Top Drop Badge X": "오른쪽 위 급락 배지 가로",
    "Right-Top Drop Badge Y": "오른쪽 위 급락 배지 세로",
    "Right-Bottom Surge Badge X": "오른쪽 아래 급등 배지 가로",
    "Right-Bottom Surge Badge Y": "오른쪽 아래 급등 배지 세로",
    "Right-Bottom Drop Badge X": "오른쪽 아래 급락 배지 가로",
    "Right-Bottom Drop Badge Y": "오른쪽 아래 급락 배지 세로",
    "Surge Badge Text Color": "급등 배지 글씨 색깔",
    "Drop Badge Text Color": "급락 배지 글씨 색깔",
    "Show Idle Badge (when no surge/drop badge)": "문구 배지 표시 (급등/급락 배지 없을 때)",
    "Idle Badge Text Content": "문구 내용",
    "Idle Badge Background Color": "문구 배지 배경 색깔",
    "Idle Badge Text Color": "문구 배지 글씨 색깔",
    "Idle Badge": "문구 배지",
    "Enable Idle Badge Blink": "문구 배지 깜빡임 켜기",
    "Idle Badge Blink Speed (cycle)": "문구 배지 깜빡이는 속도 (주기)",
    "Menu Bar Display": "메뉴바 표시 방식",
    "B/W Icon": "흑백 아이콘",
    "Ticker Tape (B/W Text)": "티커 테이프 (흑백 글자)",
    "Menu Ticker Symbols (empty = right-top + left)": "메뉴바 티커 종목 (비우면 오른쪽 위+왼쪽 사용)",
    "Menu Ticker Width": "메뉴바 티커 폭",
    "Menu Ticker Speed": "메뉴바 티커 속도",
    "Menu Ticker Font Size": "메뉴바 티커 글씨 크기",
    "Menu Ticker Spacing": "메뉴바 티커 간격",
    "Menu Ticker Style": "메뉴바 티커 스타일",
    "Smooth Scroll": "부드러운 스크롤",
    "Flip Board": "플립 전광판",
    "Flip Items at Once": "플립 한 번에 표시",
    "1 item": "1개",
    "2 items": "2개",
    "3 items": "3개",
    "4 items": "4개",
    "Menu Ticker Vertical Position (+up / -down)": "메뉴바 티커 세로 위치 (+위 / -아래)",
    "Low-End Optimization": "저사양 최적화",
    "Frame Rate": "프레임률",
    "Left Section Frame Rate": "왼쪽 섹션 프레임률",
    "Right-Top Section Frame Rate": "오른쪽 위 섹션 프레임률",
    "Right-Bottom Section Frame Rate": "오른쪽 아래 섹션 프레임률",
    "Menu Ticker Frame Rate": "메뉴바 티커 프레임률",
    "30 fps": "30fps",
    "60 fps": "60fps",
    "Remove Text Shadow": "글자 그림자 제거",
    "Remove Brightness Filter": "밝기 필터 제거",
    "Price Updates": "가격 반영 빈도",
    "2/sec": "초당 2회",
    "5/sec": "초당 5회",
    "Opaque Background (Less Compositing)": "배경 불투명 (합성 비용 축소)",
    "Stop Badge Blinking": "배지 깜빡임 정지",
    "Save & Apply": "저장하고 적용",
    "Search & Add Symbol": "종목 검색해서 추가",
    "Language": "언어",
    "English": "English",
    "Korean": "한국어",
]
func T(_ en: String) -> String {
    if appLanguage == "ko" { return TR[en] ?? en }
    return en
}
// 옵션 제목은 대괄호 없이 그대로 표시한다. 구분은 옵션 종류별 큰 제목(그룹 헤더)의
// 굵고 큰 글씨로만 한다.
func optionTitle(_ en: String) -> String {
    return T(en)
}

// 메뉴바 티커 렌더러 (이미지 방식)
//
// 이전 구조는 NSStatusBarButton 안에 커스텀 NSView + NSTextField를 얹었다.
// perf.log 실측(2026-12-24): flip 방식인데도 그 뷰의 draw가 초당 720회,
// layout이 초당 1440회 돌았고, 측정 구간 합계 0.5% 미만인데 앱 CPU는
// 66~71%, mainBusy 67~72%였다. 우리 코드에는 그 뷰를 매 프레임 무효화하는
// 경로가 없다(flip 타이머 10초, 가격 반영 1초 스로틀). 즉 AppKit이 상태
// 아이템 안의 커스텀 뷰를 상시 다시 그리는 표시 사이클 자체가 비용이다.
// macOS 27에서는 상태 아이템을 MenuBarAgent가 그리므로, 커스텀 뷰는
// replicant 스냅샷 재래스터화를 계속 유발한다.
//
// 그래서 다른 메뉴바 앱들(Stats 등)처럼 뷰를 아예 두지 않는다. 텍스트를
// 비트맵으로 한 번 렌더링해 button.image에 넣고, 바뀔 때만 교체한다.
// flip 전환(push)과 scroll 움직임은 비트맵 크롭 오프셋으로 재현하므로
// 보이는 모습은 이전과 같다. flip은 전환 0.35초 동안만, scroll은 설정
// 프레임률만큼만 이미지를 교체한다.
final class MenuTickerRenderer {
    private weak var button: NSStatusBarButton?
    let width: CGFloat
    private let height: CGFloat
    private var appearanceObservation: NSKeyValueObservation?
    // 마지막으로 비트맵에 반영한 메뉴바 밝기. effectiveAppearance KVO는
    // 밝기가 실제로 안 바뀌어도 초당 12회 이상 발화할 수 있어(perf.log
    // 실측 menuRender 12.75/s), dark/light가 바뀐 경우에만 재렌더한다.
    private var lastIsDarkAppearance: Bool?

    // flip 상태
    private var flipItems: [String] = []
    private var flipIndex = 0
    private var flipTimer: Timer?
    private var flipAnimTimer: Timer?
    private var flipCount = 1
    private var flipFontSize: Double = 11
    private var flipYOffset: Double = 0
    private var flipInterval: Double = 10
    private var flipFrameRate = 30
    private var currentFlipText = ""
    // flip 전환 프레임 상태: 벽시계 진행률이 아니라 고정 프레임 스텝으로
    // 움직인다. 타이머가 늦게 깨도 프레임 간격이 일정해 깜빡임/점프가 없다.
    private var flipAnimStack: NSBitmapImageRep?
    private var flipAnimOldText = ""
    private var flipAnimNewText = ""
    private var flipAnimFrame = 0
    private var flipAnimSteps = 1
    private var pendingFlipText: String?
    private var flipAppearanceDirty = false

    // scroll 상태
    private var scrollTimer: Timer?
    private var scrollRep: NSBitmapImageRep?
    private var scrollUnitWidth: CGFloat = 0  // 한 바퀴 너비 (텍스트 반복 단위)
    private var scrollOffset: CGFloat = 0
    private var scrollTitles: [String] = []
    private var scrollSpeed: Double = 0
    private var scrollFontSize: Double = 0
    private var scrollYOffset: Double = 0
    private var scrollFrameRate = 30
    private var lastScrollText = ""

    private var lastImageSignature = ""

    init(button: NSStatusBarButton, width: CGFloat) {
        self.button = button
        self.width = width
        let buttonHeight = button.bounds.height
        self.height = buttonHeight > 0 ? buttonHeight : NSStatusBar.system.thickness
        self.lastIsDarkAppearance = Self.isDark(button.effectiveAppearance)
        // 메뉴바 밝기(다크/라이트)가 바뀌면 글자 색을 다시 입힌다.
        appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            self?.rerenderForAppearance()
        }
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private var scale: CGFloat {
        button?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    // MARK: - 비트맵 렌더링

    // 텍스트 한 줄을 투명 배경 비트맵으로 그린다. 너비를 주면 그 너비로,
    // 안 주면 텍스트 너비 그대로 만든다.
    private func renderText(_ text: String, fontSize: Double, yOffset: Double,
                            alignment: NSTextAlignment, fixedWidth: CGFloat?) -> NSBitmapImageRep? {
        let font = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byClipping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let w = fixedWidth ?? ceil(textSize.width)
        guard w > 0, height > 0 else { return nil }
        let s = scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(w * s)), pixelsHigh: Int(ceil(height * s)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: w, height: height)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.cgContext.scaleBy(x: s, y: s)
            let draw = {
                let y = (self.height - textSize.height) / 2 + CGFloat(yOffset)
                (text as NSString).draw(
                    in: NSRect(x: 0, y: y, width: w, height: textSize.height),
                    withAttributes: attrs)
            }
            if let appearance = button?.effectiveAppearance {
                appearance.performAsCurrentDrawingAppearance(draw)
            } else {
                draw()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    // 비트맵의 일부(크롭)를 button.image로 넣는다. 같은 서명이면 생략한다.
    private func setImage(rep: NSBitmapImageRep, cropX: CGFloat, cropY: CGFloat, signature: String) {
        guard signature != lastImageSignature else { return }
        let s = scale
        // 크롭 좌표를 픽셀 격자에 맞춘다. 소수 픽셀 크롭은 프레임마다
        // 이미지 픽셀 크기가 1px씩 달라져 메뉴바에서 깜빡여 보인다.
        let crop = CGRect(x: (cropX * s).rounded(), y: (cropY * s).rounded(),
                          width: (width * s).rounded(), height: (height * s).rounded())
        guard let cg = rep.cgImage?.cropping(to: crop) else { return }
        let image = NSImage(cgImage: cg, size: NSSize(width: width, height: height))
        image.isTemplate = false
        button?.image = image
        lastImageSignature = signature
    }

    private func rerenderForAppearance() {
        guard let button = button else { return }
        let isDark = Self.isDark(button.effectiveAppearance)
        guard isDark != lastIsDarkAppearance else { return }
        lastIsDarkAppearance = isDark
        if flipAnimTimer != nil, let stack = renderFlipStack(oldText: flipAnimOldText,
                                                             newText: flipAnimNewText) {
            // 전환 중 밝기가 바뀌어도 정적 이미지로 덮지 않는다 (깜빡임 원인).
            // 스택만 새 밝기로 다시 굽고 현재 프레임부터 이어 간다.
            flipAnimStack = stack
            flipAppearanceDirty = true
            lastImageSignature = ""
            showFlipFrame()
            return
        }
        lastImageSignature = ""
        if scrollTimer != nil, !lastScrollText.isEmpty {
            // scroll 비트맵을 새 밝기로 다시 굽고 위상은 유지한다.
            let text = lastScrollText
            lastScrollText = ""
            startScroll(text: text, speed: scrollSpeed, fontSize: scrollFontSize,
                        yOffset: scrollYOffset, frameRate: scrollFrameRate)
        } else if !currentFlipText.isEmpty {
            if let rep = renderText(currentFlipText, fontSize: flipFontSize,
                                    yOffset: flipYOffset, alignment: .center, fixedWidth: width) {
                setImage(rep: rep, cropX: 0, cropY: 0,
                         signature: "flip|\(currentFlipText)|\(flipFontSize)|\(flipYOffset)")
            }
        }
    }

    // MARK: - flip 방식

    func startFlip(items: [String], count: Int, fontSize: Double, interval: Double,
                   yOffset: Double = 0, frameRate: Int = 30) {
        let normalizedInterval = max(0.5, interval)
        let normalizedRate = frameRate >= 60 ? 60 : 30
        if flipTimer != nil, !currentFlipText.isEmpty {
            // 이미 돌고 있으면 종목 구성이 바뀌어도 처음부터 다시 시작하지
            // 않는다. 예전에는 구성이 바뀌면 flipIndex와 현재 텍스트를
            // 리셋하고 애니메이션 없이 즉시 교체해서, 어떤 때는 모션 없이
            // 종목만 바뀌어 보였다. 값/구성은 다음 flip부터 반영하고,
            // 전환은 항상 같은 push 모션으로 일관되게 일어난다.
            let paramsChanged = count != flipCount || fontSize != flipFontSize
                || yOffset != flipYOffset
            flipItems = items
            flipCount = count
            flipFontSize = fontSize
            flipYOffset = yOffset
            flipFrameRate = normalizedRate
            if items.isEmpty {
                flipIndex = 0
            } else if flipIndex >= items.count {
                flipIndex %= items.count
            }
            if normalizedInterval != flipInterval {
                flipInterval = normalizedInterval
                scheduleFlipTimer()
            }
            if paramsChanged, flipAnimTimer == nil,
               let rep = renderText(currentFlipText, fontSize: flipFontSize,
                                    yOffset: flipYOffset, alignment: .center,
                                    fixedWidth: width) {
                lastImageSignature = ""
                setImage(rep: rep, cropX: 0, cropY: 0,
                         signature: "flip|\(currentFlipText)|\(flipFontSize)|\(flipYOffset)")
            }
            return
        }
        stopScroll()
        flipItems = items
        flipIndex = 0
        flipCount = count
        flipFontSize = fontSize
        flipYOffset = yOffset
        flipInterval = normalizedInterval
        flipFrameRate = normalizedRate
        currentFlipText = ""
        pendingFlipText = nil
        showFlip(animated: false)
        scheduleFlipTimer()
    }

    private func scheduleFlipTimer() {
        flipTimer?.invalidate()
        let timer = Timer(timeInterval: flipInterval, repeats: true) { [weak self] _ in
            self?.showFlip(animated: true)
        }
        // 전환 시작이 최대 50ms 늦어질 수 있는 수준까지만 허용 (모션 영향 최소)
        timer.tolerance = min(0.05, flipInterval * 0.02)
        flipTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func showFlip(animated: Bool) {
        guard !flipItems.isEmpty else { return }
        var parts: [String] = []
        for i in 0..<flipCount {
            parts.append(flipItems[(flipIndex + i) % flipItems.count])
        }
        let text = parts.joined(separator: "   ")
        flipIndex = (flipIndex + flipCount) % flipItems.count
        if flipAnimTimer != nil {
            // 전환 중 다음 flip이 오면 끊지 않고 큐에 넣는다. 현재 전환이
            // 끝난 뒤 같은 모션으로 이어서 넘어간다.
            if text != flipAnimNewText { pendingFlipText = text }
            return
        }
        let oldText = currentFlipText
        currentFlipText = text
        guard animated, !oldText.isEmpty else {
            if let rep = renderText(text, fontSize: flipFontSize, yOffset: flipYOffset,
                                    alignment: .center, fixedWidth: width) {
                setImage(rep: rep, cropX: 0, cropY: 0,
                         signature: "flip|\(text)|\(flipFontSize)|\(flipYOffset)")
            }
            return
        }
        if oldText == text {
            // 표시 내용이 그대로면 이미지 교체 자체를 하지 않는다 (깜빡임 방지)
            return
        }
        startFlipTransition(oldText: oldText, newText: text)
    }

    // CATransition push(.fromTop, 0.35초) 재현. 두 줄을 한 비트맵에 쌓아
    // 크롭 창을 옮기되, 벽시계 진행률이 아니라 고정 프레임 스텝으로
    // 움직인다. 타이머가 늦게 깨도 한 프레임씩만 전진하므로 프레임 간격이
    // 일정하고, 첫 프레임 점프나 마지막 정적 이미지 재교체 깜빡임이 없다.
    private func startFlipTransition(oldText: String, newText: String) {
        guard let stack = renderFlipStack(oldText: oldText, newText: newText) else {
            if let rep = renderText(newText, fontSize: flipFontSize, yOffset: flipYOffset,
                                    alignment: .center, fixedWidth: width) {
                setImage(rep: rep, cropX: 0, cropY: 0,
                         signature: "flip|\(newText)|\(flipFontSize)|\(flipYOffset)")
            }
            return
        }
        flipAnimStack = stack
        flipAnimOldText = oldText
        flipAnimNewText = newText
        flipAnimFrame = 0
        flipAnimSteps = max(1, Int((0.35 * Double(flipFrameRate)).rounded()))
        flipAppearanceDirty = false
        flipAnimTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / Double(flipFrameRate), repeats: true) { [weak self] _ in
            self?.advanceFlipFrame()
        }
        // 프레임 간격의 10% 이내(최대 3ms)만 허용해 전환 속도는 그대로 둔다
        timer.tolerance = min(0.003, 0.1 / Double(flipFrameRate))
        flipAnimTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func advanceFlipFrame() {
        flipAnimFrame += 1
        showFlipFrame()
        if flipAnimFrame >= flipAnimSteps {
            flipAnimTimer?.invalidate()
            flipAnimTimer = nil
            let finishedText = flipAnimNewText
            flipAnimStack = nil
            if flipAppearanceDirty {
                flipAppearanceDirty = false
                lastImageSignature = ""
                if let rep = renderText(finishedText, fontSize: flipFontSize,
                                        yOffset: flipYOffset, alignment: .center,
                                        fixedWidth: width) {
                    setImage(rep: rep, cropX: 0, cropY: 0,
                             signature: "flip|\(finishedText)|\(flipFontSize)|\(flipYOffset)")
                }
            } else {
                // 마지막 프레임 크롭이 정적 이미지와 픽셀 단위로 같으므로
                // 다시 교체하지 않는다. 서명만 정적 상태로 맞춘다.
                lastImageSignature = "flip|\(finishedText)|\(flipFontSize)|\(flipYOffset)"
            }
            if let pending = pendingFlipText {
                pendingFlipText = nil
                if pending != currentFlipText {
                    let oldText = currentFlipText
                    currentFlipText = pending
                    startFlipTransition(oldText: oldText, newText: pending)
                }
            }
        }
    }

    private func showFlipFrame() {
        guard let stack = flipAnimStack else { return }
        let progress = CGFloat(flipAnimFrame) / CGFloat(flipAnimSteps)
        // CGImage 크롭 좌표는 왼쪽 위 원점: 새 텍스트가 위쪽 절반에 있다.
        let cropY = height * (1 - progress)
        setImage(rep: stack, cropX: 0, cropY: cropY,
                 signature: "flipAnim|\(flipAnimOldText)|\(flipAnimNewText)|\(flipAnimFrame)/\(flipAnimSteps)")
    }

    // 옛 텍스트(아래 절반) + 새 텍스트(위 절반)를 한 비트맵에 쌓는다.
    private func renderFlipStack(oldText: String, newText: String) -> NSBitmapImageRep? {
        let font = NSFont.monospacedSystemFont(ofSize: CGFloat(flipFontSize), weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let textHeight = (newText as NSString).size(withAttributes: attrs).height
        let s = scale
        let totalHeight = height * 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(width * s)), pixelsHigh: Int(ceil(totalHeight * s)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: width, height: totalHeight)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.cgContext.scaleBy(x: s, y: s)
            let draw = {
                // 그리기 좌표는 왼쪽 아래 원점: 옛 텍스트 아래, 새 텍스트 위.
                let baseY = (self.height - textHeight) / 2 + CGFloat(self.flipYOffset)
                (oldText as NSString).draw(
                    in: NSRect(x: 0, y: baseY, width: self.width, height: textHeight),
                    withAttributes: attrs)
                (newText as NSString).draw(
                    in: NSRect(x: 0, y: baseY + self.height, width: self.width, height: textHeight),
                    withAttributes: attrs)
            }
            if let appearance = button?.effectiveAppearance {
                appearance.performAsCurrentDrawingAppearance(draw)
            } else {
                draw()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    // MARK: - scroll 방식

    func setFrameRate(_ fps: Int) {
        let normalized = fps >= 60 ? 60 : 30
        flipFrameRate = normalized
        guard normalized != scrollFrameRate else { return }
        guard !lastScrollText.isEmpty else { scrollFrameRate = normalized; return }
        startScroll(text: lastScrollText, speed: scrollSpeed,
                    fontSize: scrollFontSize, yOffset: scrollYOffset, frameRate: normalized)
    }

    func startScroll(text: String, speed: Double, fontSize: Double, yOffset: Double = 0, frameRate: Int = 30) {
        let normalized = frameRate >= 60 ? 60 : 30
        // 완전히 같은 호출이면 아무것도 하지 않는다 (플러시마다 재시작 방지)
        if text == lastScrollText && speed == scrollSpeed && fontSize == scrollFontSize
            && yOffset == scrollYOffset && normalized == scrollFrameRate
            && scrollTimer != nil {
            return
        }
        flipTimer?.invalidate()
        flipTimer = nil
        flipAnimTimer?.invalidate()
        flipAnimTimer = nil
        flipAnimStack = nil
        pendingFlipText = nil
        currentFlipText = ""

        let titles = text.components(separatedBy: " ").filter { !$0.isEmpty && !$0.contains("%") }
        // 종목 구성이 같고 숫자만 바뀐 경우 위상(스크롤 위치)을 유지한다.
        let keepPhase = titles == scrollTitles && scrollUnitWidth > 0
            && speed == scrollSpeed && fontSize == scrollFontSize && yOffset == scrollYOffset
        if !keepPhase { scrollOffset = 0 }

        // 텍스트를 메뉴 너비 이상이 될 때까지 반복한 단위를 두 벌 이어 붙인
        // 비트맵을 굽고, 크롭 창만 옮겨 무한 스크롤을 만든다.
        let font = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        let unitTextWidth = (text as NSString).size(withAttributes: [.font: font]).width
        guard unitTextWidth > 0 else { return }
        var unit = text
        while (unit as NSString).size(withAttributes: [.font: font]).width < width {
            unit += text
        }
        let unitWidth = ceil((unit as NSString).size(withAttributes: [.font: font]).width)
        guard let rep = renderText(unit + unit, fontSize: fontSize, yOffset: yOffset,
                                   alignment: .left, fixedWidth: unitWidth * 2) else { return }
        scrollRep = rep
        scrollUnitWidth = unitWidth
        if scrollOffset >= unitWidth { scrollOffset = scrollOffset.truncatingRemainder(dividingBy: unitWidth) }
        scrollTitles = titles
        scrollSpeed = speed
        scrollFontSize = fontSize
        scrollYOffset = yOffset
        scrollFrameRate = normalized
        lastScrollText = text
        lastImageSignature = ""
        showScrollFrame()
        scrollTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / Double(normalized), repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.scrollOffset += CGFloat(self.scrollSpeed) / CGFloat(self.scrollFrameRate)
            if self.scrollOffset >= self.scrollUnitWidth {
                self.scrollOffset -= self.scrollUnitWidth
            }
            self.showScrollFrame()
        }
        scrollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func showScrollFrame() {
        guard let rep = scrollRep else { return }
        setImage(rep: rep, cropX: scrollOffset, cropY: 0,
                 signature: "scroll|\(lastScrollText)|\(scrollOffset)")
    }

    private func stopScroll() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        scrollRep = nil
        scrollUnitWidth = 0
        scrollOffset = 0
        scrollTitles = []
        lastScrollText = ""
    }

    deinit {
        flipTimer?.invalidate()
        flipAnimTimer?.invalidate()
        scrollTimer?.invalidate()
        appearanceObservation?.invalidate()
    }

    func stop() {
        flipTimer?.invalidate()
        flipTimer = nil
        flipAnimTimer?.invalidate()
        flipAnimTimer = nil
        flipAnimStack = nil
        pendingFlipText = nil
        currentFlipText = ""
        stopScroll()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        lastImageSignature = ""
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, NSTextFieldDelegate, NSMenuDelegate, NSWindowDelegate {
    var menuFlashTimer: Timer?
    var menuTickerTimer: Timer?
    var menuTicker: MenuTickerRenderer?
    var menuTickerText = ""
    var menuTickerOffset = 0
    var menuFlashOn = false
    // 시세 데이터 경로는 전부 Swift 한 곳으로 모았다 (2단계 통합).
    // 웹소켓+폴링+폴백+감시 루프+종목 매핑+메뉴 티커+진단을 Swift 시세
    // 저장소가 담당하고, JS에는 window.__extUpdates([...])로 렌더 데이터만
    // 밀어 넣는다. JS에서 Swift로 오는 메시지는 알림(alert)뿐이다.
    // 웹소켓 JSON 파싱 전용 직렬 큐. 파싱은 메인 스레드 밖에서 하고,
    // 시세 저장소 반영만 메인 큐에서 한다 (화면 그리기와 겹치지 않음).
    let wsParseQueue = DispatchQueue(label: "DockTickerTape.wsParse", qos: .utility)
    var wsTasks: [String: URLSessionWebSocketTask] = [:]
    var wsRetry: [String: Int] = [:]
    var wsPingTimers: [String: Timer] = [:]
    var wsReconnectTimers: [String: Timer] = [:]
    var wsGeneration = 0
    var wsSignature = ""
    var wsSubscribedKeys = Set<String>()
    var bybitWSCache: [String: [String: Any]] = [:]
    // ---- Swift 시세 저장소 ----
    struct Quote {
        var key: String
        var pro: String
        var price: Double
        var pct: Double
        var source: String
        var mode: String  // live(웹소켓) / polling(폴링)
        var at: Date
    }
    struct QuoteJob {
        var symbol: Symbol
        var key: String
        var source: String
        var ticker: String?
        var perp: Bool  // .P/.F 종목은 선물, 아니면 현물 (소스가 바뀌어도 유지)
    }
    struct SourceDiag {
        var lastAt: Date? = nil
        var lastLiveAt: Date? = nil
        var lastPollAt: Date? = nil
        var lastAttemptAt: Date? = nil
        var lastSuccessAt: Date? = nil
        var lastErrorAt: Date? = nil
    }
    var quoteStore: [String: Quote] = [:]
    var quoteJobs: [QuoteJob] = []
    var quoteKeyError: [String: (source: String, at: Date)] = [:]
    var sourceDiag: [String: SourceDiag] = [:]
    var lastDataAt: Date? = nil
    var pendingQuotes: [String: Quote] = [:]
    // 웹소켓 수신 합치기: 메시지마다 메인 큐를 깨우지 않는다. 파싱 큐에서
    // 종목별 최신값만 모아 두고, 플러시 타이머(초당 2회/5회)가 한 번에 가져간다.
    // Bybit/OKX/Upbit은 종목당 초당 여러 번 푸시할 수 있어 메시지마다
    // 메인 디스패치+저장소 반영을 하면 그 자체로 CPU가 쌓인다.
    let wsPendingLock = NSLock()
    var wsPending: [String: Quote] = [:]
    var wsFlushScheduled = false
    var wsParseBacklog = 0
    var pendingQuoteErrors: [String: String] = [:]  // key -> source
    var quoteFlushTimer: Timer?
    var pollTimer: Timer?
    var watchdogTimer: Timer?
    var diagTimer: Timer?
    var refreshingQuotes = false
    var refreshStartedAt = Date.distantPast
    // 폴링 세대: 설정이 바뀌면 올려서 옛 설정 응답을 버린다 (웹소켓 세대와 별개)
    var pollGeneration = 0
    // Yahoo 비일시 실패(404 등) 티커 네거티브 캐시: 만료 전까지 재요청하지 않는다
    var yahooNegativeCache: [String: Date] = [:]
    var dataSignature = ""
    var dataPageStartedAt = Date()
    var menuPercentSignature = ""
    var lastMenuTickerUpdateAt = Date.distantPast
    var lastCoinFallbackAt = Date.distantPast


    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "alert", let body = message.body as? [String: Any] else { return }
        if (body["notify"] as? Bool) == true {
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
            let content = UNMutableNotificationContent()
            content.title = body["title"] as? String ?? "Ticker Alert"
            content.body = body["body"] as? String ?? ""
            content.sound = .default
            let req = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content, trigger: nil)
            center.add(req)
        }
        if (body["menuFlash"] as? Bool) == true {
            menuFlashTimer?.invalidate()
            var count = 0
            menuFlashTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] t in
                guard let self = self else { t.invalidate(); return }
                count += 1
                self.menuFlashOn.toggle()
                self.statusItem.button?.contentTintColor = self.menuFlashOn ? .systemYellow : nil
                if count >= 20 {
                    t.invalidate()
                    self.statusItem.button?.contentTintColor = nil
                }
            }
        }
    }

    var window: NSWindow!
    var webView: WKWebView!
    var statusItem: NSStatusItem!
    var launchAtLoginItem: NSMenuItem?
    var editorWindow: NSWindow?
    var leftView: NSTextView!
    var speedLeftField: NSTextField!
    var speedRow1Field: NSTextField!
    var speedRow2Field: NSTextField!
    var heightField: NSTextField!
    var brightnessField: NSTextField!
    var bgOpacityField: NSTextField!
    var bgColorWell: NSColorWell!
    var offsetLeftField: NSTextField!
    var offsetRow1Field: NSTextField!
    var offsetRow2Field: NSTextField!
    var widthRow1Field: NSTextField!
    var widthRow2Field: NSTextField!
    var logoLeftCheck: NSButton!
    var logoRow1Check: NSButton!
    var logoRow2Check: NSButton!
    var logoSizeLeftField: NSTextField!
    var logoSizeRow1Field: NSTextField!
    var logoSizeRow2Field: NSTextField!
    var fontSizeLeftField: NSTextField!
    var fontSizeRow1Field: NSTextField!
    var fontSizeRow2Field: NSTextField!
    var gapLeftField: NSTextField!
    var gapRow1Field: NSTextField!
    var gapRow2Field: NSTextField!
    var srcLeftCheck: NSButton!
    var srcRow1Check: NSButton!
    var srcRow2Check: NSButton!
    var leftLayoutPopup: NSPopUpButton!
    var alertCheck: NSButton!
    var tickerUpField: NSTextField!
    var tickerDownField: NSTextField!
    var badgeUpField: NSTextField!
    var badgeDownField: NSTextField!
    var alertDurationField: NSTextField!
    var alertSpeedField: NSTextField!
    var tickerFlashDurationField: NSTextField!
    var badgeCheck: NSButton!
    var badgeSpeedField: NSTextField!
    var badgeLeftCheck: NSButton!
    var badgeRow1Check: NSButton!
    var badgeRow2Check: NSButton!
    var upColorWell: NSColorWell!
    var flashUpWell: NSColorWell!
    var flashDownWell: NSColorWell!
    var editorRightScroll: NSScrollView?
    var downColorWell: NSColorWell!
    var sectionFlashCheck: NSButton!
    var notifyCheck: NSButton!
    var menuFlashCheck: NSButton!
    var borderGlowCheck: NSButton!
    var sectionFlashSmoothCheck: NSButton!
    var menuModePopup: NSPopUpButton!
    var menuSymbolsView: NSTextView!
    var menuWidthField: NSTextField!
    var menuSpeedField: NSTextField!
    var menuFontField: NSTextField!
    var menuSpacingField: NSTextField!
    var menuStylePopup: NSPopUpButton!
    var menuFlipPopup: NSPopUpButton!
    var menuYField: NSTextField!
    var languagePopup: NSPopUpButton!
    var dataSourcePopup: NSPopUpButton!
    var badgeSizeField: NSTextField!
    var badgeXLeftUpField: NSTextField!
    var badgeYLeftUpField: NSTextField!
    var badgeXLeftDownField: NSTextField!
    var badgeYLeftDownField: NSTextField!
    var badgeXRow1UpField: NSTextField!
    var badgeYRow1UpField: NSTextField!
    var badgeXRow1DownField: NSTextField!
    var badgeYRow1DownField: NSTextField!
    var badgeXRow2UpField: NSTextField!
    var badgeYRow2UpField: NSTextField!
    var badgeXRow2DownField: NSTextField!
    var badgeYRow2DownField: NSTextField!
    var badgeOpacityField: NSTextField!
    var badgePositionLinkCheck: NSButton!
    var textUpWell: NSColorWell!
    var textDownWell: NSColorWell!
    var badgeIdleCheck: NSButton!
    var badgeIdleTextField: NSTextField!
    var badgeIdleBlinkCheck: NSButton!
    var badgeIdleBlinkSpeedField: NSTextField!
    var idleColorWell: NSColorWell!
    var idleTextWell: NSColorWell!
    var row1View: NSTextView!
    var row2View: NSTextView!
    var searchField: NSSearchField!
    var searchSectionPopup: NSPopUpButton!
    var searchResultsTable: NSTableView!
    var searchStatusLabel: NSTextField!
    var searchResults: [(line: String, display: String)] = []
    // 검색용 심볼 목록 캐시 (소스별, 10분): 검색할 때마다 전체 목록을 새로 받지 않는다
    var searchListCache: [String: (at: Date, obj: Any)] = [:]
    let searchCacheLock = NSLock()
    var optFrameRateLeftPopup: NSPopUpButton!
    var optFrameRateRow1Popup: NSPopUpButton!
    var optFrameRateRow2Popup: NSPopUpButton!
    var optFrameRateMenuPopup: NSPopUpButton!
    var optNoShadowCheck: NSButton!
    var optNoFilterCheck: NSButton!
    var optPriceUpdatePopup: NSPopUpButton!
    var optOpaqueBgCheck: NSButton!
    var optStopBadgeBlinkCheck: NSButton!
    var refreshIntervalField: NSTextField!
    var alertCooldownField: NSTextField!
    var presetPopup: NSPopUpButton!
    var presetNameField: NSTextField!
    var presetStatusLabel: NSTextField!
    var layoutModePopup: NSPopUpButton!
    var tickerPositionPopup: NSPopUpButton!
    var currentPresetName: String? = nil  // 마지막으로 불러오거나 저장한 프리셋 ("현재 프리셋에 저장" 대상)
    var diagnosticsLabel: NSTextField!
    var diagnosticsHeightConstraint: NSLayoutConstraint?
    var srcLiveColorWell: NSColorWell!
    var srcPollingColorWell: NSColorWell!
    var srcWaitingColorWell: NSColorWell!
    var srcStaleColorWell: NSColorWell!
    var lastDiagnosticsText = ""

    var configRecoveryAttempted = false
    var cachedConfig: Config? = nil
    var configBackupURL: URL { configURL.appendingPathExtension("bak") }
    var configURL: URL {
        TickerTapeSupportDir.url.appendingPathComponent("symbols.json")
    }

    func loadConfig() -> Config {
        if let cached = cachedConfig { return cached }
        if let data = try? Data(contentsOf: configURL),
           let cfg = try? JSONDecoder().decode(Config.self, from: data) {
            cachedConfig = cfg
            return cfg
        }
        // 본 파일이 깨졌으면 백업에서 복구 (프리셋 포함). 조용히 기본값으로 덮지 않는다.
        if FileManager.default.fileExists(atPath: configURL.path) {
            if let data = try? Data(contentsOf: configBackupURL),
               let cfg = try? JSONDecoder().decode(Config.self, from: data) {
                if !configRecoveryAttempted {
                    configRecoveryAttempted = true
                    try? data.write(to: configURL, options: [.atomic])
                }
                cachedConfig = cfg
                return cfg
            }
            // 백업까지 깨졌으면 깨진 파일을 보존해 두고 기본값 사용 (다음 저장이 원본을 지우지 않음)
            if !configRecoveryAttempted {
                configRecoveryAttempted = true
                let stamp = Int(Date().timeIntervalSince1970)
                let corrupt = configURL.deletingLastPathComponent()
                    .appendingPathComponent("symbols.json.corrupt-\(stamp)")
                try? FileManager.default.copyItem(at: configURL, to: corrupt)
            }
        } else if let data = try? Data(contentsOf: configBackupURL),
                  let cfg = try? JSONDecoder().decode(Config.self, from: data) {
            // 본 파일만 사라진 경우도 백업에서 복구
            if !configRecoveryAttempted {
                configRecoveryAttempted = true
                try? data.write(to: configURL, options: [.atomic])
            }
            cachedConfig = cfg
            return cfg
        }
        var fallback = (try? JSONDecoder().decode(Config.self, from: Data(defaultConfigJSON.utf8)))
            ?? Config(left: [], row1: [], row2: [])
        // 기본 목록에서 빗썸 항목 제거 (실제 데이터는 Upbit라 오표시 방지)
        fallback.left = fallback.left.filter { !$0.proName.uppercased().hasPrefix("BITHUMB:") }
        fallback.row1 = fallback.row1.filter { !$0.proName.uppercased().hasPrefix("BITHUMB:") }
        fallback.row2 = fallback.row2.filter { !$0.proName.uppercased().hasPrefix("BITHUMB:") }
        fallback.sanitized()
        cachedConfig = fallback
        return fallback
    }

    func saveConfig(_ cfg: Config) {
        var clean = cfg
        clean.sanitized()
        cachedConfig = clean
        guard let data = try? JSONEncoder().encode(clean) else { return }
        // 원자적 저장: 쓰는 도중 죽어도 기존 파일이 깨지지 않는다. 백업도 함께 갱신.
        try? data.write(to: configURL, options: [.atomic])
        try? data.write(to: configBackupURL, options: [.atomic])
    }

    func dockHeight() -> CGFloat {
        guard let screen = NSScreen.main else { return 64 }
        let inset = screen.visibleFrame.minY - screen.frame.minY
        let base = inset > 20 ? inset : 64
        return max(30, base + CGFloat(loadConfig().heightAdjust))
    }

    // 티커 창 프레임: 아래는 화면 맨 아래(독 영역), 위는 메뉴바 바로 아래에 붙인다.
    // 높이는 위치와 무관하게 같은 값을 써서 위/아래를 바꿔도 크기가 변하지 않는다.
    func tickerWindowFrame(on screen: NSScreen) -> NSRect {
        let h = dockHeight()
        let y = loadConfig().tickerPosition == "top"
            ? screen.visibleFrame.maxY - h
            : screen.frame.minY
        return NSRect(x: screen.frame.minX, y: y,
                      width: screen.frame.width, height: h)
    }

    // 창만 옮긴다 (렌더러 재로드 없음: 티커 진행 위치가 끊기지 않는다).
    func applyTickerWindowFrame() {
        guard window != nil, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let newFrame = tickerWindowFrame(on: screen)
        guard newFrame != window.frame else { return }
        window.setFrame(newFrame, display: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 다른 버전이 켜져 있으면 먼저 종료시킨다 (설정 읽기 전)
        SingleInstanceGuard.terminateOtherInstances()
        appLanguage = loadConfig().language
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let frame = tickerWindowFrame(on: screen)

        window = NSWindow(contentRect: frame, styleMask: [.borderless],
                          backing: .buffered, defer: false)
        // 저사양 최적화(배경 불투명)가 켜져 있으면 투명 합성을 피한다
        let launchCfg = loadConfig()
        window.isOpaque = launchCfg.optOpaqueBackground
        window.backgroundColor = launchCfg.optOpaqueBackground
            ? (NSColor(hex: safeColor(launchCfg.bgColor, fallback: "#000000")) ?? .black)
            : .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isReleasedWhenClosed = false

        let webConfig = WKWebViewConfiguration()
        // JS -> Swift 메시지는 알림(alert) 하나뿐이다. 시세는 Swift가 수집해
        // evaluateJavaScript(__extUpdates)로만 내려보낸다.
        webConfig.userContentController.add(self, name: "alert")
        webView = WKWebView(frame: NSRect(origin: .zero, size: frame.size),
                            configuration: webConfig)
        webView.setValue(false, forKey: "drawsBackground")
        webView.autoresizingMask = [.width, .height]
        window.contentView = webView
        loadTicker()
        window.orderFrontRegardless()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let img = NSImage(contentsOfFile: Bundle.main.path(forResource: "MenuIcon", ofType: "png") ?? "") ?? NSImage(systemSymbolName: "chart.line.uptrend.xyaxis",
                             accessibilityDescription: "Dock TickerTape (WebView)") {
            img.isTemplate = true
            statusItem.button?.image = img.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 15.3, weight: .bold))
        } else {
            statusItem.button?.title = "T"
        }
        let menu = NSMenu()
        let header = NSMenuItem(title: "Dock TickerTape (WebView)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: T("Settings…"), action: #selector(openEditor), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: T("Refresh"), action: #selector(reload), keyEquivalent: "r"))
        menu.addItem(NSMenuItem.separator())
        let launchItem = NSMenuItem(title: T("Launch at Login"), action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        launchAtLoginItem = launchItem
        menu.addItem(launchItem)
        menu.addItem(NSMenuItem(title: T("About Dock TickerTape (WebView)"), action: #selector(showAbout), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: T("Quit Dock TickerTape (WebView)"), action: #selector(quit), keyEquivalent: "q"))
        menu.delegate = self
        refreshLaunchAtLoginItem()
        statusItem.menu = menu

        updateMenuTicker()
        // 진단 타이머는 설정창이 열려 있을 때만 돌린다 (startDiagTimer/stopDiagTimer)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func resolvedLogo(_ raw: String?) -> String? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") {
            return raw
        }
        var path = raw
        if lower.hasPrefix("file://"), let url = URL(string: raw) { path = url.path }
        path = (path as NSString).expandingTildeInPath
        // 읽기 전에 확장자와 파일 크기를 먼저 확인한다. 큰 파일을 전부
        // 메모리에 올린 뒤에야 거르는 일이 없도록 하기 위해서다.
        let ext = (path as NSString).pathExtension.lowercased()
        let mime: String
        switch ext {
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "gif": mime = "image/gif"
        case "webp": mime = "image/webp"
        case "svg": mime = "image/svg+xml"
        default: return nil
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        guard let size = attrs?[.size] as? NSNumber, size.int64Value <= 2_000_000,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              data.count <= 2_000_000 else { return nil }
        return "data:\(mime);base64," + data.base64EncodedString()
    }
    func jsonString(_ symbols: [Symbol], _ cfg: Config) -> String {
        let resolved: [RenderSymbol] = symbols.map { s in
            let src = effectiveSource(s, cfg)
            let ex = parsePro(s.proName).ex
            let label = ex == "BITHUMB" ? "BITHUMB\u{2192}UPBIT" : src.uppercased()
            let logo = resolvedLogo(s.logo) ?? builtinLogoURL(s)
            return RenderSymbol(proName: s.proName, title: s.title, logo: logo,
                                key: s.proName + "|" + src, srcLabel: label)
        }
        guard let data = try? JSONEncoder().encode(resolved) else { return "[]" }
        // <script> 안에 박히므로 </script> 등 특수 태그가 화면을 깨지 않게 이스케이프
        return (String(data: data, encoding: .utf8) ?? "[]")
            .replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "<!--", with: "<\\!--")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
    func safeColor(_ raw: String, fallback: String) -> String {
        let ok = raw.range(of: "^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$", options: .regularExpression) != nil
        return ok ? raw : fallback
    }
    func backgroundRGBA(_ cfg: Config) -> String {
        let color = NSColor(hex: safeColor(cfg.bgColor, fallback: "#000000")) ?? .black
        let c = color.usingColorSpace(.sRGB) ?? color
        // 배경 불투명 최적화가 켜지면 배경 투명도 설정과 무관하게 알파 1로 그린다
        let alpha = cfg.optOpaqueBackground
            ? 1.0
            : min(1, max(0, cfg.bgOpacity)) * Double(c.alphaComponent)
        return String(format: "rgba(%d,%d,%d,%.3f)", locale: Locale(identifier: "en_US_POSIX"),
                      Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()),
                      Int((c.blueComponent * 255).rounded()), alpha)
    }
    func safeSource(_ raw: String) -> String {
        let allowed = ["auto", "binance", "bybit", "okx", "upbit", "yahoo"]
        let v = raw.lowercased()
        return allowed.contains(v) ? v : "auto"
    }

    func updateMenuTicker() {
        menuTickerTimer?.invalidate()
        let cfg = loadConfig()
        guard cfg.menuTicker else {
            menuTicker?.stop()
            menuTicker = nil
            statusItem.view = nil
            statusItem.length = NSStatusItem.squareLength
            statusItem.button?.title = ""
            if let path = Bundle.main.path(forResource: "MenuIcon", ofType: "png"),
               let img = NSImage(contentsOfFile: path) {
                img.size = NSSize(width: 18, height: 18)
                img.isTemplate = false
                statusItem.button?.image = img
            }
            return
        }
        statusItem.length = CGFloat(max(80, cfg.menuWidth))
        // 커스텀 뷰를 버튼에 얹지 않는다. 텍스트를 비트맵으로 렌더링해
        // button.image로만 표시한다. 클릭/메뉴는 상태바 버튼이 받는다.
        menuTicker?.stop()
        menuTicker = nil
        statusItem.view = nil
        statusItem.button?.image = nil
        statusItem.button?.title = ""
        statusItem.button?.imagePosition = .imageOnly
        guard let button = statusItem.button else { return }
        let renderer = MenuTickerRenderer(button: button, width: CGFloat(max(80, cfg.menuWidth)))
        menuTicker = renderer
        let symbols = cfg.menuSymbols.isEmpty ? (cfg.row1 + cfg.left) : parse(cfg.menuSymbols)
        menuTickerText = symbols.map { $0.title }.joined(separator: String(repeating: " ", count: max(1, safeInt(cfg.menuSpacing))) + "" + String(repeating: " ", count: max(1, safeInt(cfg.menuSpacing)))) + "  ·  "
        let sep = String(repeating: " ", count: max(1, safeInt(cfg.menuSpacing))) + "" + String(repeating: " ", count: max(1, safeInt(cfg.menuSpacing)))
        if cfg.menuStyle == "flip" {
            let items = menuTickerText.components(separatedBy: sep).filter { !$0.isEmpty }
            renderer.startFlip(items: items, count: min(4, max(1, safeInt(cfg.menuFlipCount))),
                                 fontSize: cfg.menuFontSize, interval: 60 / max(5, cfg.menuSpeed), yOffset: cfg.menuY,
                                 frameRate: cfg.optFrameRateMenu)
        } else {
            renderer.startScroll(text: menuTickerText, speed: cfg.menuSpeed, fontSize: cfg.menuFontSize, yOffset: cfg.menuY, frameRate: cfg.optFrameRateMenu)
        }
        // 렌더러를 새로 만들었으니 저장소 값으로 바로 다시 그린다 (제목만 남는 것 방지)
        menuPercentSignature = ""
        updateMenuTickerFromStore()
    }
    func loadTicker() {
        let cfg = loadConfig()
        // 프리셋/가져오기/리셋으로 위치·높이가 바뀌었으면 창부터 맞춘다
        applyTickerWindowFrame()
        // 리셋/프리셋/가져오기 후에도 창 불투명 상태를 설정과 맞춘다
        if window != nil {
            window.isOpaque = cfg.optOpaqueBackground
            window.backgroundColor = cfg.optOpaqueBackground
                ? (NSColor(hex: safeColor(cfg.bgColor, fallback: "#000000")) ?? .black)
                : .clear
        }
        var html = templateHTML
        html = html.replacingOccurrences(of: "__SPEED_LEFT__", with: String(max(10, cfg.speedLeft)))
        html = html.replacingOccurrences(of: "__SPEED_ROW1__", with: String(max(10, cfg.speedRow1)))
        html = html.replacingOccurrences(of: "__SPEED_ROW2__", with: String(max(10, cfg.speedRow2)))
        html = html.replacingOccurrences(of: "__OFFSET_LEFT__", with: String(cfg.offsetLeft))
        html = html.replacingOccurrences(of: "__OFFSET_ROW1__", with: String(cfg.offsetRow1))
        html = html.replacingOccurrences(of: "__OFFSET_ROW2__", with: String(cfg.offsetRow2))
        html = html.replacingOccurrences(of: "__LOGO_LEFT__", with: cfg.logoLeft ? "true" : "false")
        html = html.replacingOccurrences(of: "__LOGO_ROW1__", with: cfg.logoRow1 ? "true" : "false")
        html = html.replacingOccurrences(of: "__LOGO_ROW2__", with: cfg.logoRow2 ? "true" : "false")
        html = html.replacingOccurrences(of: "__WIDTH_ROW1__", with: String(max(50, cfg.widthRow1)))
        html = html.replacingOccurrences(of: "__WIDTH_ROW2__", with: String(max(50, cfg.widthRow2)))
        html = html.replacingOccurrences(of: "__LOGO_SIZE_LEFT__", with: String(min(80, max(8, cfg.logoSizeLeft))))
        html = html.replacingOccurrences(of: "__LOGO_SIZE_ROW1__", with: String(min(80, max(8, cfg.logoSizeRow1))))
        html = html.replacingOccurrences(of: "__LOGO_SIZE_ROW2__", with: String(min(80, max(8, cfg.logoSizeRow2))))
        html = html.replacingOccurrences(of: "__FONT_SIZE_LEFT__", with: String(min(40, max(8, cfg.fontSizeLeft))))
        html = html.replacingOccurrences(of: "__FONT_SIZE_ROW1__", with: String(min(40, max(8, cfg.fontSizeRow1))))
        html = html.replacingOccurrences(of: "__FONT_SIZE_ROW2__", with: String(min(40, max(8, cfg.fontSizeRow2))))
        html = html.replacingOccurrences(of: "__GAP_LEFT__", with: String(min(120, max(0, cfg.gapLeft))))
        html = html.replacingOccurrences(of: "__GAP_ROW1__", with: String(min(120, max(0, cfg.gapRow1))))
        html = html.replacingOccurrences(of: "__GAP_ROW2__", with: String(min(120, max(0, cfg.gapRow2))))
        html = html.replacingOccurrences(of: "__ALERT_ENABLED__", with: cfg.alertEnabled ? "true" : "false")
        html = html.replacingOccurrences(of: "__TICKER_UP__", with: String(min(30, max(1, cfg.tickerUp))))
        html = html.replacingOccurrences(of: "__TICKER_DOWN__", with: String(min(30, max(1, cfg.tickerDown))))
        html = html.replacingOccurrences(of: "__BADGE_UP__", with: String(min(30, max(1, cfg.badgeUp))))
        html = html.replacingOccurrences(of: "__BADGE_DOWN__", with: String(min(30, max(1, cfg.badgeDown))))
        html = html.replacingOccurrences(of: "__ALERT_DURATION__", with: String(cfg.alertDuration <= 0 ? 0 : max(5, (cfg.alertDuration / 5).rounded() * 5)))
        html = html.replacingOccurrences(of: "__ALERT_SPEED__", with: String(max(0.2, cfg.alertSpeed)))
        html = html.replacingOccurrences(of: "__TICKER_FLASH_DURATION__", with: String(cfg.tickerFlashDuration < 0 ? -1 : (cfg.tickerFlashDuration == 0 ? 0 : max(5, (cfg.tickerFlashDuration / 5).rounded() * 5))))
        html = html.replacingOccurrences(of: "__BADGE_ENABLED__", with: cfg.badgeEnabled ? "true" : "false")
        html = html.replacingOccurrences(of: "__BADGE_SPEED__", with: String(max(0.2, cfg.badgeSpeed)))
        html = html.replacingOccurrences(of: "__BADGE_LEFT__", with: cfg.badgeLeft ? "true" : "false")
        html = html.replacingOccurrences(of: "__BADGE_ROW1__", with: cfg.badgeRow1 ? "true" : "false")
        html = html.replacingOccurrences(of: "__BADGE_ROW2__", with: cfg.badgeRow2 ? "true" : "false")
        html = html.replacingOccurrences(of: "__ALERT_UP_COLOR__", with: safeColor(cfg.alertUpColor, fallback: "#ff3b30"))
        html = html.replacingOccurrences(of: "__ALERT_DOWN_COLOR__", with: safeColor(cfg.alertDownColor, fallback: "#0a84ff"))
        html = html.replacingOccurrences(of: "__FLASH_UP_COLOR__", with: safeColor(cfg.flashUpColor, fallback: "#ff3b30"))
        html = html.replacingOccurrences(of: "__FLASH_DOWN_COLOR__", with: safeColor(cfg.flashDownColor, fallback: "#0a84ff"))
        html = html.replacingOccurrences(of: "__SECTION_FLASH__", with: cfg.sectionFlash ? "true" : "false")
        html = html.replacingOccurrences(of: "__BORDER_GLOW__", with: cfg.borderGlowEnabled ? "true" : "false")
        html = html.replacingOccurrences(of: "__SECTION_FLASH_SMOOTH__", with: cfg.sectionFlashSmooth ? "true" : "false")
        html = html.replacingOccurrences(of: "__NOTIFY__", with: cfg.notifyEnabled ? "true" : "false")
        html = html.replacingOccurrences(of: "__MENU_FLASH__", with: cfg.menuFlashEnabled ? "true" : "false")
        html = html.replacingOccurrences(of: "__BADGE_SIZE__", with: String(max(1, cfg.badgeSize)))
        html = html.replacingOccurrences(of: "__BADGE_X_LEFT_UP__", with: String(cfg.badgeXLeftUp))
        html = html.replacingOccurrences(of: "__BADGE_Y_LEFT_UP__", with: String(cfg.badgeYLeftUp))
        html = html.replacingOccurrences(of: "__BADGE_X_LEFT_DOWN__", with: String(cfg.badgePositionLinked ? cfg.badgeXLeftUp : cfg.badgeXLeftDown))
        html = html.replacingOccurrences(of: "__BADGE_Y_LEFT_DOWN__", with: String(cfg.badgePositionLinked ? cfg.badgeYLeftUp : cfg.badgeYLeftDown))
        html = html.replacingOccurrences(of: "__BADGE_X_ROW1_UP__", with: String(cfg.badgeXRow1Up))
        html = html.replacingOccurrences(of: "__BADGE_Y_ROW1_UP__", with: String(cfg.badgeYRow1Up))
        html = html.replacingOccurrences(of: "__BADGE_X_ROW1_DOWN__", with: String(cfg.badgePositionLinked ? cfg.badgeXRow1Up : cfg.badgeXRow1Down))
        html = html.replacingOccurrences(of: "__BADGE_Y_ROW1_DOWN__", with: String(cfg.badgePositionLinked ? cfg.badgeYRow1Up : cfg.badgeYRow1Down))
        html = html.replacingOccurrences(of: "__BADGE_X_ROW2_UP__", with: String(cfg.badgeXRow2Up))
        html = html.replacingOccurrences(of: "__BADGE_Y_ROW2_UP__", with: String(cfg.badgeYRow2Up))
        html = html.replacingOccurrences(of: "__BADGE_X_ROW2_DOWN__", with: String(cfg.badgePositionLinked ? cfg.badgeXRow2Up : cfg.badgeXRow2Down))
        html = html.replacingOccurrences(of: "__BADGE_Y_ROW2_DOWN__", with: String(cfg.badgePositionLinked ? cfg.badgeYRow2Up : cfg.badgeYRow2Down))
        html = html.replacingOccurrences(of: "__BG_RGBA__", with: backgroundRGBA(cfg))
        html = html.replacingOccurrences(of: "__BADGE_TEXT_UP__", with: safeColor(cfg.badgeTextUp, fallback: "#000000"))
        html = html.replacingOccurrences(of: "__BADGE_TEXT_DOWN__", with: safeColor(cfg.badgeTextDown, fallback: "#ffffff"))
        html = html.replacingOccurrences(of: "__BADGE_OPACITY__", with: String(min(1, max(0.1, cfg.badgeOpacity))))
        html = html.replacingOccurrences(of: "__BADGE_IDLE_ENABLED__", with: cfg.badgeIdleEnabled ? "true" : "false")
        // 문구는 base64로 넘긴다: 문구 안에 placeholder 문자열이나 </script>가 있어도
        // 치환 순서/스크립트 구조가 깨지지 않는다 (base64에는 밑줄이 없음)
        html = html.replacingOccurrences(of: "__BADGE_IDLE_TEXT_B64__",
                                         with: Data(cfg.badgeIdleText.utf8).base64EncodedString())
        html = html.replacingOccurrences(of: "__BADGE_IDLE_COLOR__", with: safeColor(cfg.badgeIdleColor, fallback: "#2a2e39"))
        html = html.replacingOccurrences(of: "__BADGE_IDLE_TEXT_COLOR__", with: safeColor(cfg.badgeIdleTextColor, fallback: "#ffffff"))
        html = html.replacingOccurrences(of: "__BADGE_IDLE_BLINK_ENABLED__", with: cfg.badgeIdleBlinkEnabled ? "true" : "false")
        html = html.replacingOccurrences(of: "__BADGE_IDLE_BLINK_SPEED__", with: String(min(60, max(0.2, cfg.badgeIdleBlinkSpeed))))
        html = html.replacingOccurrences(of: "__SRC_LEFT__", with: cfg.srcLeft ? "true" : "false")
        html = html.replacingOccurrences(of: "__SRC_ROW1__", with: cfg.srcRow1 ? "true" : "false")
        html = html.replacingOccurrences(of: "__SRC_ROW2__", with: cfg.srcRow2 ? "true" : "false")
        html = html.replacingOccurrences(of: "__SRC_LIVE_COLOR__", with: safeColor(cfg.srcLiveColor, fallback: "#35d07f"))
        html = html.replacingOccurrences(of: "__SRC_POLLING_COLOR__", with: safeColor(cfg.srcPollingColor, fallback: "#64b5f6"))
        html = html.replacingOccurrences(of: "__SRC_WAITING_COLOR__", with: safeColor(cfg.srcWaitingColor, fallback: "#ffbe50c7"))
        html = html.replacingOccurrences(of: "__SRC_STALE_COLOR__", with: safeColor(cfg.srcStaleColor, fallback: "#ff6b6b"))
        html = html.replacingOccurrences(of: "__LAYOUT_MODE__",
                                         with: ["mixed", "big", "rows"].contains(cfg.layoutMode) ? cfg.layoutMode : "mixed")
        html = html.replacingOccurrences(of: "__LEFT_LAYOUT__", with: cfg.leftLayout == "big" ? "big" : "top")
        html = html.replacingOccurrences(of: "__REFRESH_MS__", with: String(Int(min(300, max(5, cfg.refreshInterval)) * 1000)))
        html = html.replacingOccurrences(of: "__ALERT_COOLDOWN_MS__", with: String(Int(min(86400, max(0, cfg.alertCooldown)) * 1000)))
        html = html.replacingOccurrences(of: "__BRIGHTNESS__", with: String(min(2.0, max(0.2, cfg.brightness))))
        // 저사양 최적화 초기값 (실시간 토글은 window.__setResourceOptions로 반영)
        html = html.replacingOccurrences(of: "__OPT_FRAME_RATE_LEFT__", with: String(cfg.optFrameRateLeft))
        html = html.replacingOccurrences(of: "__OPT_FRAME_RATE_ROW1__", with: String(cfg.optFrameRateRow1))
        html = html.replacingOccurrences(of: "__OPT_FRAME_RATE_ROW2__", with: String(cfg.optFrameRateRow2))
        html = html.replacingOccurrences(of: "__OPT_TEXT_SHADOW__",
                                         with: cfg.optNoTextShadow ? "none" : "0 1px 3px rgba(0,0,0,.65)")
        html = html.replacingOccurrences(of: "__OPT_ITEM_FILTER__",
                                         with: cfg.optNoBrightnessFilter
                                             ? "none"
                                             : "brightness(\(min(2.0, max(0.2, cfg.brightness))))")
        html = html.replacingOccurrences(of: "__OPT_DOM_FLUSH_MS__", with: cfg.optSlowDomUpdate ? "500" : "200")
        html = html.replacingOccurrences(of: "__OPT_STOP_BADGE_BLINK__", with: cfg.optStopBadgeBlink ? "true" : "false")
        html = html.replacingOccurrences(of: "__OPT_BADGE_ANIM__",
                                         with: cfg.optStopBadgeBlink ? "none" : "badgeBlink \(max(0.2, cfg.badgeSpeed))s ease-in-out infinite")
        html = html.replacingOccurrences(of: "__OPT_BADGE_IDLE_ANIM__",
                                         with: cfg.optStopBadgeBlink ? "none" : "badgeBlink \(min(60, max(0.2, cfg.badgeIdleBlinkSpeed)))s ease-in-out infinite")
        // 종목 JSON은 맨 마지막에 치환: 종목명에 placeholder 문자열이 있어도 변조되지 않음
        html = html.replacingOccurrences(of: "__LEFT_JSON__", with: jsonString(cfg.left, cfg))
        html = html.replacingOccurrences(of: "__ROW1_JSON__", with: jsonString(cfg.row1, cfg))
        html = html.replacingOccurrences(of: "__ROW2_JSON__", with: jsonString(cfg.row2, cfg))
        webView.loadHTMLString(html, baseURL: URL(string: "https://localhost"))
        restartDataEngine(cfg)
    }

    @objc func showAbout() {
        let alert = NSAlert()
        if let path = Bundle.main.path(forResource: "AppIcon", ofType: "png"),
           let icon = NSImage(contentsOfFile: path) {
            icon.size = NSSize(width: 64, height: 64)
            alert.icon = icon
        }
        alert.messageText = "Dock TickerTape (WebView)"
        alert.informativeText = "Version 1.0 (WebView)\n\n© 2026 vividii kim\nAll rights reserved."
        let supportStack = NSStackView()
        supportStack.orientation = .vertical
        supportStack.alignment = .centerX
        supportStack.spacing = 8
        supportStack.widthAnchor.constraint(equalToConstant: 300).isActive = true
        if let qrPath = Bundle.main.path(forResource: "bmc_qr", ofType: "png"),
           let qr = NSImage(contentsOfFile: qrPath) {
            qr.size = NSSize(width: 140, height: 140)
            let qrView = NSImageView(image: qr)
            qrView.widthAnchor.constraint(equalToConstant: 140).isActive = true
            qrView.heightAnchor.constraint(equalToConstant: 140).isActive = true
            supportStack.addArrangedSubview(qrView)
        }
        let coffeeBtn = NSButton(title: T("Support on Buy Me a Coffee"),
                                 target: self, action: #selector(openSupportLink(_:)))
        coffeeBtn.tag = 0
        supportStack.addArrangedSubview(coffeeBtn)
        let homeBtn = NSButton(title: T("Homepage"),
                               target: self, action: #selector(openSupportLink(_:)))
        homeBtn.tag = 1
        supportStack.addArrangedSubview(homeBtn)
        alert.accessoryView = supportStack
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc func openSupportLink(_ sender: NSButton) {
        let urlString = sender.tag == 1 ? homepageURL : buyMeACoffeeURL
        if let url = URL(string: urlString) { NSWorkspace.shared.open(url) }
    }

    // ---- 종목-소스 매핑 (Swift 단일 구현, JS에는 결과만 전달) ----
    func parsePro(_ proName: String) -> (ex: String, sym: String) {
        let parts = proName.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2 { return (parts[0].uppercased(), parts[1].uppercased()) }
        return ("", proName.uppercased())
    }
    // 종목 형식으로 현물/선물을 구분한다: .P(무기한)·.F(선물)·-SWAP이면 선물,
    // 접미사가 없으면 현물. 예) BINANCE:BTCUSDT=현물, BINANCE:BTCUSDT.P=선물.
    // 폴백으로 소스가 바뀌어도 같은 시장(현물/선물)끼리만 대체한다.
    func isPerpSymbol(_ s: Symbol) -> Bool {
        let sym = parsePro(s.proName).sym
        return sym.hasSuffix(".P") || sym.hasSuffix(".F") || sym.hasSuffix("-SWAP")
    }
    func cryptoCoin(_ s: Symbol) -> String? {
        let p = parsePro(s.proName)
        let cryptoEx: Set<String> = ["BINANCE", "BYBIT", "OKX", "UPBIT", "BITHUMB", "BITGET", "MEXC", "KUCOIN", "GATEIO"]
        guard cryptoEx.contains(p.ex) else { return nil }
        return coinBase(p.sym)
    }
    func stockTicker(_ s: Symbol) -> String? {
        let p = parsePro(s.proName)
        if ["NASDAQ", "NYSE", "AMEX", "PYTH", "YAHOO"].contains(p.ex),
           p.sym.range(of: "^[A-Z][A-Z.\\-]*$", options: .regularExpression) != nil {
            return p.sym
        }
        if p.ex == "KRX", p.sym.range(of: "^[0-9]{6}$", options: .regularExpression) != nil {
            return p.sym + ".KS"
        }
        if p.ex == "KOSDAQ", p.sym.range(of: "^[0-9]{6}$", options: .regularExpression) != nil {
            return p.sym + ".KQ"
        }
        return nil
    }
    func effectiveSource(_ s: Symbol, _ cfg: Config) -> String {
        let own = safeSource((s.source ?? "").lowercased())
        if own != "auto" { return own }
        let global = safeSource(cfg.dataSource)
        if global != "auto" { return global }
        let ex = parsePro(s.proName).ex
        if ex == "UPBIT" || ex == "BITHUMB" { return "upbit" }
        if ex == "YAHOO" || ex == "KRX" || ex == "KOSDAQ" { return "yahoo" }
        if cryptoCoin(s) != nil { return "binance" }
        return "yahoo"  // 주식/지수/환율/원자재: Yahoo
    }
    func sourceTicker(_ s: Symbol, _ source: String) -> String? {
        let coin = cryptoCoin(s)
        let stock = stockTicker(s)
        let p = parsePro(s.proName)
        switch source {
        case "binance", "bybit":
            return coin.map { $0 + "USDT" }
        case "okx":
            // OKX는 instId 자체가 시장을 구분한다: 현물 BTC-USDT, 스왑 BTC-USDT-SWAP
            if isPerpSymbol(s) { return coin.map { $0 + "-USDT-SWAP" } }
            return coin.map { $0 + "-USDT" }
        case "upbit":
            return coin.map { "KRW-" + $0 }
        case "yahoo":
            if let mapped = Self.yahooMap[s.proName] { return mapped }
            if p.ex == "YAHOO" { return p.sym }
            if let coin = coin { return coin + "-USD" }
            if let stock = stock { return stock.replacingOccurrences(of: ".", with: "-") }
            return nil
        default:
            return nil
        }
    }
    static let yahooMap: [String: String] = [
        "CAPITALCOM:US500": "^GSPC", "EASYMARKETS:DOWUSD": "^DJI", "IG:NASDAQ": "^IXIC",
        "IG:RUSSELL": "^RUT", "SPREADEX:NIKKEI": "^N225", "CAPITALCOM:VIX": "^VIX",
        "PYTH:US10Y": "^TNX", "PYTH:US30Y": "^TYX", "CAPITALCOM:DXY": "DX-Y.NYB",
        "TVC:GOLD": "GC=F", "PYTH:XAUUSD": "GC=F", "TVC:SILVER": "SI=F", "PYTH:XAGUSD": "SI=F",
        "OANDA:XCUUSD": "HG=F", "BLACKBULL:USOIL.F": "CL=F", "BLACKBULL:UKBRENT.F": "BZ=F",
        "FX:EURUSD": "EURUSD=X", "FX:USDJPY": "USDJPY=X", "FX_IDC:USDKRW": "USDKRW=X",
        "FX_IDC:JPYKRW": "JPYKRW=X", "FX_IDC:TWDKRW": "TWDKRW=X",
        "BINANCE:SKHYNIXUSDT.P": "000660.KS", "BINANCE:SAMSUNGUSDT.P": "005930.KS",
        "BINANCE:EWYUSDT.P": "EWY",
    ]
    func builtinLogoURL(_ s: Symbol) -> String? {
        let cryptoIcon = "https://cdn.jsdelivr.net/npm/cryptocurrency-icons@0.18.1/128/color/"
        let stockIcon = "https://financialmodelingprep.com/image-stock/"
        let flagIcon = "https://flagcdn.com/w40/"
        let map: [String: String] = [
            "CAPITALCOM:US500": flagIcon + "us.png", "EASYMARKETS:DOWUSD": flagIcon + "us.png",
            "IG:NASDAQ": flagIcon + "us.png", "IG:RUSSELL": flagIcon + "us.png",
            "PYTH:US10Y": flagIcon + "us.png", "PYTH:US30Y": flagIcon + "us.png",
            "CAPITALCOM:VIX": flagIcon + "us.png", "SPREADEX:NIKKEI": flagIcon + "jp.png",
            "CAPITALCOM:DXY": flagIcon + "us.png",
            "TVC:GOLD": cryptoIcon + "xau.png", "PYTH:XAUUSD": cryptoIcon + "xau.png",
            "TVC:SILVER": cryptoIcon + "xag.png", "PYTH:XAGUSD": cryptoIcon + "xag.png",
            "FX:EURUSD": flagIcon + "eu.png", "FX:USDJPY": flagIcon + "jp.png",
            "FX_IDC:USDKRW": flagIcon + "kr.png", "FX_IDC:JPYKRW": flagIcon + "jp.png",
            "FX_IDC:TWDKRW": flagIcon + "tw.png",
            "BINANCE:SKHYNIXUSDT.P": stockIcon + "000660.KS.png",
            "BINANCE:SAMSUNGUSDT.P": stockIcon + "005930.KS.png",
        ]
        if let mapped = map[s.proName] { return mapped }
        if let coin = cryptoCoin(s) { return cryptoIcon + coin.lowercased() + ".png" }
        if let stock = stockTicker(s) { return stockIcon + stock + ".png" }
        return nil
    }
    // 같은 종목이라도 소스가 다르면 별개 키로 취급 (가격/배지 덮어씀 방지)
    func quoteJobsFor(_ cfg: Config) -> [QuoteJob] {
        var seen = Set<String>()
        var jobs: [QuoteJob] = []
        // 메뉴 전용 종목도 시세를 받아야 한다. 메뉴 종목이 비어 있으면
        // row1+left를 쓰므로 이미 포함돼 있다.
        var allSymbols = cfg.left + cfg.row1 + cfg.row2
        if cfg.menuTicker && !cfg.menuSymbols.isEmpty {
            allSymbols += parse(cfg.menuSymbols)
        }
        for sym in allSymbols {
            let src = effectiveSource(sym, cfg)
            let key = sym.proName + "|" + src
            if seen.contains(key) { continue }
            seen.insert(key)
            jobs.append(QuoteJob(symbol: sym, key: key, source: src,
                                 ticker: sourceTicker(sym, src),
                                 perp: isPerpSymbol(sym)))
        }
        return jobs
    }
    // ---- 시세 저장소 ----
    func storeQuote(key: String, pro: String, price: Double, pct: Double,
                    source: String, mode: String, schedule: Bool = true) {
        guard price.isFinite, pct.isFinite, !source.isEmpty else { return }
        let now = Date()
        let quote = Quote(key: key, pro: pro, price: price, pct: pct,
                          source: source, mode: mode, at: now)
        quoteStore[key] = quote
        quoteKeyError[key] = nil
        var diag = sourceDiag[source] ?? SourceDiag()
        diag.lastAt = now
        if mode == "live" { diag.lastLiveAt = now } else { diag.lastPollAt = now }
        sourceDiag[source] = diag
        lastDataAt = now
        pendingQuotes[key] = quote
        pendingQuoteErrors[key] = nil
        if schedule { scheduleQuoteFlush() }
    }
    func storeQuoteError(key: String, source: String) {
        quoteKeyError[key] = (source: source, at: Date())
        if pendingQuotes[key] == nil { pendingQuoteErrors[key] = source }
        scheduleQuoteFlush()
    }
    func scheduleQuoteFlush() {
        guard quoteFlushTimer == nil else { return }
        // 웹소켓은 초당 여러 번 들어올 수 있어 JS 반영을 모아 처리한다.
        // 저사양 최적화(가격 반영 빈도 축소)가 켜지면 500ms(초당 2회), 꺼지면 200ms(초당 5회).
        let flushInterval = loadConfig().optSlowDomUpdate ? 0.5 : 0.2
        quoteFlushTimer = Timer.scheduledTimer(withTimeInterval: flushInterval, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.quoteFlushTimer = nil
            // 웹소켓 합치기 버퍼를 비워 저장소에 반영한다
            self.wsPendingLock.lock()
            let wsDrained = self.wsPending
            self.wsPending = [:]
            self.wsFlushScheduled = false
            self.wsPendingLock.unlock()
            for q in wsDrained.values {
                self.storeQuote(key: q.key, pro: q.pro, price: q.price, pct: q.pct,
                                source: q.source, mode: q.mode, schedule: false)
            }
            var items: [[String: Any]] = []
            for (key, source) in self.pendingQuoteErrors {
                items.append(["key": key, "source": source, "error": true])
            }
            for quote in self.pendingQuotes.values {
                items.append(["key": quote.key, "pro": quote.pro, "price": quote.price,
                              "pct": quote.pct, "source": quote.source, "mode": quote.mode])
            }
            self.pendingQuoteErrors = [:]
            self.pendingQuotes = [:]
            if !items.isEmpty {
                if let json = self.jsonText(items) {
                    self.webView?.evaluateJavaScript(
                        "window.__extUpdates && window.__extUpdates(\(json))", completionHandler: nil)
                }
            }
            self.updateMenuTickerFromStore()
        }
    }
    func pushAllQuotes() {
        for (key, quote) in quoteStore { pendingQuotes[key] = quote }
        scheduleQuoteFlush()
    }
    func updateMenuTickerFromStore() {
        let cfg = loadConfig()
        guard cfg.menuTicker, menuTicker != nil else { return }
        let symbols = cfg.menuSymbols.isEmpty ? (cfg.row1 + cfg.left) : parse(cfg.menuSymbols)
        let spacing = max(1, safeInt(cfg.menuSpacing))
        let sep = String(repeating: " ", count: spacing) + String(repeating: " ", count: spacing)
        let parts: [String] = symbols.map { s in
            // 소스 지정 종목은 proName|소스 키 우선, 없으면 같은 종목의 아무 소스 값
            let own = (s.source ?? "").lowercased()
            var quote: Quote? = nil
            if !own.isEmpty && own != "auto" { quote = quoteStore[s.proName + "|" + own] }
            if quote == nil {
                quote = quoteStore[s.proName + "|" + effectiveSource(s, cfg)]
            }
            if quote == nil {
                quote = quoteJobs.first { $0.symbol.proName == s.proName }
                    .flatMap { quoteStore[$0.key] }
            }
            if let quote = quote {
                let rounded = (quote.pct * 10).rounded() / 10
                return String(format: "%@ %+.1f%%", s.title, rounded)
            }
            return s.title
        }
        // 소수 1자리 반올림값이 바뀔 때만 메뉴 티커 애니메이션을 다시 건다
        let signature = parts.joined(separator: "|")
        if signature == menuPercentSignature { return }
        // 등락률 소수 1자리는 플러시(0.5초)마다 바뀌기 쉬워 메뉴바 텍스트
        // 재그리기가 잦아진다. 메뉴 표시는 1초에 한 번만 갱신한다.
        // 서명을 저장하지 않으므로 다음 플러시에서 최신값으로 다시 시도한다.
        if Date().timeIntervalSince(lastMenuTickerUpdateAt) < 1 { return }
        lastMenuTickerUpdateAt = Date()
        menuPercentSignature = signature
        menuTickerText = parts.joined(separator: sep) + sep
        if cfg.menuStyle == "flip" {
            menuTicker?.startFlip(items: parts, count: min(4, max(1, safeInt(cfg.menuFlipCount))),
                                      fontSize: cfg.menuFontSize, interval: 60 / max(5, cfg.menuSpeed),
                                      yOffset: cfg.menuY, frameRate: cfg.optFrameRateMenu)
        } else {
            menuTicker?.startScroll(text: menuTickerText, speed: cfg.menuSpeed,
                                        fontSize: cfg.menuFontSize, yOffset: cfg.menuY,
                                        frameRate: cfg.optFrameRateMenu)
        }
    }

    // ---- 연결 진단 (Swift 저장소 기준 집계) ----
    func updateDiagnosticsLabel() {
        // 설정창이 닫혀 있으면 진단 집계 자체를 생략한다 (1초 타이머 낭비 방지).
        // 설정창을 열면 1초 안에 다시 채워진다.
        guard editorWindow?.isVisible == true else { return }
        let cfg = loadConfig()
        let now = Date()
        let pollStale = max(45.0, cfg.refreshInterval * 2 + 15)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        func timeText(_ date: Date?) -> String {
            guard let date = date else { return L("never", "아직 없음") }
            let age = max(0, safeInt(now.timeIntervalSince(date)))
            // 숫자는 고정 폭으로 찍는다: 자릿수가 바뀌어도 줄 길이가 변하지 않는다.
            let ageText = age > 999 ? "999+" : String(format: "%3d", age)
            return "\(formatter.string(from: date)) (\(ageText)\(L("s ago", "초 전")))"
        }
        func countText(_ n: Int) -> String {
            n > 99 ? "99+" : String(format: "%2d", n)
        }
        func modeText(_ mode: String) -> String {
            switch mode {
            case "live": return L("live", "실시간")
            case "polling": return L("polling", "폴링")
            case "mixed": return L("live+polling", "실시간+폴링")
            case "stale": return L("stale", "오래됨")
            case "error": return L("failed/waiting", "실패/대기")
            default: return L("waiting", "대기")
            }
        }
        var lines = [L("Last update overall: ", "전체 마지막 갱신: ") + timeText(lastDataAt)]
        let preferred = ["binance", "bybit", "okx", "upbit", "yahoo"]
        var present = Set<String>()
        for job in quoteJobs { present.insert(job.source) }
        for source in sourceDiag.keys { present.insert(source) }
        let ordered = preferred.filter { present.contains($0) }
            + present.filter { !preferred.contains($0) }.sorted()
        if ordered.isEmpty {
            lines.append(L("No source data yet.", "아직 소스 데이터가 없어요."))
        }
        for source in ordered {
            let diag = sourceDiag[source] ?? SourceDiag()
            var live = 0, poll = 0, stale = 0, errors = 0
            for job in quoteJobs {
                let quote = quoteStore[job.key]
                let diagSource = quote?.source ?? quoteKeyError[job.key]?.source ?? job.source
                guard diagSource == source else { continue }
                if let quote = quote {
                    let age = now.timeIntervalSince(quote.at)
                    if quote.mode == "live" && age <= 30 { live += 1 }
                    else if quote.mode == "polling" && age <= pollStale { poll += 1 }
                    else { stale += 1 }
                    if let err = quoteKeyError[job.key], err.at > quote.at { errors += 1 }
                } else if quoteKeyError[job.key] != nil {
                    errors += 1
                }
            }
            var mode = "waiting"
            if live > 0 && poll > 0 { mode = "mixed" }
            else if live > 0 { mode = "live" }
            else if poll > 0 { mode = "polling" }
            else if diag.lastAt != nil { mode = "stale" }
            else if diag.lastErrorAt != nil || errors > 0 { mode = "error" }
            // 소스마다 두 줄 고정 형식: 숫자가 움직여도 줄 수가 바뀌지 않는다.
            lines.append("\(source.uppercased()) · \(modeText(mode))"
                + " · " + L("last ", "마지막 ") + timeText(diag.lastAt))
            var counts = "  " + L(
                "live\(countText(live))/poll\(countText(poll))/stale\(countText(stale))/failed\(countText(errors))",
                "실시간\(countText(live))/폴링\(countText(poll))/오래됨\(countText(stale))/실패\(countText(errors))")
            if let errorAt = diag.lastErrorAt,
               diag.lastAt == nil || errorAt > (diag.lastAt ?? Date.distantPast) {
                counts += " · " + L("fail ", "최근실패 ") + timeText(errorAt)
            }
            lines.append(counts)
        }
        lastDiagnosticsText = lines.joined(separator: "\n")
        // 진단 영역 높이는 줄 수 기준으로 미리 예약해 둔다. 숫자가 움직여
        // 줄바꿈이 생겨도 아래 설정 항목 위치가 흔들리지 않는다.
        let reservedHeight = max(60, CGFloat(lines.count + 1) * 15)
        if let height = diagnosticsHeightConstraint,
           abs(height.constant - reservedHeight) > 0.5 {
            height.constant = reservedHeight
        }
        diagnosticsLabel?.stringValue = lastDiagnosticsText
    }

    // ---- 데이터 엔진 시작/재시작 ----
    func restartDataEngine(_ cfg: Config) {
        let jobs = quoteJobsFor(cfg)
        let sigParts: [String] = jobs.map { $0.key + "=" + ($0.ticker ?? "-") }
        let sig = sigParts.sorted().joined(separator: ",")
            + "|refresh=" + String(cfg.refreshInterval)
            + "|global=" + safeSource(cfg.dataSource)
        if sig == dataSignature && pollTimer != nil {
            // 구성 그대로: 연결/타이머 유지, 새 페이지에 저장소 값만 다시 밀어 넣는다
            quoteJobs = jobs
            restartWebSockets(cfg)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.pushAllQuotes()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                self?.pushAllQuotes()
            }
            return
        }
        dataSignature = sig
        // 설정이 바뀌었으니 진행 중인 옛 폴링 응답은 버리고, 새 폴링이
        // 옛 refresh에 막혀 45초 워치독까지 기다리지 않게 풀어 준다.
        pollGeneration += 1
        refreshingQuotes = false
        quoteJobs = jobs
        let keys = Set(jobs.map { $0.key })
        pendingQuotes = pendingQuotes.filter { keys.contains($0.key) }
        pendingQuoteErrors = pendingQuoteErrors.filter { keys.contains($0.key) }
        wsPendingLock.lock()
        wsPending = wsPending.filter { keys.contains($0.key) }
        wsPendingLock.unlock()
        quoteStore = quoteStore.filter { keys.contains($0.key) }
        quoteKeyError = quoteKeyError.filter { keys.contains($0.key) }
        for job in jobs where sourceDiag[job.source] == nil {
            sourceDiag[job.source] = SourceDiag()
        }
        dataPageStartedAt = Date()
        menuPercentSignature = ""
        pollTimer?.invalidate()
        watchdogTimer?.invalidate()
        let interval = max(5.0, cfg.refreshInterval)
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.refreshQuotes(includeStocks: true)
        }
        pollTimer?.tolerance = min(1.0, interval * 0.05)
        // 웹소켓이 120초 이상 조용한 코인이 있으면 코인만 폴링 폴백 (주식 주기와 무관)
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            // 코인 폴백 폴링은 최대 60초에 한 번 (전 종목 목록 파싱 반복 방지)
            guard Date().timeIntervalSince(self.lastCoinFallbackAt) >= 60 else { return }
            let wsSources: Set<String> = ["binance", "bybit", "okx", "upbit"]
            let stale = self.quoteJobs.contains { job in
                guard wsSources.contains(job.source), job.ticker != nil else { return false }
                // 구독하지 않은 종목(현물 전용 등)은 감시 제외: 안 그러면 영구 폴링 반복
                guard self.wsSubscribedKeys.contains(job.key) else { return false }
                if let quote = self.quoteStore[job.key], quote.mode == "live" {
                    return Date().timeIntervalSince(quote.at) > 120
                }
                return Date().timeIntervalSince(self.dataPageStartedAt) > 120
            }
            if stale {
                self.lastCoinFallbackAt = Date()
                self.refreshQuotes(includeStocks: false)
            }
        }
        watchdogTimer?.tolerance = 2
        restartWebSockets(cfg)
        refreshQuotes(includeStocks: true)  // 초기값은 폴링으로 채우고 코인은 웹소켓이 이어받음
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.pushAllQuotes()
        }
    }

    // ---- 폴링 (Swift) ----
    func httpData(_ urlString: String, timeout: Double = 8,
                  callbackOnMain: Bool = true,
                  done: @escaping (Data?, Int) -> Void) {
        guard let url = URL(string: urlString) else {
            if callbackOnMain { DispatchQueue.main.async { done(nil, 0) } }
            else { done(nil, 0) }
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("application/json,text/plain,*/*", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            // JSON 파싱까지 Data 그대로 넘긴다. 예전에는 Data->String 변환 뒤
            // jsonValue에서 String->Data로 되돌리는 왕복이 폴링마다 있었다.
            let body = status == 200 ? data : nil
            if callbackOnMain { DispatchQueue.main.async { done(body, status) } }
            else { done(body, status) }
        }.resume()
    }
    func jsonValue(_ data: Data?) -> Any? {
        guard let data = data else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
    func numValue(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }
    // 폴링 JSON 파싱은 메인 스레드 밖에서 한다. Binance/Bybit/OKX 전 종목
    // 티커 목록(수천 개)을 15초마다 메인에서 파싱하면 화면이 끊기고 CPU가 튄다.
    // 추출 결과 (티커, 가격, 등락률)만 메인으로 넘겨 저장소에 반영한다.
    func parseOffMain(_ data: Data?, label: String,
                      _ extract: @escaping (Any?) -> [(String, Double, Double)],
                      _ done: @escaping ([(String, Double, Double)]) -> Void) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { done([]) }
                return
            }
            let rows = extract(self.jsonValue(data))
            DispatchQueue.main.async { done(rows) }
        }
    }
    // includeStocks=false면 코인 폴백 폴링만 (웹소켓 끊김 감시용)
    func refreshQuotes(includeStocks: Bool) {
        // 워치독: 45초 넘게 매달린 refresh는 버리고 새로 시작한다
        if refreshingQuotes && Date().timeIntervalSince(refreshStartedAt) < 45 { return }
        refreshingQuotes = true
        refreshStartedAt = Date()
        let myStart = refreshStartedAt
        let cfg = loadConfig()
        var groups: [String: [QuoteJob]] = [:]
        for job in quoteJobs {
            guard job.ticker != nil else {
                storeQuoteError(key: job.key, source: job.source)
                continue
            }
            if !includeStocks && job.source == "yahoo" { continue }
            // 웹소켓 구독 중인 종목은 폴링 생략 (실시간 우선). 거래가 뜸한 종목
            // (XAUT 등)은 30초 넘게 조용할 수 있는데, 그때마다 거래소 전 종목
            // 목록(수천 개)을 폴링하면 그 자체로 CPU/네트워크 낭비가 된다.
            // 120초 넘게 끊긴 경우에만 폴링 폴백으로 채운다.
            if wsSubscribedKeys.contains(job.key) {
                if let quote = quoteStore[job.key], quote.mode == "live",
                   Date().timeIntervalSince(quote.at) < 120 { continue }
                // 초기 폴링값(mode=polling)이 있어도 구독 중이면 120초까지는
                // 폴링을 반복하지 않는다. 예전에는 이 경우 매 주기 전 종목
                // 목록을 다시 받는 경로가 열려 있었다. 120초 넘게 live가
                // 없으면 아래 폴링 폴백이 그대로 동작한다.
                if Date().timeIntervalSince(dataPageStartedAt) < 120 { continue }
            }
            groups[job.source, default: []].append(job)
        }
        if groups.isEmpty {
            refreshingQuotes = false
            return
        }
        let generation = pollGeneration
        let group = DispatchGroup()
        for (source, jobs) in groups {
            group.enter()
            runSourceWithFallback(source: source, jobs: jobs, cfg: cfg,
                                  generation: generation) {
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            if self.refreshStartedAt == myStart { self.refreshingQuotes = false }
        }
    }
    func runSourceWithFallback(source: String, jobs: [QuoteJob], cfg: Config,
                               generation: Int,
                               done: @escaping () -> Void) {
        runSource(source: source, jobs: jobs, generation: generation) { [weak self] doneKeys in
            guard let self = self, generation == self.pollGeneration else { done(); return }
            // 폴백은 종목별 판단: 자동 모드이고 종목별 소스 미지정인 종목만 대체 소스 재시도
            guard self.safeSource(cfg.dataSource) == "auto" else { done(); return }
            let fallbacks: [String: [String]] = [
                "binance": ["bybit", "okx"], "bybit": ["okx", "binance"],
                "okx": ["bybit", "binance"], "upbit": [],
                "yahoo": [],
            ]
            var missing = jobs.filter { job in
                if doneKeys.contains(job.key) { return false }
                let own = (job.symbol.source ?? "").lowercased()
                return own.isEmpty || own == "auto"
            }
            let alts = fallbacks[source] ?? []
            func tryAlt(_ index: Int) {
                if missing.isEmpty || index >= alts.count { done(); return }
                let alt = alts[index]
                let altJobs: [QuoteJob] = missing.compactMap { job in
                    guard let ticker = self.sourceTicker(job.symbol, alt) else { return nil }
                    return QuoteJob(symbol: job.symbol, key: job.key, source: alt,
                                    ticker: ticker, perp: job.perp)
                }
                if altJobs.isEmpty { tryAlt(index + 1); return }
                self.runSource(source: alt, jobs: altJobs, generation: generation) { altDone in
                    missing = missing.filter { !altDone.contains($0.key) }
                    tryAlt(index + 1)
                }
            }
            tryAlt(0)
        }
    }
    // jobs -> 성공한 키 집합을 done으로 전달. 상태 변경은 전부 메인 큐에서 일어난다.
    func runSource(source: String, jobs: [QuoteJob], generation: Int,
                   done: @escaping (Set<String>) -> Void) {
        if jobs.isEmpty { done([]); return }
        var diag = sourceDiag[source] ?? SourceDiag()
        diag.lastAttemptAt = Date()
        sourceDiag[source] = diag
        // Binance/Bybit는 현물·선물 티커 문자열이 같아(BTCUSDT) 시장까지 키에
        // 넣어야 현물 종목에 선물 가격이 들어가지 않는다. OKX는 instId가
        // 이미 구분되지만 같은 규칙을 적용한다. 그 외 소스는 시장 구분 없음.
        let distinguishesMarket = ["binance", "bybit", "okx"].contains(source)
        func marketKey(_ ticker: String, _ perp: Bool) -> String {
            return ticker + "|" + (distinguishesMarket && perp ? "P" : "S")
        }
        var byTicker: [String: [QuoteJob]] = [:]
        for job in jobs {
            if let ticker = job.ticker {
                byTicker[marketKey(ticker, job.perp), default: []].append(job)
            }
        }
        var doneKeys = Set<String>()
        var finished = false
        func put(_ ticker: String, _ price: Double?, _ pct: Double?, _ perp: Bool = false) {
            // 설정 변경 후 도착한 옛 응답은 저장소에 넣지 않는다
            guard generation == pollGeneration,
                  let price = price, let pct = pct else { return }
            for job in byTicker[marketKey(ticker, perp)] ?? [] {
                storeQuote(key: job.key, pro: job.symbol.proName, price: price,
                           pct: pct, source: source, mode: "polling")
                doneKeys.insert(job.key)
            }
        }
        func finish() {
            if finished { return }
            finished = true
            if generation == pollGeneration {
                for job in jobs where !doneKeys.contains(job.key) {
                    storeQuoteError(key: job.key, source: source)
                }
                var d = sourceDiag[source] ?? SourceDiag()
                if doneKeys.isEmpty { d.lastErrorAt = Date() } else { d.lastSuccessAt = Date() }
                sourceDiag[source] = d
            }
            done(doneKeys)
        }
        switch source {
        case "binance":
            // 선물(.P)은 fapi, 현물은 spot API로만 채운다. 한쪽이 실패해도
            // 다른 시장 가격으로 메우지 않는다 (폴백은 타 거래소 같은 시장).
            // 현물은 symbols 파라미터로 필요한 종목만 받는다. 선물 API는
            // symbols 배열이 없어 1종목이면 symbol=, 그 외에는 전 종목을
            // 받되 추출 단계에서 필요한 종목만 골라 행을 만들지 않는다.
            func binanceURL(_ perp: Bool, _ filtered: Bool) -> String {
                let wanted = Array(Set(jobs.filter { $0.perp == perp }
                    .compactMap { $0.ticker })).sorted()
                if perp {
                    if filtered && wanted.count == 1 {
                        return "https://fapi.binance.com/fapi/v1/ticker/24hr?symbol=" + wanted[0]
                    }
                    return "https://fapi.binance.com/fapi/v1/ticker/24hr"
                }
                if filtered && !wanted.isEmpty && wanted.count <= 100 {
                    let json = "[" + wanted.map { "\"" + $0 + "\"" }
                        .joined(separator: ",") + "]"
                    let allowed = CharacterSet(charactersIn:
                        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
                    let enc = json.addingPercentEncoding(
                        withAllowedCharacters: allowed) ?? json
                    return "https://data-api.binance.vision/api/v3/ticker/24hr?symbols=" + enc
                }
                return "https://data-api.binance.vision/api/v3/ticker/24hr"
            }
            func fetchBinance(_ perp: Bool, _ filtered: Bool,
                              _ next: @escaping () -> Void) {
                let wanted = Set(jobs.filter { $0.perp == perp }
                    .compactMap { $0.ticker })
                httpData(binanceURL(perp, filtered)) { [weak self] data, _ in
                    guard let self = self else { next(); return }
                    if filtered && data == nil && generation == self.pollGeneration {
                        // symbols 목록에 없는 종목이 섞이면 전체가 거부될 수
                        // 있어, 그때만 전 종목 요청으로 한 번 폴백한다.
                        fetchBinance(perp, false, next)
                        return
                    }
                    self.parseOffMain(data, label: perp ? "binancePerp" : "binanceSpot", { [weak self] root in
                        guard let self = self else { return [] }
                        // symbol= 단일 요청은 배열이 아닌 객체로 온다
                        let list = (root as? [[String: Any]])
                            ?? (root as? [String: Any]).map { [$0] } ?? []
                        return list.compactMap { item in
                            guard let sym = item["symbol"] as? String,
                                  wanted.contains(sym),
                                  let price = self.numValue(item["lastPrice"]),
                                  let pct = self.numValue(item["priceChangePercent"])
                            else { return nil }
                            return (sym, price, pct)
                        }
                    }) { rows in
                        for (sym, price, pct) in rows { put(sym, price, pct, perp) }
                        next()
                    }
                }
            }
            func fetchBinanceSpotIfNeeded() {
                if jobs.contains(where: { !$0.perp && !doneKeys.contains($0.key) }) {
                    fetchBinance(false, true) { finish() }
                } else { finish() }
            }
            if jobs.contains(where: { $0.perp }) {
                fetchBinance(true, true) { fetchBinanceSpotIfNeeded() }
            } else { fetchBinanceSpotIfNeeded() }
        case "bybit":
            // 선물(.P)은 linear, 현물은 spot 카테고리로만 채운다.
            func fetchBybit(_ category: String, _ perp: Bool, _ next: @escaping () -> Void) {
                let wanted = Set(jobs.filter { $0.perp == perp }
                    .compactMap { $0.ticker })
                httpData("https://api.bybit.com/v5/market/tickers?category=" + category) {
                    [weak self] data, _ in
                    guard let self = self else { next(); return }
                    self.parseOffMain(data, label: perp ? "bybitPerp" : "bybitSpot", { [weak self] root in
                        guard let self = self else { return [] }
                        let result = (root as? [String: Any])?["result"] as? [String: Any]
                        let list = result?["list"] as? [[String: Any]] ?? []
                        return list.compactMap { item in
                            guard let sym = item["symbol"] as? String,
                                  wanted.contains(sym),
                                  let price = self.numValue(item["lastPrice"]),
                                  let pcnt = self.numValue(item["price24hPcnt"])
                            else { return nil }
                            return (sym, price, pcnt * 100)
                        }
                    }) { rows in
                        for (sym, price, pct) in rows { put(sym, price, pct, perp) }
                        next()
                    }
                }
            }
            func fetchBybitSpotIfNeeded() {
                if jobs.contains(where: { !$0.perp && !doneKeys.contains($0.key) }) {
                    fetchBybit("spot", false) { finish() }
                } else { finish() }
            }
            if jobs.contains(where: { $0.perp }) {
                fetchBybit("linear", true) { fetchBybitSpotIfNeeded() }
            } else { fetchBybitSpotIfNeeded() }
        case "okx":
            // 스왑(.P)은 instType=SWAP, 현물은 instType=SPOT으로만 채운다.
            func fetchOKX(_ instType: String, _ perp: Bool, _ next: @escaping () -> Void) {
                let wanted = Set(jobs.filter { $0.perp == perp }
                    .compactMap { $0.ticker })
                httpData("https://www.okx.com/api/v5/market/tickers?instType=" + instType) {
                    [weak self] data, _ in
                    guard let self = self else { next(); return }
                    self.parseOffMain(data, label: perp ? "okxPerp" : "okxSpot", { [weak self] root in
                        guard let self = self else { return [] }
                        let list = (root as? [String: Any])?["data"] as? [[String: Any]] ?? []
                        return list.compactMap { item in
                            guard let id = item["instId"] as? String,
                                  wanted.contains(id),
                                  let last = self.numValue(item["last"]),
                                  let open = self.numValue(item["open24h"]), open != 0
                            else { return nil }
                            return (id, last, (last - open) / open * 100)
                        }
                    }) { rows in
                        for (id, price, pct) in rows { put(id, price, pct, perp) }
                        next()
                    }
                }
            }
            func fetchOKXSpotIfNeeded() {
                if jobs.contains(where: { !$0.perp && !doneKeys.contains($0.key) }) {
                    fetchOKX("SPOT", false) { finish() }
                } else { finish() }
            }
            if jobs.contains(where: { $0.perp }) {
                fetchOKX("SWAP", true) { fetchOKXSpotIfNeeded() }
            } else { fetchOKXSpotIfNeeded() }
        case "upbit":
            let codes = Array(Set(jobs.compactMap { $0.ticker })).sorted()
                .joined(separator: ",")
            httpData("https://api.upbit.com/v1/ticker?markets=" + codes) { [weak self] data, _ in
                guard let self = self else { finish(); return }
                self.parseOffMain(data, label: "upbit", { [weak self] root in
                    guard let self = self else { return [] }
                    let list = root as? [[String: Any]] ?? []
                    return list.compactMap { item in
                        guard let market = item["market"] as? String,
                              let price = self.numValue(item["trade_price"]),
                              let rate = self.numValue(item["signed_change_rate"])
                        else { return nil }
                        return (market, price, rate * 100)
                    }
                }) { rows in
                    for (market, price, pct) in rows { put(market, price, pct) }
                    finish()
                }
            }
        case "yahoo":
            // Yahoo는 종목별 요청이라 동시 수를 4개로 제한한다 (차단 방지).
            // 일시적 오류(네트워크/403/429/5xx)만 백오프 후 재시도한다:
            // query1 -> (0.5초) query2 -> (1.5초) query1.
            // 비일시 실패(404 등, 200인데 차트 없음)는 재시도하지 않고
            // 15분 네거티브 캐시에 넣어 매 주기 같은 요청을 반복하지 않는다.
            let cacheNow = Date()
            if yahooNegativeCache.count > 512 {
                yahooNegativeCache = yahooNegativeCache.filter {
                    cacheNow.timeIntervalSince($0.value) < 900
                }
            }
            let tickers = Array(Set(jobs.compactMap { $0.ticker })).sorted()
                .filter { ticker in
                    guard let failedAt = yahooNegativeCache[ticker] else { return true }
                    return cacheNow.timeIntervalSince(failedAt) >= 900
                }
            let group = DispatchGroup()
            let allowed = CharacterSet(charactersIn:
                "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            for _ in tickers { group.enter() }
            var pending: [(ticker: String, attempt: Int)] = tickers.map { ($0, 0) }
            var inFlight = 0
            var pump: (() -> Void)? = nil
            pump = { [weak self] in
                guard let self = self else { return }
                while inFlight < 4 && !pending.isEmpty {
                    let item = pending.removeFirst()
                    inFlight += 1
                    let ticker = item.ticker
                    let attempt = item.attempt
                    let host = attempt == 1 ? "query2" : "query1"
                    let encoded = ticker.addingPercentEncoding(
                        withAllowedCharacters: allowed) ?? ticker
                    let url = "https://" + host + ".finance.yahoo.com/v8/finance/chart/"
                        + encoded + "?range=1d&interval=1d"
                    // 응답 파싱은 URLSession 큐에서 끝내고, 메인 큐로는
                    // 상태 반영을 위해 한 번만 넘긴다 (메인 디스패치 2회 -> 1회).
                    self.httpData(url, callbackOnMain: false) { [weak self] data, status in
                        var row: (String, Double, Double)? = nil
                        if let self = self, let data = data,
                           let root = self.jsonValue(data) {
                            let chart = (root as? [String: Any])?["chart"] as? [String: Any]
                            let results = chart?["result"] as? [[String: Any]]
                            let meta = results?.first?["meta"] as? [String: Any]
                            if let price = self.numValue(meta?["regularMarketPrice"]),
                               let prev = self.numValue(meta?["chartPreviousClose"])
                                   ?? self.numValue(meta?["previousClose"]),
                               prev != 0 {
                                row = (ticker, price, (price - prev) / prev * 100)
                            }
                        }
                        DispatchQueue.main.async { [weak self] in
                            guard let self = self else {
                                group.leave()
                                for _ in pending { group.leave() }
                                pending.removeAll()
                                return
                            }
                            inFlight -= 1
                            if let row = row {
                                if generation == self.pollGeneration {
                                    self.yahooNegativeCache[row.0] = nil
                                }
                                put(row.0, row.1, row.2)
                                group.leave()
                            } else {
                                let transient = status == 0 || status == 403
                                    || status == 429 || status >= 500
                                if transient && attempt < 2 {
                                    let delay: Double = attempt == 0 ? 0.5 : 1.5
                                    DispatchQueue.main.asyncAfter(
                                        deadline: .now() + delay) { [weak self] in
                                        guard self != nil else { group.leave(); return }
                                        pending.append((ticker, attempt + 1))
                                        pump?()
                                    }
                                } else {
                                    if !transient && generation == self.pollGeneration {
                                        self.yahooNegativeCache[ticker] = Date()
                                    }
                                    group.leave()
                                }
                            }
                            pump?()
                        }
                    }
                }
            }
            pump?()
            group.notify(queue: .main) {
                // pump가 자기 자신을 캡처하는 순환참조를 끊는다
                pump = nil
                finish()
            }
        default:
            finish()
        }
    }

    // ---- 코인 웹소켓 (Swift 네이티브, 값은 시세 저장소로) ----
    struct WSJob { let key: String; let pro: String; let ticker: String; let perp: Bool }
    func coinBase(_ sym: String) -> String? {
        var s = sym.uppercased()
        if s.hasSuffix(".P") || s.hasSuffix(".F") { s = String(s.dropLast(2)) }
        // OKX식 표기(BTC-USDT, BTC-USDT-SWAP)도 베이스 코인을 뽑는다
        if s.hasSuffix("-SWAP") { s = String(s.dropLast(5)) }
        if s.hasSuffix("-USDT") || s.hasSuffix("-USDC") || s.hasSuffix("-KRW") || s.hasSuffix("-USD") {
            let base = String(s.split(separator: "-").first ?? "")
            return base.isEmpty ? nil : base
        }
        let cryptoSet: Set<String> = ["BTC","ETH","BNB","HYPE","XRP","SOL","DOGE","XAUT","USDT","USDC","ADA","AVAX","LINK","DOT","MATIC","LTC","NEAR","UNI","ATOM","FIL","ETC","ALGO","AAVE","INJ","ARB","SAND","AXS","STX","OP","SEI","TIA","GRT","FET"]
        if s.hasSuffix("USDT") { return String(s.dropLast(4)) }
        if s.hasSuffix("KRW") { return String(s.dropLast(3)) }
        if s.hasSuffix("USD"), cryptoSet.contains(String(s.dropLast(3))) { return String(s.dropLast(3)) }
        // 그 외 USDT/USDC/KRW/USD 접미사 패턴
        for suf in ["USDT", "USDC", "KRW", "USD"] where s.hasSuffix(suf) && s.count > suf.count {
            return String(s.dropLast(suf.count))
        }
        return nil
    }
    func wsJobs(_ cfg: Config) -> [String: [WSJob]] {
        var groups: [String: [WSJob]] = [:]
        for job in quoteJobsFor(cfg) {
            guard ["binance", "bybit", "okx", "upbit"].contains(job.source),
                  let ticker = job.ticker else { continue }
            // 현물/선물은 접속 호스트가 달라 연결을 나눈다.
            // 그룹 키 예) binance(선물), binance-spot(현물). 화면 출처 표시는
            // 원래 소스명(binance 등)으로 되돌려 표시한다.
            let groupKey = (job.source != "upbit" && !job.perp)
                ? job.source + "-spot" : job.source
            groups[groupKey, default: []].append(
                WSJob(key: job.key, pro: job.symbol.proName, ticker: ticker,
                      perp: job.perp))
        }
        return groups
    }
    // 웹소켓 그룹 키 -> (원래 소스명, 현물 여부)
    func wsBaseSource(_ groupKey: String) -> (base: String, spot: Bool) {
        if groupKey.hasSuffix("-spot") {
            return (String(groupKey.dropLast(5)), true)
        }
        return (groupKey, false)
    }
    func restartWebSockets(_ cfg: Config) {
        let groups = wsJobs(cfg)
        let sig = groups.keys.sorted().map { src in
            src + ":" + (groups[src] ?? []).map { $0.key + "=" + $0.ticker }.sorted().joined(separator: ",")
        }.joined(separator: ";")
        // 구성 그대로이고 연결이 살아 있으면 재연결하지 않는다 (화면 변경 등)
        if sig == wsSignature && !wsTasks.isEmpty { return }
        wsSignature = sig
        wsGeneration += 1
        let gen = wsGeneration
        for (_, t) in wsTasks { t.cancel(with: .goingAway, reason: nil) }
        wsTasks = [:]
        for (_, t) in wsPingTimers { t.invalidate() }
        wsPingTimers = [:]
        for (_, t) in wsReconnectTimers { t.invalidate() }
        wsReconnectTimers = [:]
        wsRetry = [:]
        // Bybit 캐시는 파싱 큐에서만 만지므로 비우는 것도 그 큐에서 한다
        wsParseQueue.sync { bybitWSCache = [:] }
        wsSubscribedKeys = []
        for (src, jobs) in groups where !jobs.isEmpty {
            if wsBaseSource(src).base == "binance" {
                validateBinance(jobs) { [weak self] valid in
                    guard let self = self, gen == self.wsGeneration, !valid.isEmpty else { return }
                    self.connectWS(src, valid, gen)
                }
            } else {
                connectWS(src, jobs, gen)
            }
        }
    }
    // 해당 시장(선물/현물)에 없는 종목이 섞이면 Binance 구독 전체가
    // 거부될 수 있어 시장별 exchangeInfo로 먼저 검증한다.
    func validateBinance(_ jobs: [WSJob], done: @escaping ([WSJob]) -> Void) {
        let perp = jobs.first?.perp ?? true
        let infoURL = perp
            ? "https://fapi.binance.com/fapi/v1/exchangeInfo"
            : "https://data-api.binance.vision/api/v3/exchangeInfo"
        guard let url = URL(string: infoURL) else { done(jobs); return }
        var req = URLRequest(url: url); req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { data, _, _ in
            var valid = jobs
            if let data = data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = obj["symbols"] as? [[String: Any]] {
                let trading = Set(list.filter { ($0["status"] as? String) == "TRADING" }
                                      .compactMap { $0["symbol"] as? String })
                if !trading.isEmpty { valid = jobs.filter { trading.contains($0.ticker) } }
            }
            DispatchQueue.main.async { done(valid) }
        }.resume()
    }
    func connectWS(_ source: String, _ jobs: [WSJob], _ gen: Int) {
        // source는 그룹 키(binance/binance-spot 등), base가 원래 소스명이다.
        let (base, spot) = wsBaseSource(source)
        let tickers = Array(Set(jobs.map { $0.ticker })).sorted()
        let urlStr: String
        switch base {
        case "binance":
            // 선물은 fstream, 현물은 stream 호스트로 따로 접속한다.
            let host = spot ? "wss://stream.binance.com:9443" : "wss://fstream.binance.com"
            urlStr = host + "/stream?streams=" +
                tickers.map { $0.lowercased() + "@miniTicker" }.joined(separator: "/")
        case "bybit":
            urlStr = spot ? "wss://stream.bybit.com/v5/public/spot"
                          : "wss://stream.bybit.com/v5/public/linear"
        case "okx": urlStr = "wss://ws.okx.com:8443/ws/v5/public"
        default: urlStr = "wss://api.upbit.com/websocket/v1"
        }
        guard let url = URL(string: urlStr) else { return }
        for j in jobs { wsSubscribedKeys.insert(j.key) }
        let task = URLSession.shared.webSocketTask(with: url)
        wsTasks[source] = task
        task.resume()
        // 구독 메시지 (Binance는 URL 스트림이라 불필요)
        var sub: String? = nil
        if base == "bybit" {
            sub = jsonText(["op": "subscribe", "args": tickers.map { "tickers." + $0 }] as [String: Any])
        } else if base == "okx" {
            sub = jsonText(["op": "subscribe",
                            "args": tickers.map { ["channel": "tickers", "instId": $0] }] as [String: Any])
        } else if base == "upbit" {
            sub = jsonText([["ticket": "docktickertape"],
                            ["type": "ticker", "codes": tickers]] as [[String: Any]])
        }
        if let sub = sub { task.send(.string(sub)) { _ in } }
        if base == "bybit" || base == "okx" {
            wsPingTimers[source]?.invalidate()
            wsPingTimers[source] = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
                guard let self = self, gen == self.wsGeneration else { return }
                self.wsTasks[source]?.send(.string(base == "bybit" ? "{\"op\":\"ping\"}" : "ping")) { _ in }
            }
            wsPingTimers[source]?.tolerance = 2
        }
        receiveWS(source, jobs, gen, task)
    }
    func jsonText(_ obj: Any) -> String? {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return String(data: d, encoding: .utf8)
    }
    func receiveWS(_ source: String, _ jobs: [WSJob], _ gen: Int, _ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure:
                DispatchQueue.main.async {
                    guard gen == self.wsGeneration, self.wsTasks[source] === task else { return }
                    for j in jobs { self.wsSubscribedKeys.remove(j.key) }
                    self.wsTasks[source] = nil
                    self.wsPingTimers[source]?.invalidate()
                    self.wsPingTimers[source] = nil
                    self.scheduleWSReconnect(source, jobs, gen)
                }
            case .success(let msg):
                let text: String?
                switch msg {
                case .string(let t): text = t
                case .data(let d): text = String(data: d, encoding: .utf8)  // Upbit 바이너리
                @unknown default: text = nil
                }
                guard let text = text, text != "pong" else {
                    DispatchQueue.main.async {
                        guard gen == self.wsGeneration, self.wsTasks[source] === task else { return }
                        self.wsRetry[source] = 0
                        self.receiveWS(source, jobs, gen, task)
                    }
                    return
                }
                // 다음 수신은 즉시 다시 등록한다 (메인 큐 경유 없음).
                // 파싱은 전용 큐에서 하고, 결과는 종목별 최신값 버퍼에 합친다.
                // 메인 스레드는 플러시 타이머 때만 깨운다.
                self.receiveWS(source, jobs, gen, task)
                self.wsPendingLock.lock()
                self.wsParseBacklog += 1
                let backlog = self.wsParseBacklog
                self.wsPendingLock.unlock()
                if backlog > 300 {
                    // 파싱이 수신을 못 따라가면 오래된 메시지를 버린다.
                    // 티커는 최신값만 필요하므로 큐를 무한히 쌓지 않는다.
                    self.wsPendingLock.lock()
                    self.wsParseBacklog -= 1
                    self.wsPendingLock.unlock()
                    return
                }
                self.wsParseQueue.async { [weak self] in
                    guard let self = self else { return }
                    let quotes = self.parseWSMessage(source, jobs, text)
                    self.wsPendingLock.lock()
                    self.wsParseBacklog -= 1
                    if gen == self.wsGeneration {
                        let now = Date()
                        for q in quotes {
                            self.wsPending[q.key] = Quote(
                                key: q.key, pro: q.pro, price: q.price, pct: q.pct,
                                source: q.source, mode: "live", at: now)
                        }
                    }
                    let needSchedule = !self.wsFlushScheduled && !quotes.isEmpty
                    if needSchedule { self.wsFlushScheduled = true }
                    self.wsPendingLock.unlock()
                    if needSchedule {
                        DispatchQueue.main.async { [weak self] in
                            self?.wsRetry[source] = 0
                            self?.scheduleQuoteFlush()
                        }
                    }
                }
            }
        }
    }
    func scheduleWSReconnect(_ source: String, _ jobs: [WSJob], _ gen: Int) {
        guard wsReconnectTimers[source] == nil else { return }
        let retry = wsRetry[source] ?? 0
        wsRetry[source] = retry + 1
        let delay = min(30.0, pow(2.0, Double(retry))) + Double.random(in: 0...0.5)
        wsReconnectTimers[source] = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self = self, gen == self.wsGeneration else { return }
            self.wsReconnectTimers[source] = nil
            if self.wsBaseSource(source).base == "binance" {
                self.validateBinance(jobs) { [weak self] valid in
                    guard let self = self, gen == self.wsGeneration, !valid.isEmpty else { return }
                    self.connectWS(source, valid, gen)
                }
            } else {
                self.connectWS(source, jobs, gen)
            }
        }
    }
    struct WSQuote { let key: String; let pro: String; let price: Double; let pct: Double; let source: String }
    // 웹소켓 메시지 파싱 (wsParseQueue에서만 호출). 저장소 반영은 호출자가 메인 큐에서 한다.
    // Bybit 부분 갱신 캐시도 이 큐에서만 만져서 잠금이 필요 없다.
    func parseWSMessage(_ source: String, _ jobs: [WSJob], _ text: String) -> [WSQuote] {
        // source는 그룹 키(binance-spot 등)일 수 있어 원래 소스명으로 되돌린다.
        // jobs는 이 연결의 시장 종목만이라 현물/선물이 섞이지 않는다.
        let base = wsBaseSource(source).base
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        func num(_ v: Any?) -> Double? {
            if let n = v as? NSNumber { return n.doubleValue }
            if let s = v as? String { return Double(s) }
            return nil
        }
        var quotes: [WSQuote] = []
        func put(_ ticker: String, _ price: Double, _ pct: Double) {
            for j in jobs where j.ticker == ticker {
                quotes.append(WSQuote(key: j.key, pro: j.pro, price: price,
                                      pct: pct, source: base))
            }
        }
        if base == "binance", let dict = obj as? [String: Any] {
            let d = (dict["data"] as? [String: Any]) ?? dict
            if let s = d["s"] as? String, let c = num(d["c"]), let o = num(d["o"]), o != 0 {
                put(s, c, (c - o) / o * 100)
            }
        } else if base == "bybit", let dict = obj as? [String: Any],
                  let d = dict["data"] as? [String: Any], let sym = d["symbol"] as? String {
            // 현물/선물 같은 심볼 캐시가 섞이지 않게 그룹 키까지 포함
            let cacheKey = source + ":" + sym
            // 캐시 상한: 구독 종목 수를 한참 넘는 키가 쌓이면 통째로 비운다.
            // 다음 스냅샷/부분 갱신으로 다시 채워진다.
            if bybitWSCache.count > 8192, bybitWSCache[cacheKey] == nil {
                bybitWSCache.removeAll()
            }
            var cur = bybitWSCache[cacheKey] ?? [:]
            for (k, v) in d { cur[k] = v }
            bybitWSCache[cacheKey] = cur
            if let last = num(cur["lastPrice"]), let pcnt = num(cur["price24hPcnt"]) {
                put(sym, last, pcnt * 100)
            }
        } else if base == "okx", let dict = obj as? [String: Any],
                  let list = dict["data"] as? [[String: Any]] {
            for d in list {
                if let id = d["instId"] as? String, let last = num(d["last"]),
                   let open = num(d["open24h"]), open != 0 {
                    put(id, last, (last - open) / open * 100)
                }
            }
        } else if base == "upbit", let dict = obj as? [String: Any],
                  let code = dict["code"] as? String,
                  let price = num(dict["trade_price"]),
                  let rate = num(dict["signed_change_rate"]) {
            put(code, price, rate * 100)
        }
        return quotes
    }

    @objc func reload() { loadTicker(); refreshQuotes(includeStocks: true) }
    @objc func quit() { NSApp.terminate(nil) }

    // 로그인 시 자동 실행 (macOS 13+ SMAppService). 상태는 시스템이 보관하므로
    // 설정 파일에는 저장하지 않고, 메뉴를 열 때마다 실제 상태를 읽어 체크를 맞춘다.
    func refreshLaunchAtLoginItem() {
        guard let item = launchAtLoginItem else { return }
        item.title = T("Launch at Login")
        if #available(macOS 13.0, *) {
            item.isEnabled = true
            item.state = SMAppService.mainApp.status == .enabled ? .on : .off
        } else {
            item.isEnabled = false
            item.state = .off
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshLaunchAtLoginItem()
    }

    @objc func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        guard #available(macOS 13.0, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else if SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("Could not change Launch at Login.", "로그인 시 자동 실행을 바꾸지 못했어.")
            alert.informativeText = L("Allow Dock TickerTape (WebView) in System Settings > General > Login Items, then try again.\n\n", "시스템 설정 > 일반 > 로그인 항목에서 Dock TickerTape (WebView)를 허용한 뒤 다시 시도해줘.\n\n") + error.localizedDescription
            alert.addButton(withTitle: L("Open Login Items Settings", "로그인 항목 설정 열기"))
            alert.addButton(withTitle: L("OK", "확인"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        refreshLaunchAtLoginItem()
    }

    // 출처 색상 컬러웰 4개만 기본값으로 되돌린다 (설정 파일/화면은 저장 시 반영).
    @objc func resetSourceColors() {
        srcLiveColorWell.color = NSColor(hex: "#35d07f")!
        srcPollingColorWell.color = NSColor(hex: "#64b5f6")!
        srcWaitingColorWell.color = NSColor(hex: "#ffbe50c7")!
        srcStaleColorWell.color = NSColor(hex: "#ff6b6b")!
    }

    @objc func resetConfig() {
        // 실수 방지: 설정 창의 리셋 버튼은 확인 후에만 실행한다.
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("Reset to defaults?", "기본값으로 리셋할까요?")
        alert.informativeText = L("Symbols and options will return to their defaults. Presets and language are kept.",
                                  "종목과 옵션이 기본값으로 돌아가요. 프리셋과 언어는 유지돼요.")
        alert.addButton(withTitle: L("Cancel", "취소"))
        alert.addButton(withTitle: T("Reset to Defaults"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let before = loadConfig()
        let keptPresets = before.presets  // 리셋해도 프리셋은 유지
        let keptLanguage = before.language  // 리셋해도 언어는 유지 (영어로 돌아가지 않음)
        try? FileManager.default.removeItem(at: configURL)
        try? FileManager.default.removeItem(at: configBackupURL)
        cachedConfig = nil
        var cfg = loadConfig()
        if !keptPresets.isEmpty || cfg.language != keptLanguage {
            cfg.presets = keptPresets
            cfg.language = keptLanguage
            saveConfig(cfg)
        }
        appLanguage = keptLanguage
        loadTicker()
        updateMenuTicker()
        if editorWindow != nil { fillEditor() }
    }

    @objc func screenChanged() {
        guard let screen = NSScreen.main else { return }
        let newFrame = tickerWindowFrame(on: screen)
        // 화면 구성이 실제로 바뀐 경우에만 창 크기 조정 (주기적 깜빡임 방지)
        guard newFrame != window.frame else { return }
        // 독을 내리고 올리는 것만으로도 visibleFrame이 바뀌어 이 알림이 온다.
        // 여기서 loadTicker()로 페이지를 다시 불러오면 티커 위치·가격·데이터
        // 엔진이 전부 처음부터 시작하므로, 창 크기만 바꾸고 페이지는 유지한다.
        // WebView는 autoresizingMask로 따라 커지고, JS resize 핸들러가
        // 진행 위치를 유지한 채 필요한 경우에만 다시 배치한다.
        window.setFrame(newFrame, display: true)
    }

    // MARK: - 종목 편집 창

    func lines(_ symbols: [Symbol]) -> String {
        symbols.map { s in
            var line = "\(s.proName) | \(s.title)"
            if let logo = s.logo, !logo.isEmpty { line += " | \(logo)" }
            else if let src = s.source, !src.isEmpty, src != "auto" { line += " | " }
            if let src = s.source, !src.isEmpty, src != "auto" { line += " | \(src)" }
            return line
        }.joined(separator: "\n")
    }

    func parse(_ text: String) -> [Symbol] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard let first = parts.first, !first.isEmpty else { return nil }
            let title = parts.count > 1 && !parts[1].isEmpty ? parts[1] : first
            let logo = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
            let srcRaw = parts.count > 3 ? parts[3].lowercased() : ""
            let src = ["binance","bybit","okx","upbit","yahoo"].contains(srcRaw) ? srcRaw : nil
            return Symbol(proName: first, title: title, logo: logo, source: src)
        }
    }

    func makeTextView() -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView()
        tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.isRichText = false
        tv.autoresizingMask = [.width]
        scroll.documentView = tv
        return (scroll, tv)
    }

    func fillEditor() {
        let cfg = loadConfig()
        leftView.string = lines(cfg.left)
        speedLeftField.stringValue = String(safeInt(cfg.speedLeft))
        speedRow1Field.stringValue = String(safeInt(cfg.speedRow1))
        speedRow2Field.stringValue = String(safeInt(cfg.speedRow2))
        heightField.stringValue = String(safeInt(cfg.heightAdjust))
        brightnessField.stringValue = String(cfg.brightness)
        bgOpacityField.stringValue = String(cfg.bgOpacity)
        bgColorWell.color = NSColor(hex: cfg.bgColor) ?? .black
        offsetLeftField.stringValue = String(safeInt(cfg.offsetLeft))
        offsetRow1Field.stringValue = String(safeInt(cfg.offsetRow1))
        offsetRow2Field.stringValue = String(safeInt(cfg.offsetRow2))
        widthRow1Field.stringValue = String(safeInt(cfg.widthRow1))
        widthRow2Field.stringValue = String(safeInt(cfg.widthRow2))
        logoLeftCheck.state = cfg.logoLeft ? .on : .off
        logoRow1Check.state = cfg.logoRow1 ? .on : .off
        logoRow2Check.state = cfg.logoRow2 ? .on : .off
        logoSizeLeftField.stringValue = String(safeInt(cfg.logoSizeLeft))
        logoSizeRow1Field.stringValue = String(safeInt(cfg.logoSizeRow1))
        logoSizeRow2Field.stringValue = String(safeInt(cfg.logoSizeRow2))
        fontSizeLeftField.stringValue = String(safeInt(cfg.fontSizeLeft))
        fontSizeRow1Field.stringValue = String(safeInt(cfg.fontSizeRow1))
        fontSizeRow2Field.stringValue = String(safeInt(cfg.fontSizeRow2))
        gapLeftField.stringValue = String(safeInt(cfg.gapLeft))
        gapRow1Field.stringValue = String(safeInt(cfg.gapRow1))
        gapRow2Field.stringValue = String(safeInt(cfg.gapRow2))
        srcLeftCheck.state = cfg.srcLeft ? .on : .off
        srcRow1Check.state = cfg.srcRow1 ? .on : .off
        srcRow2Check.state = cfg.srcRow2 ? .on : .off
        srcLiveColorWell.color = NSColor(hex: cfg.srcLiveColor) ?? NSColor(hex: "#35d07f")!
        srcPollingColorWell.color = NSColor(hex: cfg.srcPollingColor) ?? NSColor(hex: "#64b5f6")!
        srcWaitingColorWell.color = NSColor(hex: cfg.srcWaitingColor) ?? NSColor(hex: "#ffbe50c7")!
        srcStaleColorWell.color = NSColor(hex: cfg.srcStaleColor) ?? NSColor(hex: "#ff6b6b")!
        leftLayoutPopup.selectItem(at: cfg.leftLayout == "big" ? 1 : 0)
        layoutModePopup.selectItem(at: ["mixed", "big", "rows"].firstIndex(of: cfg.layoutMode) ?? 0)
        tickerPositionPopup.selectItem(at: cfg.tickerPosition == "top" ? 1 : 0)
        alertCheck.state = cfg.alertEnabled ? .on : .off
        tickerUpField.stringValue = String(safeInt(cfg.tickerUp))
        tickerDownField.stringValue = String(safeInt(cfg.tickerDown))
        badgeUpField.stringValue = String(safeInt(cfg.badgeUp))
        badgeDownField.stringValue = String(safeInt(cfg.badgeDown))
        alertDurationField.stringValue = String(safeInt(cfg.alertDuration))
        alertSpeedField.stringValue = String(cfg.alertSpeed)
        tickerFlashDurationField.stringValue = String(safeInt(cfg.tickerFlashDuration))
        badgeCheck.state = cfg.badgeEnabled ? .on : .off
        badgeSpeedField.stringValue = String(cfg.badgeSpeed)
        badgeLeftCheck.state = cfg.badgeLeft ? .on : .off
        badgeRow1Check.state = cfg.badgeRow1 ? .on : .off
        badgeRow2Check.state = cfg.badgeRow2 ? .on : .off
        upColorWell.color = NSColor(hex: cfg.alertUpColor) ?? .systemRed
        downColorWell.color = NSColor(hex: cfg.alertDownColor) ?? .systemBlue
        flashUpWell.color = NSColor(hex: cfg.flashUpColor) ?? .systemRed
        flashDownWell.color = NSColor(hex: cfg.flashDownColor) ?? .systemBlue
        sectionFlashCheck.state = cfg.sectionFlash ? .on : .off
        notifyCheck.state = cfg.notifyEnabled ? .on : .off
        menuFlashCheck.state = cfg.menuFlashEnabled ? .on : .off
        borderGlowCheck.state = cfg.borderGlowEnabled ? .on : .off
        sectionFlashSmoothCheck.state = cfg.sectionFlashSmooth ? .on : .off
        menuModePopup.selectItem(at: cfg.menuTicker ? 1 : 0)
        menuSymbolsView.string = cfg.menuSymbols
        menuWidthField.stringValue = String(safeInt(cfg.menuWidth))
        menuSpeedField.stringValue = String(safeInt(cfg.menuSpeed))
        menuFontField.stringValue = String(safeInt(cfg.menuFontSize))
        menuSpacingField.stringValue = String(safeInt(cfg.menuSpacing))
        menuStylePopup.selectItem(at: cfg.menuStyle == "flip" ? 1 : 0)
        menuFlipPopup.selectItem(at: min(3, max(0, safeInt(cfg.menuFlipCount) - 1)))
        menuYField.stringValue = String(safeInt(cfg.menuY))
        languagePopup.selectItem(at: cfg.language == "ko" ? 1 : 0)
        dataSourcePopup.selectItem(at: ["auto","binance","bybit","okx","upbit","yahoo"].firstIndex(of: cfg.dataSource) ?? 0)
        badgeSizeField.stringValue = String(safeInt(cfg.badgeSize))
        badgeXLeftUpField.stringValue = String(safeInt(cfg.badgeXLeftUp))
        badgeYLeftUpField.stringValue = String(safeInt(cfg.badgeYLeftUp))
        badgeXLeftDownField.stringValue = String(safeInt(cfg.badgePositionLinked ? cfg.badgeXLeftUp : cfg.badgeXLeftDown))
        badgeYLeftDownField.stringValue = String(safeInt(cfg.badgePositionLinked ? cfg.badgeYLeftUp : cfg.badgeYLeftDown))
        badgeXRow1UpField.stringValue = String(safeInt(cfg.badgeXRow1Up))
        badgeYRow1UpField.stringValue = String(safeInt(cfg.badgeYRow1Up))
        badgeXRow1DownField.stringValue = String(safeInt(cfg.badgePositionLinked ? cfg.badgeXRow1Up : cfg.badgeXRow1Down))
        badgeYRow1DownField.stringValue = String(safeInt(cfg.badgePositionLinked ? cfg.badgeYRow1Up : cfg.badgeYRow1Down))
        badgeXRow2UpField.stringValue = String(safeInt(cfg.badgeXRow2Up))
        badgeYRow2UpField.stringValue = String(safeInt(cfg.badgeYRow2Up))
        badgeXRow2DownField.stringValue = String(safeInt(cfg.badgePositionLinked ? cfg.badgeXRow2Up : cfg.badgeXRow2Down))
        badgeYRow2DownField.stringValue = String(safeInt(cfg.badgePositionLinked ? cfg.badgeYRow2Up : cfg.badgeYRow2Down))
        badgeOpacityField.stringValue = String(cfg.badgeOpacity)
        badgePositionLinkCheck.state = cfg.badgePositionLinked ? .on : .off
        for down in [badgeXLeftDownField, badgeYLeftDownField, badgeXRow1DownField,
                     badgeYRow1DownField, badgeXRow2DownField, badgeYRow2DownField] {
            down?.isEnabled = !cfg.badgePositionLinked
            down?.superview?.isHidden = cfg.badgePositionLinked
        }
        textUpWell.color = NSColor(hex: cfg.badgeTextUp) ?? .black
        textDownWell.color = NSColor(hex: cfg.badgeTextDown) ?? .white
        badgeIdleCheck.state = cfg.badgeIdleEnabled ? .on : .off
        badgeIdleTextField.stringValue = cfg.badgeIdleText
        badgeIdleBlinkCheck.state = cfg.badgeIdleBlinkEnabled ? .on : .off
        badgeIdleBlinkSpeedField.stringValue = String(cfg.badgeIdleBlinkSpeed)
        idleColorWell.color = NSColor(hex: cfg.badgeIdleColor) ?? NSColor(hex: "#2a2e39")!
        idleTextWell.color = NSColor(hex: cfg.badgeIdleTextColor) ?? .white
        optFrameRateLeftPopup.selectItem(at: cfg.optFrameRateLeft >= 60 ? 1 : 0)  // 0=30fps, 1=60fps
        optFrameRateRow1Popup.selectItem(at: cfg.optFrameRateRow1 >= 60 ? 1 : 0)
        optFrameRateRow2Popup.selectItem(at: cfg.optFrameRateRow2 >= 60 ? 1 : 0)
        optFrameRateMenuPopup.selectItem(at: cfg.optFrameRateMenu >= 60 ? 1 : 0)
        optNoShadowCheck.state = cfg.optNoTextShadow ? .on : .off
        optNoFilterCheck.state = cfg.optNoBrightnessFilter ? .on : .off
        optPriceUpdatePopup.selectItem(at: cfg.optSlowDomUpdate ? 0 : 1)  // 0=초당 2회, 1=초당 5회
        optOpaqueBgCheck.state = cfg.optOpaqueBackground ? .on : .off
        optStopBadgeBlinkCheck.state = cfg.optStopBadgeBlink ? .on : .off
        refreshIntervalField.stringValue = String(safeInt(cfg.refreshInterval))
        alertCooldownField.stringValue = String(safeInt(cfg.alertCooldown))
        refreshPresetPopup()
        if !lastDiagnosticsText.isEmpty {
            diagnosticsLabel?.stringValue = lastDiagnosticsText
            let lineCount = lastDiagnosticsText.components(separatedBy: "\n").count
            diagnosticsHeightConstraint?.constant = max(60, CGFloat(lineCount + 1) * 15)
        }
        row1View.string = lines(cfg.row1)
        row2View.string = lines(cfg.row2)
    }

    func startDiagTimer() {
        if diagTimer == nil {
            diagTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.updateDiagnosticsLabel()
            }
            // 진단 표시는 초 단위 정확도가 필요 없다.
            diagTimer?.tolerance = 0.5
        }
        updateDiagnosticsLabel()
    }
    func stopDiagTimer() {
        diagTimer?.invalidate()
        diagTimer = nil
    }
    func windowWillClose(_ notification: Notification) {
        if let w = notification.object as? NSWindow, w === editorWindow {
            stopDiagTimer()
        }
    }

    @objc func openEditor() {
        if let w = editorWindow {
            fillEditor()
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            startDiagTimer()
            return
        }
        NSColorPanel.shared.showsAlpha = true
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 780),
                           styleMask: [.titled, .closable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "Dock TickerTape (WebView) — Settings"
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 760, height: 480)
        win.center()

        // 옵션 종류별 큰 제목(그룹 헤더)만 굵게 + 크게 표시해 구분한다.
        func label(_ s: String) -> NSTextField {
            let f = NSTextField(labelWithString: T(s))
            f.font = NSFont.boldSystemFont(ofSize: 16)
            return f
        }
        func column() -> NSStackView {
            let st = NSStackView()
            st.orientation = .vertical
            st.alignment = .leading
            st.spacing = 8
            st.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
            return st
        }

        // 왼쪽 열: 종목 편집
        let leftCol = column()
        // 종목 검색해서 추가 (주 방식)
        leftCol.addArrangedSubview(label("Search & Add Symbol"))
        let searchRow = NSStackView()
        searchRow.orientation = .horizontal
        searchRow.spacing = 6
        searchField = NSSearchField()
        searchField.placeholderString = L("Search stocks / crypto (e.g. NVDA, Samsung, BTC, 비트코인)", "주식/코인 검색 (예: NVDA, 삼성전자, BTC, 비트코인)")
        searchField.target = self
        searchField.action = #selector(searchSymbols)
        searchField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let searchBtn = NSButton(title: L("Search", "검색"), target: self, action: #selector(searchSymbols))
        searchSectionPopup = NSPopUpButton()
        searchSectionPopup.addItems(withTitles: [T("Left (Single Row)"), T("Right Top Row"), T("Right Bottom Row")])
        searchSectionPopup.selectItem(at: 2)
        searchRow.addArrangedSubview(searchField)
        searchRow.addArrangedSubview(searchBtn)
        searchRow.addArrangedSubview(searchSectionPopup)
        leftCol.addArrangedSubview(searchRow)

        let resultsScroll = NSScrollView()
        resultsScroll.hasVerticalScroller = true
        resultsScroll.borderType = .bezelBorder
        searchResultsTable = NSTableView()
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        col.title = L("Search results — select one and press Add (or double-click)", "검색 결과 — 선택 후 추가 버튼 (또는 더블클릭)")
        col.width = 420
        searchResultsTable.addTableColumn(col)
        searchResultsTable.dataSource = self
        searchResultsTable.delegate = self
        searchResultsTable.target = self
        searchResultsTable.doubleAction = #selector(addSearchedSymbol)
        resultsScroll.documentView = searchResultsTable
        resultsScroll.translatesAutoresizingMaskIntoConstraints = false
        leftCol.addArrangedSubview(resultsScroll)
        resultsScroll.widthAnchor.constraint(equalToConstant: 430).isActive = true
        resultsScroll.heightAnchor.constraint(equalToConstant: 120).isActive = true

        let addRow = NSStackView()
        addRow.orientation = .horizontal
        addRow.spacing = 6
        let addBtn = NSButton(title: L("Add to Section", "구역에 추가"), target: self, action: #selector(addSearchedSymbol))
        searchStatusLabel = NSTextField(labelWithString: L("Search: Binance · Bybit · OKX · Upbit · Yahoo — all sources.", "검색: Binance · Bybit · OKX · Upbit · Yahoo 전 소스에서 찾습니다."))
        searchStatusLabel.font = NSFont.systemFont(ofSize: 11)
        searchStatusLabel.maximumNumberOfLines = 2
        addRow.addArrangedSubview(addBtn)
        addRow.addArrangedSubview(searchStatusLabel)
        leftCol.addArrangedSubview(addRow)

        let guide = NSTextField(labelWithString: L(
            "One symbol per line:  EXCHANGE:SYMBOL | Name | LogoURL | Source\n(e.g. BINANCE:BTCUSDT.P | BTC.P | https://.../btc.png | binance)\nLogo/Source optional. Source: auto/binance/bybit/okx/upbit/yahoo",
            "한 줄에 종목 하나씩:  거래소:심볼 | 표시이름 | 로고URL | 소스\n(예: BINANCE:BTCUSDT.P | BTC.P | https://.../btc.png | binance)\n로고/소스는 선택. 소스: auto/binance/bybit/okx/upbit/yahoo"))
        guide.font = NSFont.systemFont(ofSize: 12)
        guide.maximumNumberOfLines = 3
        leftCol.addArrangedSubview(guide)

        let (s1, t1) = makeTextView(); leftView = t1
        let (s2, t2) = makeTextView(); row1View = t2
        let (s3, t3) = makeTextView(); row2View = t3
        for (title, scroll) in [("Left (Single Row)", s1), ("Right Top Row", s2), ("Right Bottom Row", s3)] {
            leftCol.addArrangedSubview(label(title))
            scroll.translatesAutoresizingMaskIntoConstraints = false
            leftCol.addArrangedSubview(scroll)
            scroll.widthAnchor.constraint(equalToConstant: 430).isActive = true
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        }

        // 오른쪽 열: 옵션 (스크롤 가능)
        let rightCol = column()
        func optRow(_ title: String, unit: String) -> NSTextField {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            let l = NSTextField(labelWithString: optionTitle(title))
            l.font = NSFont.systemFont(ofSize: 13)
            l.widthAnchor.constraint(equalToConstant: 240).isActive = true
            let f = NSTextField()
            f.widthAnchor.constraint(equalToConstant: 70).isActive = true
            row.addArrangedSubview(l)
            row.addArrangedSubview(f)
            row.addArrangedSubview(NSTextField(labelWithString: appLanguage == "ko" ? (unit == "sec" ? "초" : unit == "spaces" ? "칸" : unit) : unit))
            rightCol.addArrangedSubview(row)
            return f
        }

        func colorOptRow(_ title: String) -> NSColorWell {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            let l = NSTextField(labelWithString: optionTitle(title))
            l.font = NSFont.systemFont(ofSize: 13)
            l.widthAnchor.constraint(equalToConstant: 240).isActive = true
            let well = NSColorWell()
            well.widthAnchor.constraint(equalToConstant: 70).isActive = true
            well.heightAnchor.constraint(equalToConstant: 24).isActive = true
            row.addArrangedSubview(l)
            row.addArrangedSubview(well)
            rightCol.addArrangedSubview(row)
            return well
        }
        rightCol.addArrangedSubview(label("Language"))
        languagePopup = NSPopUpButton()
        languagePopup.addItems(withTitles: ["English", "한국어"])
        rightCol.addArrangedSubview(languagePopup)

        rightCol.addArrangedSubview(label("Data Source (free sources only)"))
        dataSourcePopup = NSPopUpButton()
        dataSourcePopup.addItems(withTitles: ["Auto (recommended)", "Binance", "Bybit", "OKX", "Upbit", "Yahoo Finance"])
        rightCol.addArrangedSubview(dataSourcePopup)
        refreshIntervalField = optRow("Stock Refresh Interval (5-300, crypto is realtime)", unit: "sec")

        rightCol.addArrangedSubview(label("Connection Diagnostics"))
        let diagnosticsLegend = NSTextField(labelWithString: L(
            "Source text color changes by connection state. Customize it below.",
            "출처 글씨 색깔은 연결 상태에 따라 바뀌어요. 아래에서 직접 정할 수 있어요."))
        diagnosticsLegend.font = NSFont.systemFont(ofSize: 11)
        diagnosticsLegend.maximumNumberOfLines = 2
        diagnosticsLegend.lineBreakMode = .byWordWrapping
        diagnosticsLegend.preferredMaxLayoutWidth = 430
        diagnosticsLegend.widthAnchor.constraint(equalToConstant: 430).isActive = true
        rightCol.addArrangedSubview(diagnosticsLegend)
        // 진단 텍스트는 고정 높이 박스 안에 둔다. 숫자가 움직이며 줄 수가
        // 바뀌어도 박스 높이가 그대로라 아래 설정 위치가 흔들리지 않는다.
        let diagnosticsBox = NSView()
        diagnosticsBox.translatesAutoresizingMaskIntoConstraints = false
        rightCol.addArrangedSubview(diagnosticsBox)
        diagnosticsBox.widthAnchor.constraint(equalToConstant: 430).isActive = true
        let diagnosticsLines = lastDiagnosticsText.isEmpty
            ? 1 : lastDiagnosticsText.components(separatedBy: "\n").count
        diagnosticsHeightConstraint = diagnosticsBox.heightAnchor.constraint(
            equalToConstant: max(60, CGFloat(diagnosticsLines + 1) * 15))
        diagnosticsHeightConstraint?.isActive = true
        diagnosticsLabel = NSTextField(labelWithString: lastDiagnosticsText.isEmpty
            ? L("Waiting for data…", "데이터 대기 중…") : lastDiagnosticsText)
        diagnosticsLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        diagnosticsLabel.maximumNumberOfLines = 0
        diagnosticsLabel.lineBreakMode = .byWordWrapping
        diagnosticsLabel.usesSingleLineMode = false
        diagnosticsLabel.preferredMaxLayoutWidth = 430
        diagnosticsLabel.translatesAutoresizingMaskIntoConstraints = false
        diagnosticsBox.addSubview(diagnosticsLabel)
        diagnosticsLabel.leadingAnchor.constraint(equalTo: diagnosticsBox.leadingAnchor).isActive = true
        diagnosticsLabel.trailingAnchor.constraint(equalTo: diagnosticsBox.trailingAnchor).isActive = true
        diagnosticsLabel.topAnchor.constraint(equalTo: diagnosticsBox.topAnchor).isActive = true
        rightCol.addArrangedSubview(label("Source Text Colors"))
        srcLiveColorWell = colorOptRow("Live Source Color")
        srcPollingColorWell = colorOptRow("Polling Source Color")
        srcWaitingColorWell = colorOptRow("Waiting Source Color")
        srcStaleColorWell = colorOptRow("Stale/Failed Source Color")
        // 출처 색상 4개만 기본값으로 되돌린다. 다른 옵션/종목은 건드리지 않으며,
        // 실제 반영은 다른 옵션과 마찬가지로 "저장하고 적용"을 눌렀을 때 이뤄진다.
        rightCol.addArrangedSubview(NSButton(title: T("Reset Source Colors to Defaults"),
                                             target: self, action: #selector(resetSourceColors)))

        rightCol.addArrangedSubview(label("Presets (full settings)"))
        presetPopup = NSPopUpButton()
        rightCol.addArrangedSubview(presetPopup)
        presetNameField = NSTextField()
        presetNameField.placeholderString = L("Preset name", "프리셋 이름")
        presetNameField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        rightCol.addArrangedSubview(presetNameField)
        let presetButtons = NSStackView()
        presetButtons.orientation = .horizontal
        presetButtons.spacing = 6
        presetButtons.addArrangedSubview(NSButton(title: T("Save Preset"), target: self, action: #selector(savePreset)))
        presetButtons.addArrangedSubview(NSButton(title: T("Save to Current Preset"), target: self, action: #selector(saveToCurrentPreset)))
        rightCol.addArrangedSubview(presetButtons)
        let presetButtons2 = NSStackView()
        presetButtons2.orientation = .horizontal
        presetButtons2.spacing = 6
        presetButtons2.addArrangedSubview(NSButton(title: T("Load Preset"), target: self, action: #selector(loadPreset)))
        presetButtons2.addArrangedSubview(NSButton(title: T("Delete Preset"), target: self, action: #selector(deletePreset)))
        rightCol.addArrangedSubview(presetButtons2)
        presetStatusLabel = NSTextField(labelWithString: "")
        presetStatusLabel.font = NSFont.systemFont(ofSize: 11)
        presetStatusLabel.maximumNumberOfLines = 2
        rightCol.addArrangedSubview(presetStatusLabel)

        rightCol.addArrangedSubview(label("Settings Transfer"))
        let transferButtons = NSStackView()
        transferButtons.orientation = .horizontal
        transferButtons.spacing = 6
        transferButtons.addArrangedSubview(NSButton(title: T("Export Settings…"), target: self, action: #selector(exportSettings)))
        transferButtons.addArrangedSubview(NSButton(title: T("Import Settings…"), target: self, action: #selector(importSettings)))
        rightCol.addArrangedSubview(transferButtons)

        // 레이아웃 모드: 바꾸는 즉시 실시간 적용되고 저장된다 (저장 버튼 불필요).
        rightCol.addArrangedSubview(label("Layout Mode"))
        layoutModePopup = NSPopUpButton()
        layoutModePopup.addItems(withTitles: [T("Default Mode"), T("Large Text Mode"), T("Two-Line Mode")])
        layoutModePopup.target = self
        layoutModePopup.action = #selector(layoutModeChanged)
        rightCol.addArrangedSubview(layoutModePopup)

        // 티커 위치: 레이아웃 모드와 마찬가지로 바꾸는 즉시 실시간 적용되고 저장된다.
        rightCol.addArrangedSubview(label("Ticker Position"))
        tickerPositionPopup = NSPopUpButton()
        tickerPositionPopup.addItems(withTitles: [T("Bottom (Dock)"), T("Top (below menu bar)")])
        tickerPositionPopup.target = self
        tickerPositionPopup.action = #selector(tickerPositionChanged)
        rightCol.addArrangedSubview(tickerPositionPopup)

        rightCol.addArrangedSubview(label("Scroll Speed (per loop, smaller = faster)"))
        speedLeftField = optRow("Left Speed", unit: "sec")
        speedRow1Field = optRow("Right-Top Speed", unit: "sec")
        speedRow2Field = optRow("Right-Bottom Speed", unit: "sec")

        rightCol.addArrangedSubview(label("Frame / Brightness"))
        heightField = optRow("Height Adjust (vs Dock ±)", unit: "px")
        brightnessField = optRow("Brightness (0.2-2.0)", unit: "")
        bgColorWell = colorOptRow("Background Color")
        bgOpacityField = optRow("Background Opacity (0-1)", unit: "")

        rightCol.addArrangedSubview(label("Section Position (+down / -up)"))
        offsetLeftField = optRow("Left Position", unit: "px")
        offsetRow1Field = optRow("Right-Top Position", unit: "px")
        offsetRow2Field = optRow("Right-Bottom Position", unit: "px")

        rightCol.addArrangedSubview(label("Section Length (width per symbol)"))
        widthRow1Field = optRow("Right-Top Width/Symbol", unit: "px")
        widthRow2Field = optRow("Right-Bottom Width/Symbol", unit: "px")

        func logoCheck(_ title: String) -> NSButton {
            let b = NSButton(checkboxWithTitle: optionTitle(title), target: nil, action: nil)
            b.font = NSFont.systemFont(ofSize: 13)
            rightCol.addArrangedSubview(b)
            return b
        }
        // 섹션별: 로고 선택 / 로고 크기 / 티커 크기 (길이는 위 종목당 너비)
        rightCol.addArrangedSubview(label("Left Section"))
        logoLeftCheck = logoCheck("Left Logo")
        srcLeftCheck = logoCheck("Left Source")
        logoSizeLeftField = optRow("Left Logo Size", unit: "px")
        fontSizeLeftField = optRow("Left Ticker Size (font)", unit: "px")
        gapLeftField = optRow("Left Ticker Gap", unit: "px")
        rightCol.addArrangedSubview(NSTextField(labelWithString: optionTitle("Left Layout")))
        leftLayoutPopup = NSPopUpButton()
        leftLayoutPopup.addItems(withTitles: [T("Logo on top line"), T("Big logo (two lines)")])
        rightCol.addArrangedSubview(leftLayoutPopup)
        rightCol.addArrangedSubview(label("Right-Top Section"))
        logoRow1Check = logoCheck("Right-Top Logo")
        srcRow1Check = logoCheck("Right-Top Source")
        logoSizeRow1Field = optRow("Right-Top Logo Size", unit: "px")
        fontSizeRow1Field = optRow("Right-Top Ticker Size (font)", unit: "px")
        gapRow1Field = optRow("Right-Top Ticker Gap", unit: "px")
        rightCol.addArrangedSubview(label("Right-Bottom Section"))
        logoRow2Check = logoCheck("Right-Bottom Logo")
        srcRow2Check = logoCheck("Right-Bottom Source")
        logoSizeRow2Field = optRow("Right-Bottom Logo Size", unit: "px")
        fontSizeRow2Field = optRow("Right-Bottom Ticker Size (font)", unit: "px")
        gapRow2Field = optRow("Right-Bottom Ticker Gap", unit: "px")

        // 변동율 알림 (티커별/배지 각각 기준·깜빡임)
        rightCol.addArrangedSubview(label("Volatility Alerts"))
        alertCheck = NSButton(checkboxWithTitle: optionTitle("Enable Alerts"), target: nil, action: nil)
        alertCheck.font = NSFont.systemFont(ofSize: 13)
        rightCol.addArrangedSubview(alertCheck)
        alertCooldownField = optRow("Alert Cooldown (0=once per crossing)", unit: "sec")
        rightCol.addArrangedSubview(label("Ticker Flash"))
        tickerFlashDurationField = optRow("Ticker Blink Duration (0=keep, -1=off)", unit: "sec")
        tickerUpField = optRow("Ticker Surge Threshold + (1-30)", unit: "%")
        tickerDownField = optRow("Ticker Drop Threshold - (1-30)", unit: "%")
        alertSpeedField = optRow("Ticker Blink Speed (cycle)", unit: "sec")
        flashUpWell = colorOptRow("Surge (+) Ticker Flash Color")
        flashDownWell = colorOptRow("Drop (-) Ticker Flash Color")
        rightCol.addArrangedSubview(label("Alert Styles (toggle each)"))
        sectionFlashCheck = logoCheck("Section Background Flash")
        borderGlowCheck = logoCheck("Border Glow")
        sectionFlashSmoothCheck = logoCheck("Smooth Section Flash/Glow Alternation")
        notifyCheck = logoCheck("macOS Notification + Sound")
        menuFlashCheck = logoCheck("Menu Bar Icon Flash")

        // 배지: 급등/급락 배지와 문구 배지를 나눠, 이름만 봐도 무엇이
        // 작동하는지 알 수 있게 한다. (예전 "배지 깜빡임 켜기"는 실제로는
        // 급등/급락 배지 표시 자체를 켜고 끄는 항목이라 이름을 바로잡았다.)
        rightCol.addArrangedSubview(label("Badge"))
        badgeCheck = logoCheck("Show Surge/Drop Badges")
        badgeUpField = optRow("Badge Surge Threshold + (1-30)", unit: "%")
        badgeDownField = optRow("Badge Drop Threshold - (1-30)", unit: "%")
        badgeLeftCheck = logoCheck("Left Section Badge")
        badgeRow1Check = logoCheck("Right-Top Section Badge")
        badgeRow2Check = logoCheck("Right-Bottom Section Badge")
        alertDurationField = optRow("Badge Blink Duration (0=keep)", unit: "sec")
        badgeSpeedField = optRow("Badge Blink Speed (cycle)", unit: "sec")
        upColorWell = colorOptRow("Surge (+) Badge Background Color")
        downColorWell = colorOptRow("Drop (-) Badge Background Color")
        textUpWell = colorOptRow("Surge Badge Text Color")
        textDownWell = colorOptRow("Drop Badge Text Color")
        badgeSizeField = optRow("Badge Font Size", unit: "px")
        badgeOpacityField = optRow("Badge Opacity (0.1-1.0)", unit: "")
        rightCol.addArrangedSubview(label("Idle Badge"))
        badgeIdleCheck = logoCheck("Show Idle Badge (when no surge/drop badge)")
        let idleTextRow = NSStackView()
        idleTextRow.orientation = .horizontal
        idleTextRow.spacing = 8
        let idleTextLabel = NSTextField(labelWithString: optionTitle("Idle Badge Text Content"))
        idleTextLabel.font = NSFont.systemFont(ofSize: 13)
        idleTextLabel.widthAnchor.constraint(equalToConstant: 240).isActive = true
        badgeIdleTextField = NSTextField()
        badgeIdleTextField.placeholderString = L("Text shown when no surge/drop badge is active",
                                                 "급등/급락 배지가 없을 때 표시할 문구")
        badgeIdleTextField.widthAnchor.constraint(equalToConstant: 180).isActive = true
        idleTextRow.addArrangedSubview(idleTextLabel)
        idleTextRow.addArrangedSubview(badgeIdleTextField)
        rightCol.addArrangedSubview(idleTextRow)
        badgeIdleBlinkCheck = logoCheck("Enable Idle Badge Blink")
        badgeIdleBlinkSpeedField = optRow("Idle Badge Blink Speed (cycle)", unit: "sec")
        idleColorWell = colorOptRow("Idle Badge Background Color")
        idleTextWell = colorOptRow("Idle Badge Text Color")
        rightCol.addArrangedSubview(label("Badge Position by Section & Direction (x +right / y +down)"))
        badgePositionLinkCheck = logoCheck("Link Surge/Drop Badge Positions")
        badgePositionLinkCheck.target = self
        badgePositionLinkCheck.action = #selector(toggleBadgePositionLink)
        badgeXLeftUpField = optRow("Left Surge Badge X", unit: "px")
        badgeYLeftUpField = optRow("Left Surge Badge Y", unit: "px")
        badgeXLeftDownField = optRow("Left Drop Badge X", unit: "px")
        badgeYLeftDownField = optRow("Left Drop Badge Y", unit: "px")
        badgeXRow1UpField = optRow("Right-Top Surge Badge X", unit: "px")
        badgeYRow1UpField = optRow("Right-Top Surge Badge Y", unit: "px")
        badgeXRow1DownField = optRow("Right-Top Drop Badge X", unit: "px")
        badgeYRow1DownField = optRow("Right-Top Drop Badge Y", unit: "px")
        badgeXRow2UpField = optRow("Right-Bottom Surge Badge X", unit: "px")
        badgeYRow2UpField = optRow("Right-Bottom Surge Badge Y", unit: "px")
        badgeXRow2DownField = optRow("Right-Bottom Drop Badge X", unit: "px")
        badgeYRow2DownField = optRow("Right-Bottom Drop Badge Y", unit: "px")
        for field in [badgeXLeftUpField, badgeYLeftUpField, badgeXLeftDownField, badgeYLeftDownField,
                      badgeXRow1UpField, badgeYRow1UpField, badgeXRow1DownField, badgeYRow1DownField,
                      badgeXRow2UpField, badgeYRow2UpField, badgeXRow2DownField, badgeYRow2DownField] {
            field?.delegate = self
        }
        rightCol.addArrangedSubview(label("Menu Bar Display"))
        menuModePopup = NSPopUpButton()
        menuModePopup.addItems(withTitles: [T("B/W Icon"), T("Ticker Tape (B/W Text)")])
        rightCol.addArrangedSubview(menuModePopup)
        rightCol.addArrangedSubview(label("Menu Ticker Symbols (empty = right-top + left)"))
        let (msScroll, msView) = makeTextView()
        menuSymbolsView = msView
        msScroll.translatesAutoresizingMaskIntoConstraints = false
        rightCol.addArrangedSubview(msScroll)
        msScroll.widthAnchor.constraint(equalToConstant: 430).isActive = true
        msScroll.heightAnchor.constraint(equalToConstant: 90).isActive = true
        menuWidthField = optRow("Menu Ticker Width", unit: "px")
        menuSpeedField = optRow("Menu Ticker Speed", unit: "px/sec")
        menuFontField = optRow("Menu Ticker Font Size", unit: "px")
        menuSpacingField = optRow("Menu Ticker Spacing", unit: "spaces")
        rightCol.addArrangedSubview(label("Menu Ticker Style"))
        menuStylePopup = NSPopUpButton()
        menuStylePopup.addItems(withTitles: [T("Smooth Scroll"), T("Flip Board")])
        rightCol.addArrangedSubview(menuStylePopup)
        rightCol.addArrangedSubview(label("Flip Items at Once"))
        menuFlipPopup = NSPopUpButton()
        menuFlipPopup.addItems(withTitles: [T("1 item"), T("2 items"), T("3 items"), T("4 items")])
        rightCol.addArrangedSubview(menuFlipPopup)
        menuYField = optRow("Menu Ticker Vertical Position (+up / -down)", unit: "px")

        // 저사양 최적화: 바꾸는 즉시 실시간 적용되고 저장된다 (저장 버튼 불필요).
        // 웹소켓 파싱의 메인 스레드 분리는 체크박스 없이 항상 적용된다.
        rightCol.addArrangedSubview(label("Low-End Optimization"))
        func optCheck(_ title: String) -> NSButton {
            let b = logoCheck(title)
            b.target = self
            b.action = #selector(toggleResourceOpt)
            return b
        }
        // 수치 선택 항목은 체크박스가 아니라 선택 팝업으로 둔다.
        // 프레임률은 빠른 섹션만 60fps로 올릴 수 있게 위치별로 나눈다.
        func frameRatePopup(_ title: String) -> NSPopUpButton {
            rightCol.addArrangedSubview(NSTextField(labelWithString: optionTitle(title)))
            let popup = NSPopUpButton()
            popup.addItems(withTitles: [T("30 fps"), T("60 fps")])
            popup.target = self
            popup.action = #selector(toggleResourceOpt)
            rightCol.addArrangedSubview(popup)
            return popup
        }
        optFrameRateLeftPopup = frameRatePopup("Left Section Frame Rate")
        optFrameRateRow1Popup = frameRatePopup("Right-Top Section Frame Rate")
        optFrameRateRow2Popup = frameRatePopup("Right-Bottom Section Frame Rate")
        optFrameRateMenuPopup = frameRatePopup("Menu Ticker Frame Rate")
        optNoShadowCheck = optCheck("Remove Text Shadow")
        optNoFilterCheck = optCheck("Remove Brightness Filter")
        rightCol.addArrangedSubview(NSTextField(labelWithString: optionTitle("Price Updates")))
        optPriceUpdatePopup = NSPopUpButton()
        optPriceUpdatePopup.addItems(withTitles: [T("2/sec"), T("5/sec")])
        optPriceUpdatePopup.target = self
        optPriceUpdatePopup.action = #selector(toggleResourceOpt)
        rightCol.addArrangedSubview(optPriceUpdatePopup)
        optOpaqueBgCheck = optCheck("Opaque Background (Less Compositing)")
        optStopBadgeBlinkCheck = optCheck("Stop Badge Blinking")

        // 후원/홈페이지: 설정 항목들과 섞이지 않게 구분선 + 별도 박스로 분리해
        // 설정창 맨 아래에 둔다. (메뉴 정보 창의 후원 정보도 그대로 유지)
        let supportSeparator = NSBox()
        supportSeparator.boxType = .separator
        supportSeparator.translatesAutoresizingMaskIntoConstraints = false
        rightCol.addArrangedSubview(supportSeparator)
        supportSeparator.widthAnchor.constraint(equalToConstant: 430).isActive = true
        supportSeparator.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let supportBox = NSBox()
        supportBox.title = T("Support / Homepage")
        supportBox.titleFont = NSFont.boldSystemFont(ofSize: 16)
        supportBox.translatesAutoresizingMaskIntoConstraints = false
        let supportStack = NSStackView()
        supportStack.orientation = .vertical
        supportStack.alignment = .centerX
        supportStack.spacing = 8
        supportStack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        if let qrPath = Bundle.main.path(forResource: "bmc_qr", ofType: "png"),
           let qr = NSImage(contentsOfFile: qrPath) {
            qr.size = NSSize(width: 140, height: 140)
            let qrView = NSImageView(image: qr)
            qrView.widthAnchor.constraint(equalToConstant: 140).isActive = true
            qrView.heightAnchor.constraint(equalToConstant: 140).isActive = true
            supportStack.addArrangedSubview(qrView)
        }
        let settingsCoffeeBtn = NSButton(title: T("Support on Buy Me a Coffee"),
                                         target: self, action: #selector(openSupportLink(_:)))
        settingsCoffeeBtn.tag = 0
        supportStack.addArrangedSubview(settingsCoffeeBtn)
        let coffeeURLLabel = NSTextField(labelWithString: buyMeACoffeeURL)
        coffeeURLLabel.font = NSFont.systemFont(ofSize: 11)
        coffeeURLLabel.textColor = .secondaryLabelColor
        supportStack.addArrangedSubview(coffeeURLLabel)
        let settingsHomeBtn = NSButton(title: T("Homepage"),
                                       target: self, action: #selector(openSupportLink(_:)))
        settingsHomeBtn.tag = 1
        supportStack.addArrangedSubview(settingsHomeBtn)
        supportBox.contentView = supportStack
        rightCol.addArrangedSubview(supportBox)
        supportBox.widthAnchor.constraint(equalToConstant: 430).isActive = true

        let rightScroll = NSScrollView()
        editorRightScroll = rightScroll
        rightScroll.hasVerticalScroller = true
        rightScroll.drawsBackground = false
        rightScroll.documentView = rightCol
        rightCol.translatesAutoresizingMaskIntoConstraints = false
        rightCol.widthAnchor.constraint(equalTo: rightScroll.widthAnchor).isActive = true

        // 하단 버튼
        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let save = NSButton(title: T("Save & Apply"), target: self, action: #selector(saveEditor))
        save.keyEquivalent = "\r"
        let reset = NSButton(title: T("Reset to Defaults"), target: self, action: #selector(resetConfig))
        buttons.addArrangedSubview(save)
        buttons.addArrangedSubview(reset)

        let main = NSStackView()
        main.orientation = .horizontal
        main.alignment = .top
        main.spacing = 0
        main.addArrangedSubview(leftCol)
        main.addArrangedSubview(rightScroll)
        rightScroll.widthAnchor.constraint(equalToConstant: 470).isActive = true

        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 8
        outer.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 12, right: 0)
        outer.translatesAutoresizingMaskIntoConstraints = false
        outer.addArrangedSubview(main)
        outer.addArrangedSubview(buttons)
        buttons.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 0)

        win.contentView = outer
        win.delegate = self
        editorWindow = win
        fillEditor()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startDiagTimer()
    }

    // MARK: - 종목 검색해서 추가

    @objc func searchSymbols() {
        let q = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searchStatusLabel.stringValue = L("Searching…", "검색 중…")
        let group = DispatchGroup()
        var found: [(line: String, display: String)] = []
        let lock = NSLock()
        func add(_ items: [(line: String, display: String)]) {
            lock.lock(); found.append(contentsOf: items); lock.unlock()
        }
        // cacheKey가 있으면 심볼 목록을 10분 캐싱한다 (Binance/Bybit/OKX/Upbit 전체 목록).
        // Yahoo처럼 검색어별 결과는 캐싱하지 않는다.
        func fetch(_ urlString: String, cacheKey: String? = nil, _ handler: @escaping (Any?) -> Void) {
            if let key = cacheKey {
                searchCacheLock.lock()
                let hit = searchListCache[key]
                searchCacheLock.unlock()
                if let hit = hit, Date().timeIntervalSince(hit.at) < 600 {
                    handler(hit.obj)
                    return
                }
            }
            guard let url = URL(string: urlString) else { return }
            group.enter()
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
                defer { group.leave() }
                guard let data = data,
                      let obj = try? JSONSerialization.jsonObject(with: data) else { handler(nil); return }
                if let key = cacheKey, let self = self {
                    self.searchCacheLock.lock()
                    // 캐시 상한: 만료(10분) 항목을 지우고, 그래도 16개를 넘으면
                    // 가장 오래된 것부터 버린다 (전 종목 목록이 커서 상한 필요).
                    let now = Date()
                    self.searchListCache = self.searchListCache.filter {
                        now.timeIntervalSince($0.value.at) < 600
                    }
                    self.searchListCache[key] = (at: now, obj: obj)
                    while self.searchListCache.count > 16,
                          let oldest = self.searchListCache.min(by: { $0.value.at < $1.value.at })?.key {
                        self.searchListCache[oldest] = nil
                    }
                    self.searchCacheLock.unlock()
                }
                handler(obj)
            }.resume()
        }
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        // Yahoo Finance 검색 (주식/ETF/지수/환율/선물)
        fetch("https://query2.finance.yahoo.com/v1/finance/search?q=\(enc)&quotesCount=12&newsCount=0") { obj in
            guard let dict = obj as? [String: Any], let quotes = dict["quotes"] as? [[String: Any]] else { return }
            var items: [(line: String, display: String)] = []
            for quote in quotes {
                guard let sym = quote["symbol"] as? String else { continue }
                let name = (quote["shortname"] as? String) ?? (quote["longname"] as? String) ?? sym
                let exch = (quote["exchange"] as? String) ?? ""
                let type = (quote["quoteType"] as? String) ?? ""
                let proName: String
                switch exch {
                case "NMS", "NGM", "NCM": proName = "NASDAQ:\(sym)"
                case "NYQ": proName = "NYSE:\(sym)"
                case "ASE", "PCX": proName = "AMEX:\(sym)"
                case "KSC": proName = "KRX:\(sym.replacingOccurrences(of: ".KS", with: ""))"
                case "KOE": proName = "KOSDAQ:\(sym.replacingOccurrences(of: ".KQ", with: ""))"
                default: proName = "YAHOO:\(sym)"
                }
                let title = sym.replacingOccurrences(of: ".KS", with: "").replacingOccurrences(of: ".KQ", with: "")
                items.append((line: "\(proName) | \(title) |  | yahoo",
                              display: "\(name)  (\(sym) · \(exch) · \(type))  (Yahoo)"))
            }
            add(items)
        }
        // Binance 현물 심볼 목록 (코인 USDT 페어)
        fetch("https://data-api.binance.vision/api/v3/exchangeInfo", cacheKey: "binance") { obj in
            guard let dict = obj as? [String: Any], let syms = dict["symbols"] as? [[String: Any]] else { return }
            let needle = q.uppercased()
            var items: [(line: String, display: String)] = []
            for entry in syms {
                guard let sym = entry["symbol"] as? String,
                      let base = entry["baseAsset"] as? String,
                      (entry["quoteAsset"] as? String) == "USDT",
                      (entry["status"] as? String) == "TRADING",
                      base.contains(needle) || sym.contains(needle) else { continue }
                items.append((line: "BINANCE:\(sym) | \(base) |  | binance",
                              display: "\(base)/USDT 현물  (BINANCE:\(sym))  (Binance)"))
                if items.count >= 12 { break }
            }
            add(items)
        }
        // Binance 무기한 선물 심볼 목록 (선물에 실제로 있는 종목만 .P로)
        fetch("https://fapi.binance.com/fapi/v1/exchangeInfo", cacheKey: "binance-futures") { obj in
            guard let dict = obj as? [String: Any], let syms = dict["symbols"] as? [[String: Any]] else { return }
            let needle = q.uppercased()
            var items: [(line: String, display: String)] = []
            for entry in syms {
                guard let sym = entry["symbol"] as? String,
                      let base = entry["baseAsset"] as? String,
                      (entry["quoteAsset"] as? String) == "USDT",
                      (entry["contractType"] as? String) == "PERPETUAL",
                      (entry["status"] as? String) == "TRADING",
                      base.contains(needle) || sym.contains(needle) else { continue }
                items.append((line: "BINANCE:\(sym).P | \(base).P |  | binance",
                              display: "\(base)/USDT 선물  (BINANCE:\(sym).P)  (Binance)"))
                if items.count >= 12 { break }
            }
            add(items)
        }
        // Upbit 마켓 목록 (원화 코인, 한글 이름 검색 가능)
        fetch("https://api.upbit.com/v1/market/all?isDetails=false", cacheKey: "upbit") { obj in
            guard let markets = obj as? [[String: Any]] else { return }
            var items: [(line: String, display: String)] = []
            for m in markets {
                guard let market = m["market"] as? String, market.hasPrefix("KRW-") else { continue }
                let ko = (m["korean_name"] as? String) ?? ""
                let en = (m["english_name"] as? String) ?? ""
                let coin = String(market.dropFirst(4))
                guard ko.contains(q) || en.lowercased().contains(q.lowercased())
                        || coin.contains(q.uppercased()) else { continue }
                items.append((line: "UPBIT:\(coin)KRW | \(coin)/KRW |  | upbit",
                              display: "\(ko) \(coin)/KRW  (UPBIT:\(coin)KRW)  (Upbit)"))
                if items.count >= 12 { break }
            }
            add(items)
        }
        // Bybit 무기한 선물 심볼 목록
        fetch("https://api.bybit.com/v5/market/instruments-info?category=linear&limit=1000", cacheKey: "bybit") { obj in
            guard let dict = obj as? [String: Any],
                  let result = dict["result"] as? [String: Any],
                  let list = result["list"] as? [[String: Any]] else { return }
            let needle = q.uppercased()
            var items: [(line: String, display: String)] = []
            for entry in list {
                guard let sym = entry["symbol"] as? String,
                      let base = entry["baseCoin"] as? String,
                      (entry["quoteCoin"] as? String) == "USDT",
                      (entry["status"] as? String) == "Trading",
                      base.contains(needle) || sym.contains(needle) else { continue }
                items.append((line: "BYBIT:\(sym).P | \(base).P |  | bybit",
                              display: "\(base)/USDT 선물  (BYBIT:\(sym).P)  (Bybit)"))
                if items.count >= 12 { break }
            }
            add(items)
        }
        // Bybit 현물 심볼 목록
        fetch("https://api.bybit.com/v5/market/instruments-info?category=spot&limit=1000", cacheKey: "bybit-spot") { obj in
            guard let dict = obj as? [String: Any],
                  let result = dict["result"] as? [String: Any],
                  let list = result["list"] as? [[String: Any]] else { return }
            let needle = q.uppercased()
            var items: [(line: String, display: String)] = []
            for entry in list {
                guard let sym = entry["symbol"] as? String,
                      let base = entry["baseCoin"] as? String,
                      (entry["quoteCoin"] as? String) == "USDT",
                      (entry["status"] as? String) == "Trading",
                      base.contains(needle) || sym.contains(needle) else { continue }
                items.append((line: "BYBIT:\(sym) | \(base) |  | bybit",
                              display: "\(base)/USDT 현물  (BYBIT:\(sym))  (Bybit)"))
                if items.count >= 12 { break }
            }
            add(items)
        }
        // OKX 무기한 스왑 심볼 목록
        fetch("https://www.okx.com/api/v5/public/instruments?instType=SWAP", cacheKey: "okx") { obj in
            guard let dict = obj as? [String: Any],
                  let list = dict["data"] as? [[String: Any]] else { return }
            let needle = q.uppercased()
            var items: [(line: String, display: String)] = []
            for entry in list {
                guard let instId = entry["instId"] as? String,
                      (entry["state"] as? String) == "live" else { continue }
                let parts = instId.split(separator: "-").map(String.init)
                guard parts.count == 3, parts[1] == "USDT", parts[2] == "SWAP" else { continue }
                let base = parts[0]
                guard base.contains(needle) || instId.contains(needle) else { continue }
                items.append((line: "OKX:\(base)USDT.P | \(base).P |  | okx",
                              display: "\(base)/USDT 스왑  (OKX:\(instId))  (OKX)"))
                if items.count >= 12 { break }
            }
            add(items)
        }
        // OKX 현물 심볼 목록
        fetch("https://www.okx.com/api/v5/public/instruments?instType=SPOT", cacheKey: "okx-spot") { obj in
            guard let dict = obj as? [String: Any],
                  let list = dict["data"] as? [[String: Any]] else { return }
            let needle = q.uppercased()
            var items: [(line: String, display: String)] = []
            for entry in list {
                guard let instId = entry["instId"] as? String,
                      (entry["state"] as? String) == "live" else { continue }
                let parts = instId.split(separator: "-").map(String.init)
                guard parts.count == 2, parts[1] == "USDT" else { continue }
                let base = parts[0]
                guard base.contains(needle) || instId.contains(needle) else { continue }
                items.append((line: "OKX:\(base)USDT | \(base) |  | okx",
                              display: "\(base)/USDT 현물  (OKX:\(instId))  (OKX)"))
                if items.count >= 12 { break }
            }
            add(items)
        }
        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            // 중복 제거 (같은 proName)
            var seen = Set<String>()
            self.searchResults = found.filter { item in
                let parts = item.line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                let key = (parts.first ?? "") + "#" + (parts.count >= 4 ? parts[3] : "")
                return seen.insert(key).inserted
            }
            self.searchResultsTable.reloadData()
            if self.searchResults.isEmpty {
                self.searchStatusLabel.stringValue = L("No results. Try another keyword, or add by text below.", "결과가 없어요. 다른 검색어로 해보거나 아래 텍스트로 추가하세요.")
            } else {
                self.searchStatusLabel.stringValue = L("\(self.searchResults.count) results. Select one and press Add.", "\(self.searchResults.count)개 결과. 선택 후 추가를 누르세요.")
                self.searchResultsTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
        }
    }

    @objc func addSearchedSymbol() {
        let row = searchResultsTable.selectedRow
        guard row >= 0, row < searchResults.count else {
            searchStatusLabel.stringValue = L("Select a search result first.", "먼저 검색 결과를 선택하세요.")
            return
        }
        let item = searchResults[row]
        let target: NSTextView
        switch searchSectionPopup.indexOfSelectedItem {
        case 0: target = leftView
        case 1: target = row1View
        default: target = row2View
        }
        let proName = String(item.line.split(separator: "|").first ?? "")
            .trimmingCharacters(in: .whitespaces)
        let existing = parse(target.string)
        let newSource = item.line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let srcKey = newSource.count >= 4 ? newSource[3].lowercased() : ""
        if existing.contains(where: {
            $0.proName.uppercased() == proName.uppercased()
                && ($0.source ?? "").lowercased() == srcKey
        }) {
            searchStatusLabel.stringValue = L("Already in that section: \(proName)", "이미 그 구역에 있어요: \(proName)")
            return
        }
        target.string = target.string.isEmpty ? item.line : target.string + "\n" + item.line
        // 즉시 반영: 구역 종목만 저장하고 티커 새로고침 (다른 옵션은 그대로)
        var cfg = loadConfig()
        cfg.left = parse(leftView.string)
        cfg.row1 = parse(row1View.string)
        cfg.row2 = parse(row2View.string)
        saveConfig(cfg)
        loadTicker()
        updateMenuTicker()
        searchStatusLabel.stringValue = L("Added: \(proName) — applied immediately.", "추가했어요: \(proName) — 바로 반영됐어요.")
    }

    func badgePositionPairs() -> [(NSTextField, NSTextField)] {
        [(badgeXLeftUpField, badgeXLeftDownField), (badgeYLeftUpField, badgeYLeftDownField),
         (badgeXRow1UpField, badgeXRow1DownField), (badgeYRow1UpField, badgeYRow1DownField),
         (badgeXRow2UpField, badgeXRow2DownField), (badgeYRow2UpField, badgeYRow2DownField)]
    }

    @objc func toggleBadgePositionLink() {
        let linked = badgePositionLinkCheck.state == .on
        // 연동 중에는 급락 칸이 급등 칸의 중복이라 아예 숨긴다.
        for (up, down) in badgePositionPairs() {
            if linked { down.stringValue = up.stringValue }
            down.isEnabled = !linked
            down.superview?.isHidden = linked
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard badgePositionLinkCheck?.state == .on,
              let field = obj.object as? NSTextField else { return }
        for (up, down) in badgePositionPairs() {
            if field === up { down.stringValue = up.stringValue; return }
            if field === down { up.stringValue = down.stringValue; return }
        }
    }

    // MARK: - 프리셋 / 설정 이동

    func refreshPresetPopup() {
        guard presetPopup != nil else { return }
        let presets = loadConfig().presets
        presetPopup.removeAllItems()
        if presets.isEmpty {
            presetPopup.addItem(withTitle: L("(No presets)", "(프리셋 없음)"))
        } else {
            presetPopup.addItems(withTitles: presets.map { $0.name })
            if let name = currentPresetName, presets.contains(where: { $0.name == name }) {
                presetPopup.selectItem(withTitle: name)
            }
        }
    }

    @objc func savePreset() {
        let name = presetNameField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            presetStatusLabel.stringValue = L("Enter a preset name first.", "프리셋 이름을 먼저 입력하세요.")
            return
        }
        let cfg = loadConfig()
        if cfg.presets.contains(where: { $0.name == name }) {
            let alert = NSAlert()
            alert.messageText = L("Overwrite preset?", "프리셋을 덮어쓸까요?")
            alert.informativeText = L("A preset named '\(name)' already exists. Overwriting replaces its saved symbols and options.",
                                      "'\(name)' 프리셋이 이미 있어요. 덮어쓰면 저장된 종목과 옵션이 교체돼요.")
            alert.addButton(withTitle: L("Overwrite", "덮어쓰기"))
            alert.addButton(withTitle: L("Cancel", "취소"))
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else {
                presetStatusLabel.stringValue = L("Preset overwrite cancelled: \(name)", "프리셋 덮어쓰기를 취소했어요: \(name)")
                return
            }
        }
        writePreset(name: name)
    }

    // 선택된(불러온) 프리셋에 이름 입력 없이 현재 종목+옵션 전체를 바로 덮어쓴다.
    @objc func saveToCurrentPreset() {
        let presets = loadConfig().presets
        // 불러온 프리셋이 있으면 그쪽이 대상, 없으면 팝업에서 선택된 프리셋이 대상
        if let name = currentPresetName, presets.contains(where: { $0.name == name }) {
            writePreset(name: name)
            return
        }
        let i = presetPopup.indexOfSelectedItem
        guard i >= 0, i < presets.count else {
            presetStatusLabel.stringValue = L("No preset selected to save to.", "저장할 프리셋이 선택되지 않았어요.")
            return
        }
        writePreset(name: presets[i].name)
    }

    func writePreset(name: String) {
        var cfg = loadConfig()
        // 종목만이 아니라 현재 입력 중인 옵션까지 전체 설정을 스냅샷으로 저장
        var snapshot = currentEditorConfig()
        snapshot.presets = []  // 프리셋 목록 자체는 스냅샷에서 제외 (재귀/중복 방지)
        let settingsJSON = (try? JSONEncoder().encode(snapshot))
            .flatMap { String(data: $0, encoding: .utf8) }
        let preset = Preset(name: name, left: snapshot.left,
                            row1: snapshot.row1, row2: snapshot.row2,
                            settings: settingsJSON)
        if let i = cfg.presets.firstIndex(where: { $0.name == name }) {
            cfg.presets[i] = preset
        } else {
            cfg.presets.append(preset)
        }
        saveConfig(cfg)
        currentPresetName = name
        refreshPresetPopup()
        presetPopup.selectItem(withTitle: name)
        presetNameField.stringValue = name
        presetStatusLabel.stringValue = L("Saved preset: \(name)", "프리셋 저장했어요: \(name)")
    }

    @objc func loadPreset() {
        let presets = loadConfig().presets
        let i = presetPopup.indexOfSelectedItem
        guard i >= 0, i < presets.count else {
            presetStatusLabel.stringValue = L("No preset to load.", "불러올 프리셋이 없어요.")
            return
        }
        let preset = presets[i]
        currentPresetName = preset.name
        if let json = preset.settings,
           var restored = try? JSONDecoder().decode(Config.self, from: Data(json.utf8)) {
            // 전체 설정 프리셋: 종목+옵션 복원. 프리셋 목록은 현재 것을 유지한다.
            let previousLanguage = loadConfig().language
            restored.presets = loadConfig().presets
            saveConfig(restored)
            appLanguage = restored.language
            loadTicker()
            updateMenuTicker()
            if restored.language != previousLanguage, let w = editorWindow {
                w.close(); editorWindow = nil; openEditor()
            } else {
                fillEditor()
            }
        } else {
            // 구버전 프리셋(종목만): 종목만 바꾸고 현재 옵션은 유지
            leftView.string = lines(preset.left)
            row1View.string = lines(preset.row1)
            row2View.string = lines(preset.row2)
            saveEditor()  // 불러온 구성을 바로 적용
        }
        presetNameField.stringValue = preset.name
        presetStatusLabel.stringValue = L("Loaded preset: \(preset.name)", "프리셋 불러왔어요: \(preset.name)")
    }

    @objc func deletePreset() {
        var cfg = loadConfig()
        let i = presetPopup.indexOfSelectedItem
        guard i >= 0, i < cfg.presets.count else { return }
        let name = cfg.presets[i].name
        cfg.presets.remove(at: i)
        if currentPresetName == name { currentPresetName = nil }
        saveConfig(cfg)
        refreshPresetPopup()
        presetStatusLabel.stringValue = L("Deleted preset: \(name)", "프리셋 삭제했어요: \(name)")
    }

    @objc func exportSettings() {
        saveEditor()  // 편집 중인 내용까지 포함해 내보내기
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "DockTickerTape-settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(loadConfig()) {
            do {
                try data.write(to: url)
                presetStatusLabel.stringValue = L("Settings exported.", "설정을 내보냈어요.")
            } catch {
                presetStatusLabel.stringValue = L("Export failed.", "내보내기에 실패했어요.")
            }
        }
    }

    @objc func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(Config.self, from: data) else {
            presetStatusLabel.stringValue = L("Import failed: not a settings file.", "가져오기 실패: 설정 파일이 아니에요.")
            return
        }
        let alert = NSAlert()
        alert.messageText = L("Replace current settings?", "현재 설정을 가져온 설정으로 바꿀까요?")
        alert.informativeText = L("Symbols, options and presets will be replaced.", "종목·옵션·프리셋이 모두 교체돼요.")
        alert.addButton(withTitle: L("Replace", "교체"))
        alert.addButton(withTitle: L("Cancel", "취소"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let previousLanguage = loadConfig().language
        saveConfig(cfg)
        appLanguage = cfg.language
        loadTicker()
        updateMenuTicker()
        if cfg.language != previousLanguage, let w = editorWindow {
            w.close(); editorWindow = nil; openEditor()
        } else {
            fillEditor()
        }
        presetStatusLabel.stringValue = L("Settings imported.", "설정을 가져왔어요.")
    }

    // 설정 창의 현재 입력값으로 Config를 만든다 (저장/프리셋 저장 공용).
    // 프리셋 목록은 기존 것을 보존한다.
    func currentEditorConfig() -> Config {
        var cfg = Config(left: parse(leftView.string),
                         row1: parse(row1View.string),
                         row2: parse(row2View.string))
        cfg.speedLeft = Double(speedLeftField.stringValue) ?? 120
        cfg.speedRow1 = Double(speedRow1Field.stringValue) ?? 80
        cfg.speedRow2 = Double(speedRow2Field.stringValue) ?? 100
        cfg.heightAdjust = Double(heightField.stringValue) ?? 0
        cfg.brightness = Double(brightnessField.stringValue) ?? 1.0
        cfg.bgOpacity = min(1, max(0, Double(bgOpacityField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0))
        cfg.bgColor = bgColorWell.color.hexString
        cfg.offsetLeft = Double(offsetLeftField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.offsetRow1 = Double(offsetRow1Field.stringValue.trimmingCharacters(in: .whitespaces)) ?? 6
        cfg.offsetRow2 = Double(offsetRow2Field.stringValue.trimmingCharacters(in: .whitespaces)) ?? 6
        cfg.logoLeft = logoLeftCheck.state == .on
        cfg.logoRow1 = logoRow1Check.state == .on
        cfg.logoRow2 = logoRow2Check.state == .on
        cfg.widthRow1 = Double(widthRow1Field.stringValue) ?? 365
        cfg.widthRow2 = Double(widthRow2Field.stringValue) ?? 325
        cfg.logoSizeLeft = Double(logoSizeLeftField.stringValue) ?? 30
        cfg.logoSizeRow1 = Double(logoSizeRow1Field.stringValue) ?? 30
        cfg.logoSizeRow2 = Double(logoSizeRow2Field.stringValue) ?? 30
        cfg.fontSizeLeft = Double(fontSizeLeftField.stringValue) ?? 13
        cfg.fontSizeRow1 = Double(fontSizeRow1Field.stringValue) ?? 13
        cfg.fontSizeRow2 = Double(fontSizeRow2Field.stringValue) ?? 13
        cfg.gapLeft = min(120, max(0, Double(gapLeftField.stringValue) ?? 16))
        cfg.gapRow1 = min(120, max(0, Double(gapRow1Field.stringValue) ?? 16))
        cfg.gapRow2 = min(120, max(0, Double(gapRow2Field.stringValue) ?? 16))
        cfg.srcLeft = srcLeftCheck.state == .on
        cfg.srcRow1 = srcRow1Check.state == .on
        cfg.srcRow2 = srcRow2Check.state == .on
        cfg.srcLiveColor = srcLiveColorWell.color.hexString
        cfg.srcPollingColor = srcPollingColorWell.color.hexString
        cfg.srcWaitingColor = srcWaitingColorWell.color.hexString
        cfg.srcStaleColor = srcStaleColorWell.color.hexString
        cfg.leftLayout = leftLayoutPopup.indexOfSelectedItem == 1 ? "big" : "top"
        cfg.layoutMode = ["mixed", "big", "rows"][max(0, min(2, layoutModePopup.indexOfSelectedItem))]
        cfg.tickerPosition = tickerPositionPopup.indexOfSelectedItem == 1 ? "top" : "bottom"
        cfg.alertEnabled = alertCheck.state == .on
        cfg.tickerUp = Double(tickerUpField.stringValue) ?? 5
        cfg.tickerDown = Double(tickerDownField.stringValue) ?? 5
        cfg.badgeUp = Double(badgeUpField.stringValue) ?? 5
        cfg.badgeDown = Double(badgeDownField.stringValue) ?? 5
        let dur: Double = Double(alertDurationField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 30
        cfg.alertDuration = dur <= 0 ? 0 : max(5, (dur / 5).rounded() * 5)  // 0=계속 유지
        cfg.alertSpeed = Double(alertSpeedField.stringValue) ?? 1.0
        let tickerDur: Double = Double(tickerFlashDurationField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.tickerFlashDuration = tickerDur < 0 ? -1 : (tickerDur == 0 ? 0 : max(5, (tickerDur / 5).rounded() * 5))  // 0=계속 유지, -1=끔
        cfg.badgeEnabled = badgeCheck.state == .on
        cfg.badgeSpeed = Double(badgeSpeedField.stringValue) ?? 1.0
        cfg.badgeLeft = badgeLeftCheck.state == .on
        cfg.badgeRow1 = badgeRow1Check.state == .on
        cfg.badgeRow2 = badgeRow2Check.state == .on
        cfg.alertUpColor = upColorWell.color.hexString
        cfg.alertDownColor = downColorWell.color.hexString
        cfg.flashUpColor = flashUpWell.color.hexString
        cfg.flashDownColor = flashDownWell.color.hexString
        cfg.sectionFlash = sectionFlashCheck.state == .on
        cfg.notifyEnabled = notifyCheck.state == .on
        cfg.menuFlashEnabled = menuFlashCheck.state == .on
        cfg.borderGlowEnabled = borderGlowCheck.state == .on
        cfg.sectionFlashSmooth = sectionFlashSmoothCheck.state == .on
        cfg.menuTicker = menuModePopup.indexOfSelectedItem == 1
        cfg.menuSymbols = menuSymbolsView.string
        cfg.menuWidth = Double(menuWidthField.stringValue) ?? 220
        cfg.menuSpeed = Double(menuSpeedField.stringValue) ?? 40
        cfg.menuFontSize = Double(menuFontField.stringValue) ?? 11
        cfg.menuSpacing = Double(menuSpacingField.stringValue) ?? 3
        cfg.menuStyle = menuStylePopup.indexOfSelectedItem == 1 ? "flip" : "scroll"
        cfg.menuFlipCount = Double(menuFlipPopup.indexOfSelectedItem + 1)
        cfg.menuY = Double(menuYField.stringValue) ?? 0
        cfg.language = languagePopup.indexOfSelectedItem == 1 ? "ko" : "en"
        cfg.dataSource = ["auto","binance","bybit","okx","upbit","yahoo"][max(0, min(5, dataSourcePopup.indexOfSelectedItem))]
        cfg.badgeSize = Double(badgeSizeField.stringValue) ?? 12
        cfg.badgeXLeftUp = Double(badgeXLeftUpField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeYLeftUp = Double(badgeYLeftUpField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeXLeftDown = Double(badgeXLeftDownField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeYLeftDown = Double(badgeYLeftDownField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeXRow1Up = Double(badgeXRow1UpField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeYRow1Up = Double(badgeYRow1UpField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeXRow1Down = Double(badgeXRow1DownField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeYRow1Down = Double(badgeYRow1DownField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeXRow2Up = Double(badgeXRow2UpField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeYRow2Up = Double(badgeYRow2UpField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeXRow2Down = Double(badgeXRow2DownField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgeYRow2Down = Double(badgeYRow2DownField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        cfg.badgePositionLinked = badgePositionLinkCheck.state == .on
        if cfg.badgePositionLinked {
            cfg.badgeXLeftDown = cfg.badgeXLeftUp; cfg.badgeYLeftDown = cfg.badgeYLeftUp
            cfg.badgeXRow1Down = cfg.badgeXRow1Up; cfg.badgeYRow1Down = cfg.badgeYRow1Up
            cfg.badgeXRow2Down = cfg.badgeXRow2Up; cfg.badgeYRow2Down = cfg.badgeYRow2Up
        }
        cfg.badgeOpacity = Double(badgeOpacityField.stringValue) ?? 0.92
        cfg.badgeTextUp = textUpWell.color.hexString
        cfg.badgeTextDown = textDownWell.color.hexString
        cfg.badgeIdleEnabled = badgeIdleCheck.state == .on
        cfg.badgeIdleText = badgeIdleTextField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.badgeIdleColor = idleColorWell.color.hexString
        cfg.badgeIdleTextColor = idleTextWell.color.hexString
        cfg.badgeIdleBlinkEnabled = badgeIdleBlinkCheck.state == .on
        cfg.badgeIdleBlinkSpeed = Double(badgeIdleBlinkSpeedField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 1.0
        cfg.optFrameRateLeft = optFrameRateLeftPopup.indexOfSelectedItem == 1 ? 60 : 30
        cfg.optFrameRateRow1 = optFrameRateRow1Popup.indexOfSelectedItem == 1 ? 60 : 30
        cfg.optFrameRateRow2 = optFrameRateRow2Popup.indexOfSelectedItem == 1 ? 60 : 30
        cfg.optFrameRateMenu = optFrameRateMenuPopup.indexOfSelectedItem == 1 ? 60 : 30
        cfg.optNoTextShadow = optNoShadowCheck.state == .on
        cfg.optNoBrightnessFilter = optNoFilterCheck.state == .on
        cfg.optSlowDomUpdate = optPriceUpdatePopup.indexOfSelectedItem == 0
        cfg.optOpaqueBackground = optOpaqueBgCheck.state == .on
        cfg.optStopBadgeBlink = optStopBadgeBlinkCheck.state == .on
        cfg.resourceOptVersion = 3
        cfg.refreshInterval = min(300, max(5, Double(refreshIntervalField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 15))
        cfg.alertCooldown = min(86400, max(0, Double(alertCooldownField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0))
        cfg.presets = loadConfig().presets  // 새로 만든 Config라 프리셋이 사라지지 않게 보존
        return cfg
    }

    // 레이아웃 모드: 바꾸는 즉시 저장하고 실시간 적용한다.
    // 설정창의 다른 미저장 입력값은 건드리지 않는다 (레이아웃 값만 저장).
    @objc func layoutModeChanged() {
        var cfg = loadConfig()
        cfg.layoutMode = ["mixed", "big", "rows"][max(0, min(2, layoutModePopup.indexOfSelectedItem))]
        saveConfig(cfg)
        let mode = cfg.layoutMode
        guard webView != nil else { loadTicker(); return }
        webView.evaluateJavaScript(
            "window.__setLayoutMode ? (window.__setLayoutMode('\(mode)'), true) : false"
        ) { [weak self] result, _ in
            // 페이지가 아직 안 떴으면 전체를 다시 불러 새 모드로 그린다
            if (result as? NSNumber)?.boolValue != true { self?.loadTicker() }
        }
    }

    // 티커 위치: 바꾸는 즉시 저장하고 창만 옮긴다 (재로드 없음).
    // 설정창의 다른 미저장 입력값은 건드리지 않는다 (위치 값만 저장).
    @objc func tickerPositionChanged() {
        var cfg = loadConfig()
        cfg.tickerPosition = tickerPositionPopup.indexOfSelectedItem == 1 ? "top" : "bottom"
        saveConfig(cfg)
        applyTickerWindowFrame()
    }

    // 저사양 최적화 항목: 바꾸는 즉시 저장하고 실시간 적용한다.
    // 설정창의 다른 미저장 입력값은 건드리지 않는다 (최적화 값만 저장).
    @objc func toggleResourceOpt() {
        var cfg = loadConfig()
        cfg.optFrameRateLeft = optFrameRateLeftPopup.indexOfSelectedItem == 1 ? 60 : 30
        cfg.optFrameRateRow1 = optFrameRateRow1Popup.indexOfSelectedItem == 1 ? 60 : 30
        cfg.optFrameRateRow2 = optFrameRateRow2Popup.indexOfSelectedItem == 1 ? 60 : 30
        cfg.optFrameRateMenu = optFrameRateMenuPopup.indexOfSelectedItem == 1 ? 60 : 30
        cfg.optNoTextShadow = optNoShadowCheck.state == .on
        cfg.optNoBrightnessFilter = optNoFilterCheck.state == .on
        cfg.optSlowDomUpdate = optPriceUpdatePopup.indexOfSelectedItem == 0
        cfg.optOpaqueBackground = optOpaqueBgCheck.state == .on
        cfg.optStopBadgeBlink = optStopBadgeBlinkCheck.state == .on
        cfg.resourceOptVersion = 3
        saveConfig(cfg)
        applyResourceOptionsLive(cfg)
    }
    func applyResourceOptionsLive(_ cfg: Config) {
        // 배경 불투명: 창 합성 방식부터 바꾼다
        window.isOpaque = cfg.optOpaqueBackground
        window.backgroundColor = cfg.optOpaqueBackground
            ? (NSColor(hex: safeColor(cfg.bgColor, fallback: "#000000")) ?? .black)
            : .clear
        // 메뉴바 티커 프레임률은 재시작 없이 레이어에 바로 적용
        menuTicker?.setFrameRate(cfg.optFrameRateMenu)
        // 웹 화면 쪽 항목은 JS로 넘겨 페이지 재로드 없이 반영한다
        let opts: [String: Any] = [
            "frameRates": [
                "left": cfg.optFrameRateLeft,
                "row1": cfg.optFrameRateRow1,
                "row2": cfg.optFrameRateRow2,
            ],
            "noTextShadow": cfg.optNoTextShadow,
            "noBrightnessFilter": cfg.optNoBrightnessFilter,
            "brightness": min(2.0, max(0.2, cfg.brightness)),
            "domFlushMs": cfg.optSlowDomUpdate ? 500 : 200,
            "bgRGBA": backgroundRGBA(cfg),
            "stopBadgeBlink": cfg.optStopBadgeBlink,
            "badgeSpeed": max(0.2, cfg.badgeSpeed),
            "badgeIdleBlinkSpeed": min(60, max(0.2, cfg.badgeIdleBlinkSpeed)),
        ]
        if let json = jsonText(opts) {
            webView?.evaluateJavaScript(
                "window.__setResourceOptions && window.__setResourceOptions(\(json))",
                completionHandler: nil)
        }
    }

    @objc func saveEditor() {
        let savedScrollOrigin = editorRightScroll?.contentView.bounds.origin
        let previousLanguage = loadConfig().language
        let cfg = currentEditorConfig()
        appLanguage = cfg.language
        saveConfig(cfg)
        // 언어 변경 반영: 메뉴 제목 갱신 + 설정 창 다시 열기
        let menuTitles = ["Dock TickerTape (WebView)", "", "Settings…", "Refresh", "", "Launch at Login", "About Dock TickerTape (WebView)", "Quit Dock TickerTape (WebView)"]
        if let menu = statusItem.menu {
            for (i, item) in menu.items.enumerated() where i < menuTitles.count && !menuTitles[i].isEmpty {
                item.title = T(menuTitles[i])
            }
        }
        applyTickerWindowFrame()
        loadTicker()
        updateMenuTicker()
        applyResourceOptionsLive(cfg)
        // 언어가 바뀐 경우에만 설정 창을 다시 그림 (스크롤 위치 유지)
        if cfg.language != previousLanguage, let w = editorWindow {
            w.close()
            editorWindow = nil
            openEditor()
        }
        if let origin = savedScrollOrigin, let scroll = editorRightScroll {
            DispatchQueue.main.async {
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }
}

extension AppDelegate: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { searchResults.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let field = NSTextField(labelWithString: searchResults[row].display)
        field.font = NSFont.systemFont(ofSize: 12)
        field.lineBreakMode = .byTruncatingTail
        return field
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// 복사/붙여넣기 단축키를 위한 Edit 메뉴
let mainMenu = NSMenu()
let appMenuItem = NSMenuItem()
mainMenu.addItem(appMenuItem)
let editMenuItem = NSMenuItem()
editMenuItem.submenu = {
    let m = NSMenu(title: "Edit")
    m.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
    m.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
    m.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
    m.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
    return m
}()
mainMenu.addItem(editMenuItem)
app.mainMenu = mainMenu
let delegate = AppDelegate()
app.delegate = delegate
app.run()
