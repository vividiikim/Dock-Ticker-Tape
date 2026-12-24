import AppKit
import QuartzCore

// MARK: - 네이티브 티커 렌더러
//
// 기존 WebView(WKWebView + ticker_template.html) 렌더링을 대체한다.
// 핵심: 종목 1개를 이미지로 한 번 렌더링해 복사본 레이어들이 공유하고,
// 스트립(섹션) 레이어의 위치만 이동시킨다. 60fps는 Core Animation
// 컴포지터가, 30fps는 1/30초 타이머가 위치만 갱신하므로 매 프레임
// HTML/CSS 레이아웃·페인트가 일어나지 않는다.
// 배지/티커 깜빡임/구역 플래시/알림 판정은 기존 JS 로직을 그대로 옮겼다.

struct NativeSymbolInfo {
    var proName: String
    var title: String
    var logo: String?
    var key: String
    var srcLabel: String
}

struct NativeQuoteUpdate {
    var key: String
    var price: Double
    var pct: Double
    var source: String
    var mode: String  // live / polling
    var at: Date
}

final class NativeTickerView: NSView, CAAnimationDelegate {
    // 알림/메뉴바 깜빡임 요청 (기존 JS -> Swift "alert" 메시지 대체)
    var onAlert: ((String, String, Bool, Bool) -> Void)?

    private var cfg: Config?
    private var latest: [String: NativeQuoteUpdate] = [:]
    private var keyError: [String: (source: String, at: Date)] = [:]

    // 배지/깜빡임/알림 상태 (JS badgeState/flashState/alertState 포팅)
    private var badgeState: [String: (show: Bool, until: Date)] = [:]
    private var flashState: [String: (show: Bool, until: Date)] = [:]
    private var alertState: [String: (at: Date, rearmed: Bool)] = [:]
    private var badgeLists: [String: (up: [String], down: [String])] = [:]
    private var badgeDir: [String: String] = [:]
    // 배지 교대는 1초 타이머 폴링이 아니라 깜빡임 주기 경계(가장 어두운
    // 지점)에 맞춘 일회성 타이머로 한다. 원래 WebView의
    // animationiteration과 같은 타이밍이다 (최대 1초 늦던 것 복원).
    private var badgeAltAt: [String: CFTimeInterval] = [:]
    private var badgeCycleStart: [String: CFTimeInterval] = [:]
    private var badgeBlinkCycle: [String: Double] = [:]
    private var badgeCycleTimers: [String: Timer] = [:]
    private var badgeBlinkAnimCycle: [String: Double] = [:]
    private var badgeBlinkAnimOpacity: [String: Double] = [:]
    private var badgeShownDir: [String: String] = [:]
    private var secFlashAgg: [String: (up: Bool, down: Bool)] = [:]
    private var secFlashDir: [String: String] = [:]
    private var secFlashShown: [String: String] = [:]
    private var secCycleStart: [String: CFTimeInterval] = [:]
    private var secCycleTimers: [String: Timer] = [:]
    private var glowHex: [String: String] = [:]
    private var glowImageSig: [String: String] = [:]
    private var secFlashPhaseSig: [String: String] = [:]

    private var badgeTimer: Timer?
    private var badgeRenderSig: [String: String] = [:]
    private var pausedAll = false
    private var lastWidth: CGFloat = 0

    // 로고 이미지 캐시 (URL/데이터 URI -> 이미지). 실패한 것도 기록해 재시도 방지.
    private var logoCache: [String: NSImage] = [:]
    private var logoFailed: Set<String> = []
    private var logoPending: Set<String> = []
    private var logoBitmapCache: [String: CGImage] = [:]

    // MARK: 섹션 상태
    private final class Section {
        let id: String  // left / row1 / row2
        var symbols: [NativeSymbolInfo] = []
        var speed: Double = 100       // 한 바퀴 초
        var offset: Double = 0        // 세로 오프셋 (+아래)
        var logoOn = true
        var logoSize: Double = 30
        var fontSize: Double = 13
        var gap: Double = 16
        var srcOn = true
        var badgeOn = true
        var widthSetting: Double = 0  // row 전용 종목 최소 너비 설정
        var frameRate = 30

        let box = CALayer()           // 클리핑 박스 (row는 오른쪽 박스 안의 절반)
        let strip = CALayer()         // 이동하는 스트립
        var itemImages: [CGImage?] = []
        var naturalWidths: [CGFloat] = []
        var itemHeights: [CGFloat] = []
        var frozenWidths: [CGFloat] = []
        var copyW: CGFloat = 0
        var copies = 2
        // 스트립 비트맵 세그먼트: 종목별 레이어(기본 104개 x 복사본 2 = 208개)를
        // 섹션당 세그먼트 레이어 몇 개로 합친다. 종목 이미지는 세그먼트 비트맵에
        // 그려 넣고, 합성기는 세그먼트 레이어만 이동시킨다. 세그먼트 너비는
        // GPU 텍스처 한계(16384px)를 넘지 않게 2500pt로 제한한다.
        var segmentReps: [NSBitmapImageRep] = []
        var segmentLayers: [[CALayer]] = []  // 세그먼트 -> 복사본 레이어들
        var dirtySegments: Set<Int> = []
        var flashOverlays: [Int: [CALayer]] = [:]  // 깜빡이는 종목만 배경 레이어
        var flashOverlaySig: [Int: String] = [:]  // 방향+색+밝기 서명 (방향 전환 시 위상 유지 재색상)
        var flashDir: [String?] = []  // 종목별 현재 깜빡임 방향 (nil/up/down)
        var srcState: [String] = []   // 종목별 출처 라벨+상태 서명 (재렌더 판단)
        var renderedSig: [String] = []  // 표시값 서명: 같으면 비트맵 재렌더 생략
        var lastRelayoutAt: Date = .distantPast
        var dirtyIndices: Set<Int> = []  // 화면 밖이라 재렌더를 미룬 종목
        var itemOffsets: [CGFloat] = []  // 복사본 내 종목 시작 x (frozenWidths 누적)
        var offsetPx: CGFloat = 0     // 현재 이동량 (0..<copyW)
        var animSteps = 0             // 이산 키프레임 값 개수 (60fps면 0)
        var running = false
        // 동일 기하 relayout 조기 반환 판단용: 종목 이미지 세대와 마지막 배치 기하
        var itemsGen = 0
        var builtItemsGen = -1
        var lastRelayoutViewW: CGFloat = -1
        var lastRelayoutStripH: CGFloat = -1
        var lastRelayoutScale: CGFloat = 0
        init(id: String) { self.id = id }
    }

    private let leftSection = Section(id: "left")
    private let row1Section = Section(id: "row1")
    private let row2Section = Section(id: "row2")
    private var sections: [Section] { [leftSection, row1Section, row2Section] }

    // 구역 컨테이너 (sec-left / sec-right에 대응)
    private let leftBox = CALayer()
    private let rightBox = CALayer()
    private let leftFlashBg = CALayer()
    private let rightFlashBg = CALayer()
    private let leftGlow = CALayer()
    private let rightGlow = CALayer()
    // 배지: 섹션 id -> 방향(up/down/idle) -> (배경, 텍스트)
    private var badgeLayers: [String: [String: (bg: CALayer, text: CATextLayer)]] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // 루트/구역 박스의 masksToBounds는 섹션 박스 클리핑과 중복이다.
        // 클리핑 레이어가 겹겹이 쌓이면 WindowServer가 오프스크린 합성을
        // 반복하므로, 클리핑은 섹션 박스 한 겹만 남긴다.
        layerContentsRedrawPolicy = .never
        for box in [leftBox, rightBox] {
            box.isOpaque = false
            layer?.addSublayer(box)
        }
        leftBox.addSublayer(leftFlashBg)
        rightBox.addSublayer(rightFlashBg)
        leftSection.box.masksToBounds = true
        row1Section.box.masksToBounds = true
        row2Section.box.masksToBounds = true
        leftBox.addSublayer(leftSection.box)
        rightBox.addSublayer(row1Section.box)
        rightBox.addSublayer(row2Section.box)
        for sec in sections {
            sec.strip.anchorPoint = CGPoint(x: 0, y: 0)
            sec.strip.isOpaque = false
            sec.box.isOpaque = false
            sec.box.addSublayer(sec.strip)
        }
        // 배지 레이어 (구역 박스 안, 스트립 위)
        for sec in sections {
            var dict: [String: (bg: CALayer, text: CATextLayer)] = [:]
            for dir in ["up", "down", "idle"] {
                // 배지는 원래 WebView 구조 그대로: 둥근 배경 레이어 + 글자
                // 레이어를 그룹 투명도(badgeOpacity)로 묶고, 깜빡임은 그룹
                // opacity 하나로 한다. 비트맵으로 구우면 글자 아래 배경이
                // 비쳐 색이 탁해진다. CPU 범인은 메뉴바 뷰였음이 실측으로
                // 확정돼 품질 구조로 되돌린다 (배지는 섹션당 1개만 표시).
                let bg = CALayer()
                bg.isHidden = true
                bg.isOpaque = false
                bg.cornerRadius = 8
                let text = CATextLayer()
                text.isHidden = true
                text.alignmentMode = .center
                text.truncationMode = .none
                text.isWrapped = false
                bg.addSublayer(text)
                dict[dir] = (bg, text)
                (sec.id == "left" ? leftBox : rightBox).addSublayer(bg)
            }
            badgeLayers[sec.id] = dict
        }
        for glow in [leftGlow, rightGlow] {
            // 테두리 빛남은 원래 CSS box-shadow inset(안쪽 2px 테두리 +
            // 안쪽 18px 블러) 그대로 비트맵으로 굽는다. 바깥 그림자로
            // 근사하면 빛이 구역 밖으로 새어 나간다.
            glow.isHidden = true
            glow.isOpaque = false
            glow.contentsGravity = .resize
        }
        leftBox.addSublayer(leftGlow)
        rightBox.addSublayer(rightGlow)
        lastWidth = bounds.width
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        badgeTimer?.invalidate()
        badgeCycleTimers.values.forEach { $0.invalidate() }
        secCycleTimers.values.forEach { $0.invalidate() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window = window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(occlusionChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            occlusionChanged()
        }
    }
    @objc private func occlusionChanged() {
        let visible = window?.occlusionState.contains(.visible) ?? true
        setPausedAll(!visible)
    }
    private func setPausedAll(_ paused: Bool) {
        guard paused != pausedAll else { return }
        pausedAll = paused
        if paused {
            // 가려진 동안 배지/플래시 시각 애니메이션도 멈춘다 (알림 판정은 유지)
            for sec in sections { stopSectionVisuals(sec) }
            stopContainerVisuals("sec-left")
            stopContainerVisuals("sec-right")
        }
        for sec in sections {
            if paused {
                sec.offsetPx = currentOffset(sec)
                stopAnimation(sec)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                sec.strip.position.x = -sec.offsetPx
                CATransaction.commit()
            } else if sectionVisible(sec) {
                startAnimation(sec)
            }
        }
        if !paused { resumeVisuals() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - lastWidth) > 0.5
        super.setFrameSize(newSize)
        guard cfg != nil else { lastWidth = newSize.width; return }
        layoutContainers()
        if widthChanged {
            // 너비가 실제로 바뀐 경우에만 다시 배치 (진행 위치 유지).
            // 독을 내리고 올리는 높이 변경만으로는 스트립을 건드리지 않는다.
            for sec in sections where sectionVisible(sec) {
                relayout(sec, preserveOffset: true)
            }
        }
        lastWidth = newSize.width
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard cfg != nil else { return }
        for sec in sections { renderAllItems(sec) }
        for sec in sections where sectionVisible(sec) { relayout(sec, preserveOffset: true) }
    }

    // MARK: - 외부 인터페이스

    func configure(cfg: Config, left: [NativeSymbolInfo],
                   row1: [NativeSymbolInfo], row2: [NativeSymbolInfo]) {
        self.cfg = cfg
        applyBackground(cfg)
        let data: [(Section, [NativeSymbolInfo], Double, Double, Bool, Double, Double, Double, Bool, Bool, Double, Int)] = [
            (leftSection, left, cfg.speedLeft, cfg.offsetLeft, cfg.logoLeft,
             cfg.logoSizeLeft, cfg.fontSizeLeft, cfg.gapLeft, cfg.srcLeft, cfg.badgeLeft, 0, cfg.optFrameRateLeft),
            (row1Section, row1, cfg.speedRow1, cfg.offsetRow1, cfg.logoRow1,
             cfg.logoSizeRow1, cfg.fontSizeRow1, cfg.gapRow1, cfg.srcRow1, cfg.badgeRow1, cfg.widthRow1, cfg.optFrameRateRow1),
            (row2Section, row2, cfg.speedRow2, cfg.offsetRow2, cfg.logoRow2,
             cfg.logoSizeRow2, cfg.fontSizeRow2, cfg.gapRow2, cfg.srcRow2, cfg.badgeRow2, cfg.widthRow2, cfg.optFrameRateRow2),
        ]
        for (sec, syms, speed, offset, logoOn, logoSize, fontSize, gap, srcOn, badgeOn, width, fps) in data {
            sec.symbols = syms
            sec.speed = max(10, speed)
            sec.offset = offset
            sec.logoOn = logoOn
            sec.logoSize = min(80, max(8, logoSize))
            sec.fontSize = min(40, max(8, fontSize))
            sec.gap = min(120, max(0, gap))
            sec.srcOn = srcOn
            sec.badgeOn = badgeOn
            sec.widthSetting = width
            sec.frameRate = fps >= 60 ? 60 : 30
            sec.offsetPx = 0
            sec.flashDir = Array(repeating: nil, count: syms.count)
            sec.srcState = Array(repeating: "", count: syms.count)
            sec.renderedSig = Array(repeating: "", count: syms.count)
            sec.dirtyIndices = []
            renderAllItems(sec)
        }
        layoutContainers()
        for sec in sections {
            if sectionVisible(sec) {
                relayout(sec, preserveOffset: false)
            } else {
                stopAnimation(sec)
                relayout(sec, preserveOffset: false, startAnim: false)
            }
        }
        startTimers()
        refreshBadges()
    }

    func applyUpdates(_ updates: [NativeQuoteUpdate], errors: [(String, String)]) {
        for (key, source) in errors {
            keyError[key] = (source: source, at: Date())
        }
        var changedKeys = Set<String>()
        for u in updates {
            guard u.price.isFinite, u.pct.isFinite, !u.source.isEmpty else { continue }
            latest[u.key] = u
            keyError[u.key] = nil
            changedKeys.insert(u.key)
        }
        if changedKeys.isEmpty && errors.isEmpty { return }
        // 바뀐 종목만 다시 렌더링해 복사본 레이어에 교체한다.
        // 핵심 절감: 레이아웃 모드로 숨은 섹션과, 화면 밖에 있는 종목은
        // 비트맵 재렌더를 하지 않는다. 종목이 100개가 넘어도 화면에 보이는
        // 건 섹션당 열 개 남짓이라, 전 종목을 초당 2회 다시 그리는 게
        // 앱 CPU의 주범이었다. 미룬 종목은 dirty로 표시해 화면에 들어올 때
        // 1초 타이머가 그린다.
        for sec in sections {
            guard sectionVisible(sec) else {
                for (i, s) in sec.symbols.enumerated() where changedKeys.contains(s.key) {
                    sec.dirtyIndices.insert(i)
                }
                continue
            }
            var needRelayout = false
            // presentation()은 레이어 트리 전체 복사본을 만든다. 종목마다 부르면
            // 플러시당 수십 번 트리를 복사하게 되므로 섹션당 한 번만 읽는다.
            let offset = currentOffset(sec)
            for (i, s) in sec.symbols.enumerated() where changedKeys.contains(s.key) {
                guard itemNearVisible(sec, i, offset: offset) else {
                    sec.dirtyIndices.insert(i)
                    continue
                }
                sec.dirtyIndices.remove(i)
                let oldNatural = i < sec.naturalWidths.count ? sec.naturalWidths[i] : 0
                let rendered = renderItem(sec, i)
                let frozen = i < sec.frozenWidths.count ? sec.frozenWidths[i] : 0
                if sec.naturalWidths[i] > frozen + 1 && frozen > 0 {
                    // 고정 너비보다 내용이 커졌으면 겹치기 전에 즉시 재측정
                    needRelayout = true
                } else if abs(sec.naturalWidths[i] - oldNatural) > 0.5 && frozen == 0 {
                    needRelayout = true
                }
                // 표시값 서명이 같아 재렌더를 생략했으면 레이어 교체도 생략한다.
                // 무조건 contents를 다시 넣으면 복사본마다 합성 무효화가 일어난다.
                if rendered { swapItemImage(sec, i) }
            }
            // 너비 초과 시 전체 레이어 재구성은 비싸므로 5초에 한 번만.
            // 그 사이에는 이미지 교체만 하고, 넘친 부분은 간격 영역에 그려진다.
            publishDirtySegments(sec)
            if needRelayout && sectionVisible(sec)
                && Date().timeIntervalSince(sec.lastRelayoutAt) >= 5 {
                relayout(sec, preserveOffset: true)
            }
        }
        // 연결 상태 색상은 1초 배지 타이머가 갱신한다 (플러시마다 전 종목 스캔 금지)
    }

    func setLayoutMode(_ mode: String) {
        guard var cfg = cfg else { return }
        cfg.layoutMode = ["mixed", "big", "rows"].contains(mode) ? mode : "mixed"
        self.cfg = cfg
        layoutContainers()
        // 숨은 동안 미뤄 둔 재렌더를 보이는 섹션부터 반영한다
        renderDirtyVisible()
        for sec in sections {
            if sectionVisible(sec) {
                relayout(sec, preserveOffset: true)
            } else {
                sec.offsetPx = currentOffset(sec)
                stopAnimation(sec)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                sec.strip.position.x = -sec.offsetPx
                CATransaction.commit()
            }
        }
        refreshBadges()
    }

    func applyResourceOptions(_ newCfg: Config) {
        guard var cfg = cfg else { return }
        let shadowChanged = cfg.optNoTextShadow != newCfg.optNoTextShadow
        let filterChanged = cfg.optNoBrightnessFilter != newCfg.optNoBrightnessFilter
            || cfg.brightness != newCfg.brightness
        let blinkChanged = cfg.optStopBadgeBlink != newCfg.optStopBadgeBlink
        cfg.optFrameRateLeft = newCfg.optFrameRateLeft
        cfg.optFrameRateRow1 = newCfg.optFrameRateRow1
        cfg.optFrameRateRow2 = newCfg.optFrameRateRow2
        cfg.optNoTextShadow = newCfg.optNoTextShadow
        cfg.optNoBrightnessFilter = newCfg.optNoBrightnessFilter
        cfg.optSlowDomUpdate = newCfg.optSlowDomUpdate
        cfg.optOpaqueBackground = newCfg.optOpaqueBackground
        cfg.optStopBadgeBlink = newCfg.optStopBadgeBlink
        cfg.brightness = newCfg.brightness
        cfg.bgColor = newCfg.bgColor
        cfg.bgOpacity = newCfg.bgOpacity
        self.cfg = cfg
        applyBackground(cfg)
        if shadowChanged || filterChanged {
            for sec in sections {
                renderAllItems(sec)
                for i in sec.symbols.indices { swapItemImage(sec, i) }
                publishDirtySegments(sec)
            }
        }
        let rates = ["left": cfg.optFrameRateLeft, "row1": cfg.optFrameRateRow1,
                     "row2": cfg.optFrameRateRow2]
        for sec in sections {
            let fps = (rates[sec.id] ?? 30) >= 60 ? 60 : 30
            if fps != sec.frameRate {
                sec.frameRate = fps
                if sectionVisible(sec) && !pausedAll {
                    sec.offsetPx = currentOffset(sec)
                    startAnimation(sec)
                }
            }
        }
        if blinkChanged {
            badgeCycleTimers.values.forEach { $0.invalidate() }
            badgeCycleTimers = [:]
            badgeCycleStart = [:]
            badgeAltAt = [:]
            secCycleTimers.values.forEach { $0.invalidate() }
            secCycleTimers = [:]
            secCycleStart = [:]
            badgeShownDir = [:]
            secFlashShown = [:]
            refreshBadges()
        } else if shadowChanged {
            refreshBadges()
        }
    }

    // MARK: - 레이아웃

    private func sectionVisible(_ sec: Section) -> Bool {
        let mode = cfg?.layoutMode ?? "mixed"
        if mode == "big" { return sec.id == "left" }
        if mode == "rows" { return sec.id != "left" }
        return true
    }

    // 배지/플래시 시각 애니메이션이 돌아도 되는 상태인지 (숨은 섹션/가려짐 제외).
    // 알림 판정(refreshBadges의 집계/쿨다운)은 이 게이트와 무관하게 계속 돈다.
    private func visualsActive(_ sec: Section) -> Bool {
        sectionVisible(sec) && !pausedAll
    }
    private func containerVisualsActive(_ cid: String) -> Bool {
        if pausedAll { return false }
        let mode = cfg?.layoutMode ?? "mixed"
        if cid == "sec-left" { return mode != "rows" }
        return mode != "big"
    }
    private func stopSectionVisuals(_ sec: Section) {
        if let dict = badgeLayers[sec.id] {
            for dir in dict.keys {
                guard let badge = dict[dir] else { continue }
                if !badge.bg.isHidden { badge.bg.isHidden = true }
                if badge.bg.animation(forKey: "blink") != nil {
                    badge.bg.removeAnimation(forKey: "blink")
                }
                // 재개 시 깜빡임을 다시 걸 수 있게 서명을 비운다
                badgeRenderSig[sec.id + "/" + dir] = nil
                badgeBlinkAnimCycle[sec.id + "/" + dir] = nil
                badgeBlinkAnimOpacity[sec.id + "/" + dir] = nil
            }
        }
        cancelBadgeCycleTimer(sec.id)
        badgeCycleStart[sec.id] = nil
        badgeAltAt[sec.id] = nil
        badgeShownDir[sec.id] = nil
        // flashDir 상태는 남기고 오버레이(애니메이션)만 제거한다
        for layers in sec.flashOverlays.values {
            layers.forEach { $0.removeFromSuperlayer() }
        }
        sec.flashOverlays = [:]
        sec.flashOverlaySig = [:]
    }
    private func stopContainerVisuals(_ cid: String) {
        let flashBg = cid == "sec-left" ? leftFlashBg : rightFlashBg
        let glow = cid == "sec-left" ? leftGlow : rightGlow
        if !flashBg.isHidden { flashBg.isHidden = true }
        if !glow.isHidden { glow.isHidden = true }
        if flashBg.animation(forKey: "secFlash") != nil {
            flashBg.removeAnimation(forKey: "secFlash")
        }
        if glow.animation(forKey: "secFlash") != nil {
            glow.removeAnimation(forKey: "secFlash")
        }
        cancelSecCycleTimer(cid)
        secCycleStart[cid] = nil
        secFlashPhaseSig[cid] = nil
        secFlashShown[cid] = nil
    }
    private func resumeVisuals() {
        guard !pausedAll else { return }
        for sec in sections where sectionVisible(sec) {
            applyFlashLayers(sec)
            applyBadgePhase(sec.id)
        }
        for cid in ["sec-left", "sec-right"] where containerVisualsActive(cid) {
            applySectionPhase(cid)
        }
    }

    private func applyBackground(_ cfg: Config) {
        let color = NSColor(hex: cfg.bgColor) ?? .black
        let c = color.usingColorSpace(.sRGB) ?? color
        let alpha = cfg.optOpaqueBackground
            ? 1.0
            : min(1, max(0, cfg.bgOpacity)) * Double(c.alphaComponent)
        layer?.backgroundColor = c.withAlphaComponent(CGFloat(alpha)).cgColor
        layer?.isOpaque = alpha >= 0.999
    }

    private func layoutContainers() {
        let w = bounds.width, h = bounds.height
        let mode = cfg?.layoutMode ?? "mixed"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch mode {
        case "big":
            leftBox.frame = CGRect(x: 0, y: 0, width: w, height: h)
            leftBox.isHidden = false
            rightBox.isHidden = true
        case "rows":
            rightBox.frame = CGRect(x: 0, y: 0, width: w, height: h)
            rightBox.isHidden = false
            leftBox.isHidden = true
        default:
            let leftW = w * 0.335
            leftBox.frame = CGRect(x: 0, y: 0, width: leftW, height: h)
            rightBox.frame = CGRect(x: leftW, y: 0, width: w - leftW, height: h)
            leftBox.isHidden = false
            rightBox.isHidden = false
        }
        leftFlashBg.frame = leftBox.bounds
        rightFlashBg.frame = rightBox.bounds
        leftGlow.frame = leftBox.bounds
        rightGlow.frame = rightBox.bounds
        refreshGlowImages()
        leftSection.box.frame = leftBox.bounds
        // row1이 위쪽 절반, row2가 아래쪽 절반 (AppKit 좌표는 아래가 원점)
        row1Section.box.frame = CGRect(x: 0, y: h / 2, width: rightBox.bounds.width, height: h / 2)
        row2Section.box.frame = CGRect(x: 0, y: 0, width: rightBox.bounds.width, height: h / 2)
        for sec in sections { positionStripY(sec) }
        layoutBadges()
        CATransaction.commit()
    }

    private func stripHeight(_ sec: Section) -> CGFloat {
        sec.itemHeights.max() ?? CGFloat(sec.fontSize * 1.25 + 4)
    }
    private func positionStripY(_ sec: Section) {
        let boxH = sec.box.bounds.height
        let sh = stripHeight(sec)
        // offset 양수 = 아래로 이동 (CSS top 오프셋과 동일 방향)
        // bounds 너비를 한 바퀴 전체(수만 pt)로 두지 않는다. anchorPoint.x=0이라
        // 너비는 위치에 영향이 없고, 복사본은 bounds 밖에서도 그려지며 박스가 클리핑한다.
        sec.strip.bounds = CGRect(x: 0, y: 0, width: sec.box.bounds.width, height: sh)
        sec.strip.position.y = (boxH - sh) / 2 - CGFloat(sec.offset)
    }

    private func layoutBadges() {
        guard let cfg = cfg else { return }
        for sec in sections {
            guard let dict = badgeLayers[sec.id] else { continue }
            let container = sec.id == "left" ? leftBox : rightBox
            let ch = container.bounds.height
            for dir in ["up", "down", "idle"] {
                guard let badge = dict[dir] else { continue }
                let bx: Double, by: Double
                switch (sec.id, dir) {
                case ("left", "down"):
                    bx = cfg.badgePositionLinked ? cfg.badgeXLeftUp : cfg.badgeXLeftDown
                    by = cfg.badgePositionLinked ? cfg.badgeYLeftUp : cfg.badgeYLeftDown
                case ("left", _): bx = cfg.badgeXLeftUp; by = cfg.badgeYLeftUp
                case ("row1", "down"):
                    bx = cfg.badgePositionLinked ? cfg.badgeXRow1Up : cfg.badgeXRow1Down
                    by = cfg.badgePositionLinked ? cfg.badgeYRow1Up : cfg.badgeYRow1Down
                case ("row1", _): bx = cfg.badgeXRow1Up; by = cfg.badgeYRow1Up
                case ("row2", "down"):
                    bx = cfg.badgePositionLinked ? cfg.badgeXRow2Up : cfg.badgeXRow2Down
                    by = cfg.badgePositionLinked ? cfg.badgeYRow2Up : cfg.badgeYRow2Down
                default: bx = cfg.badgeXRow2Up; by = cfg.badgeYRow2Up
                }
                let size = badge.bg.bounds.size
                // CSS: top 2px (row2는 top 50%), left 4px, translate(bx, by)
                let topFromTop: CGFloat = sec.id == "row2" ? ch / 2 : 2
                badge.bg.frame = CGRect(x: 4 + CGFloat(bx),
                                        y: ch - topFromTop - size.height - CGFloat(by),
                                        width: size.width, height: size.height)
            }
        }
    }

    // MARK: - 스트립 배치/애니메이션

    private func relayout(_ sec: Section, preserveOffset: Bool, startAnim: Bool = true) {
        guard !sec.symbols.isEmpty else {
            sec.strip.sublayers?.forEach { $0.removeFromSuperlayer() }
            sec.segmentReps = []
            sec.segmentLayers = []
            sec.flashOverlays = [:]
            sec.flashOverlaySig = [:]
            sec.copyW = 0
            sec.builtItemsGen = -1
            sec.lastRelayoutViewW = -1
            stopAnimation(sec)
            return
        }
        // 한 바퀴 동안 종목 너비 고정: 현재 자연 너비를 얼린다.
        let newFrozen = sec.symbols.indices.map { i in
            var w = sec.naturalWidths[i]
            if sec.id != "left" {
                w = max(w, min(CGFloat(sec.widthSetting), 240))
            }
            return max(w, 1)
        }
        let newCopyW = newFrozen.reduce(0, +)
        guard newCopyW > 0 else {
            sec.frozenWidths = newFrozen
            sec.copyW = newCopyW
            return
        }
        let viewW = sec.box.bounds.width
        let shEarly = stripHeight(sec)
        let scaleEarly = backingScale
        let segCountEarly = max(1, Int(ceil(newCopyW / Self.segmentWidth)))
        // 동일 기하 + 종목 이미지 세대 동일이면 레이어/이미지를 그대로 재사용한다.
        // 플래시 오버레이도 건드리지 않아 깜빡임 위상이 리셋되지 않는다.
        // (renderAllItems가 세대를 올리므로 설정 변경/백킹 스케일 변경은 재구성된다.)
        if newFrozen == sec.frozenWidths && newCopyW == sec.copyW
            && viewW == sec.lastRelayoutViewW && shEarly == sec.lastRelayoutStripH
            && scaleEarly == sec.lastRelayoutScale
            && sec.builtItemsGen == sec.itemsGen
            && !sec.segmentLayers.isEmpty
            && sec.segmentReps.count == segCountEarly {
            sec.lastRelayoutAt = Date()
            if !preserveOffset {
                stopAnimation(sec)
                sec.offsetPx = 0
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                sec.strip.position.x = 0
                CATransaction.commit()
            }
            positionStripY(sec)
            if startAnim && sectionVisible(sec) && !pausedAll && !sec.running {
                startAnimation(sec)
            } else if !startAnim && sec.running {
                sec.offsetPx = currentOffset(sec)
                stopAnimation(sec)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                sec.strip.position.x = -sec.offsetPx
                CATransaction.commit()
            }
            return
        }
        sec.lastRelayoutAt = Date()
        let savedOffset = preserveOffset ? currentOffset(sec) : 0
        stopAnimation(sec)
        sec.frozenWidths = newFrozen
        sec.copyW = newCopyW
        sec.itemOffsets = []
        var acc: CGFloat = 0
        for w in sec.frozenWidths { sec.itemOffsets.append(acc); acc += w }
        sec.copies = max(2, Int(ceil((viewW + sec.copyW) / sec.copyW)))
        // 세그먼트 비트맵 재구성: 종목 이미지를 세그먼트에 그려 넣고
        // 복사본마다 세그먼트 레이어만 만든다 (종목별 레이어 없음).
        sec.strip.sublayers?.forEach { $0.removeFromSuperlayer() }
        sec.flashOverlays = [:]
        sec.flashOverlaySig = [:]
        let sh = stripHeight(sec)
        let scale = backingScale
        let segW = Self.segmentWidth
        let segCount = max(1, Int(ceil(sec.copyW / segW)))
        sec.segmentReps = []
        sec.segmentLayers = []
        for seg in 0..<segCount {
            let w = min(segW, sec.copyW - CGFloat(seg) * segW)
            if let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: max(1, Int(ceil(w * scale))),
                pixelsHigh: max(1, Int(ceil(sh * scale))),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = NSSize(width: w, height: sh)
                // 초기 비트맵을 투명으로 비운다 (종목 사이 빈 영역에 쓰레기 방지)
                if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = ctx
                    ctx.compositingOperation = .copy
                    NSColor.clear.setFill()
                    NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                sec.segmentReps.append(rep)
            }
        }
        for i in sec.symbols.indices { drawItemIntoSegments(sec, i) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for seg in 0..<sec.segmentReps.count {
            let w = min(segW, sec.copyW - CGFloat(seg) * segW)
            var layers: [CALayer] = []
            for copy in 0..<sec.copies {
                let layerX = CGFloat(copy) * sec.copyW + CGFloat(seg) * segW
                // 이동 범위는 0..<-copyW라 x >= copyW+viewW인 레이어는
                // 어느 위치에서도 화면에 들어오지 않는다. 만들지 않는다.
                if layerX >= sec.copyW + viewW { continue }
                let layer = CALayer()
                layer.anchorPoint = CGPoint(x: 0, y: 0)
                layer.frame = CGRect(x: layerX,
                                     y: 0, width: w, height: sh)
                layer.contents = sec.segmentReps[seg].cgImage
                layer.contentsScale = scale
                layer.contentsGravity = .left
                layer.isOpaque = false
                sec.strip.addSublayer(layer)
                layers.append(layer)
            }
            sec.segmentLayers.append(layers)
        }
        sec.dirtySegments = []
        CATransaction.commit()
        sec.lastRelayoutViewW = viewW
        sec.lastRelayoutStripH = sh
        sec.lastRelayoutScale = scale
        sec.builtItemsGen = sec.itemsGen
        sec.offsetPx = sec.copyW > 0 ? savedOffset.truncatingRemainder(dividingBy: sec.copyW) : 0
        if sec.offsetPx < 0 { sec.offsetPx += sec.copyW }
        positionStripY(sec)
        sec.strip.position.x = -sec.offsetPx
        applyFlashLayers(sec)
        if startAnim && sectionVisible(sec) && !pausedAll {
            startAnimation(sec)
        }
    }

    private func currentOffset(_ sec: Section) -> CGFloat {
        guard sec.copyW > 0 else { return 0 }
        if sec.running, let pres = sec.strip.presentation() {
            var off = -pres.position.x
            off = off.truncatingRemainder(dividingBy: sec.copyW)
            return off < 0 ? off + sec.copyW : off
        }
        return sec.offsetPx
    }

    private func stopAnimation(_ sec: Section) {
        sec.strip.removeAnimation(forKey: "scroll")
        sec.running = false
    }

    private func startAnimation(_ sec: Section) {
        stopAnimation(sec)
        guard sec.copyW > 0, !sec.symbols.isEmpty else { return }
        let offset = sec.offsetPx
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sec.strip.position.x = -offset
        CATransaction.commit()
        // 60fps는 선형 CA 애니메이션, 30fps는 이산(discrete) 키프레임 CA 애니메이션.
        // 예전 30fps 타이머 방식은 초당 30번 메인 스레드를 깨워 수백 개 레이어
        // 트리를 커밋해서, 오히려 60fps 컴포지터 애니메이션보다 앱 CPU를 더 썼다.
        // 이산 키프레임은 보이는 움직임만 30fps로 끊기고 평가는 렌더 서버가 한다.
        let remaining = max(0.01, sec.speed * Double(1 - offset / sec.copyW))
        let anim: CAAnimation
        if sec.frameRate >= 60 {
            let basic = CABasicAnimation(keyPath: "position.x")
            basic.fromValue = -offset
            basic.toValue = -sec.copyW
            basic.timingFunction = CAMediaTimingFunction(name: .linear)
            anim = basic
        } else {
            let steps = min(10800, max(2, Int((remaining * 30).rounded())))
            let key = CAKeyframeAnimation(keyPath: "position.x")
            key.calculationMode = .discrete
            key.values = (0..<steps).map { i in
                NSNumber(value: Double(-offset - (sec.copyW - offset) * CGFloat(i) / CGFloat(steps)))
            }
            anim = key
        }
        sec.animSteps = sec.frameRate >= 60 ? 0 : min(10800, max(2, Int((remaining * 30).rounded())))
        anim.duration = remaining
        anim.fillMode = .forwards
        anim.isRemovedOnCompletion = false
        anim.delegate = self
        anim.setValue(sec.id, forKey: "sectionID")
        sec.running = true
        sec.strip.add(anim, forKey: "scroll")
    }

    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        guard flag, let id = anim.value(forKey: "sectionID") as? String,
              let sec = sections.first(where: { $0.id == id }) else { return }
        sec.running = false
        sec.offsetPx = 0
        guard sectionVisible(sec), !pausedAll else { return }
        // 종목 너비가 그대로면 레이어 전체 재구성 없이 다음 바퀴만 시작한다.
        let newFrozen = sec.symbols.indices.map { i in
            var w = sec.naturalWidths[i]
            if sec.id != "left" { w = max(w, min(CGFloat(sec.widthSetting), 240)) }
            return max(w, 1)
        }
        if newFrozen == sec.frozenWidths && !sec.segmentLayers.isEmpty {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sec.strip.position.x = 0
            CATransaction.commit()
            startAnimation(sec)
        } else {
            relayout(sec, preserveOffset: false)
        }
    }

    private func startTimers() {
        if badgeTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                self?.renderDirtyVisible()
                self?.refreshBadges()
                self?.updateConnectionStates()
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            badgeTimer = timer
        }
    }

    // MARK: - 종목 이미지 렌더링

    private var backingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    private func adjusted(_ color: NSColor) -> NSColor {
        guard let cfg = cfg, !cfg.optNoBrightnessFilter else { return color }
        let b = CGFloat(min(2.0, max(0.2, cfg.brightness)))
        if abs(b - 1) < 0.001 { return color }
        let c = color.usingColorSpace(.sRGB) ?? color
        return NSColor(red: min(1, c.redComponent * b),
                       green: min(1, c.greenComponent * b),
                       blue: min(1, c.blueComponent * b),
                       alpha: c.alphaComponent)
    }
    // CSS filter: brightness(b) 재현: RGB에 b를 곱하고 알파는 그대로 둔다.
    // 로고 비트맵은 종목/크기/밝기당 한 번만 만들어 캐시되므로 비용이 없다.
    private func applyBrightnessFilter(to rep: NSBitmapImageRep) {
        guard let cfg = cfg, !cfg.optNoBrightnessFilter else { return }
        let b = min(2.0, max(0.2, cfg.brightness))
        if abs(b - 1) < 0.001 { return }
        guard rep.bitsPerSample == 8, rep.samplesPerPixel == 4,
              let data = rep.bitmapData else { return }
        let alphaIndex = rep.bitmapFormat.contains(.alphaFirst) ? 0 : 3
        let nonPremultiplied = rep.bitmapFormat.contains(.alphaNonpremultiplied)
        for y in 0..<rep.pixelsHigh {
            let row = data.advanced(by: y * rep.bytesPerRow)
            for x in 0..<rep.pixelsWide {
                let p = row.advanced(by: x * 4)
                let alpha = Double(p[alphaIndex])
                for c in 0..<4 where c != alphaIndex {
                    var v = min(255.0, Double(p[c]) * b)
                    // premultiplied 픽셀은 채널이 알파를 넘으면 안 된다
                    if !nonPremultiplied { v = min(v, alpha) }
                    p[c] = UInt8(v.rounded())
                }
            }
        }
    }
    private func color(_ hex: String, _ fallback: String) -> NSColor {
        let key = hex + "|" + fallback + "|"
            + String(cfg?.optNoBrightnessFilter ?? true) + "|" + String(cfg?.brightness ?? 1)
        if let cached = colorCache[key] { return cached }
        let c = adjusted(NSColor(hex: hex) ?? NSColor(hex: fallback) ?? .white)
        if colorCache.count > 512 { colorCache.removeAll() }
        colorCache[key] = c
        return c
    }
    // 배지/구역 플래시는 CSS 밝기 필터(.item) 대상이 아니다.
    // 티커 깜빡임 배경(::before)은 .item 안이라 필터 대상이다.
    private func rawColor(_ hex: String, _ fallback: String) -> NSColor {
        NSColor(hex: hex) ?? NSColor(hex: fallback) ?? .white
    }

    // NumberFormatter 생성은 비싸므로 재사용한다 (종목마다 만들면 CPU 낭비)
    private static let fmtInt: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "en_US")
        return f
    }()
    private static let fmtOne: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 1
        f.maximumFractionDigits = 1
        f.locale = Locale(identifier: "en_US")
        return f
    }()
    private func fmtPrice(_ p: Double) -> String {
        if p >= 10000 {
            return Self.fmtInt.string(from: NSNumber(value: p)) ?? String(format: "%.0f", p)
        }
        if p >= 1000 {
            return Self.fmtOne.string(from: NSNumber(value: p)) ?? String(format: "%.1f", p)
        }
        if p >= 1 { return String(format: "%.2f", p) }
        // JS Number.toPrecision(4)와 같은 표기
        if p == 0 { return "0.000" }
        let exponent = Int(floor(log10(abs(p))))
        if exponent < -6 {
            return String(format: "%.3e", p)
        }
        let decimals = max(0, 3 - exponent)
        return String(format: "%.*f", decimals, p)
    }

    private func connClass(_ key: String, now: Date = Date()) -> String {
        guard let cfg = cfg else { return "waiting" }
        guard let v = latest[key] else {
            return keyError[key] != nil ? "stale" : "waiting"
        }
        let age = now.timeIntervalSince(v.at)
        let pollStale = max(45.0, cfg.refreshInterval * 2 + 15)
        if v.mode == "live" && age <= 30 { return "live" }
        if v.mode == "polling" && age <= pollStale { return "polling" }
        return "stale"
    }
    private func srcLabelText(_ s: NativeSymbolInfo) -> String {
        if s.srcLabel.contains("→") { return s.srcLabel }
        if let v = latest[s.key] { return v.source.uppercased() }
        return s.srcLabel
    }
    private func srcColor(_ cls: String) -> NSColor {
        guard let cfg = cfg else { return .systemYellow }
        switch cls {
        case "live": return color(cfg.srcLiveColor, "#35d07f")
        case "polling": return color(cfg.srcPollingColor, "#64b5f6")
        case "stale": return color(cfg.srcStaleColor, "#ff6b6b")
        default: return color(cfg.srcWaitingColor, "#ffbe50c7")
        }
    }

    // 텍스트 측정/색상 파싱 캐시: renderItem마다 NSString 측정과 hex 파싱을
    // 반복하면 그 자체로 CPU가 쌓인다. 제목/출처처럼 안 바뀌는 값이 대부분이다.
    private var textSizeCache: [String: NSSize] = [:]
    private var colorCache: [String: NSColor] = [:]

    private func itemNearVisible(_ sec: Section, _ index: Int, offset: CGFloat) -> Bool {
        guard sec.copyW > 0, index < sec.itemOffsets.count,
              index < sec.frozenWidths.count else { return true }
        let viewW = sec.box.bounds.width
        let margin: CGFloat = 400  // 들어오기 전에 미리 그려 둔다
        for copy in 0..<max(1, sec.copies) {
            let x = CGFloat(copy) * sec.copyW + sec.itemOffsets[index] - offset
            if x + sec.frozenWidths[index] > -margin && x < viewW + margin {
                return true
            }
        }
        return false
    }

    private func renderDirtyVisible() {
        for sec in sections where sectionVisible(sec) {
            if !sec.dirtyIndices.isEmpty {
                let offset = currentOffset(sec)
                for i in Array(sec.dirtyIndices) where itemNearVisible(sec, i, offset: offset) {
                    sec.dirtyIndices.remove(i)
                    if renderItem(sec, i) { swapItemImage(sec, i) }
                }
            }
            publishDirtySegments(sec)
        }
    }

    private func renderAllItems(_ sec: Section) {
        sec.itemsGen += 1
        sec.renderedSig = Array(repeating: "", count: sec.symbols.count)
        sec.itemImages = Array(repeating: nil, count: sec.symbols.count)
        sec.naturalWidths = Array(repeating: 0, count: sec.symbols.count)
        sec.itemHeights = Array(repeating: 0, count: sec.symbols.count)
        for i in sec.symbols.indices { _ = renderItem(sec, i) }
    }

    static let segmentWidth: CGFloat = 1024  // publish 시 세그먼트 전체 텍스처가 교체되므로 작게 유지

    // 종목 이미지를 세그먼트 비트맵에 다시 그려 넣고 세그먼트를 dirty로 표시한다.
    // 실제 레이어 교체(contents 스냅샷)는 publishDirtySegments에서 세그먼트당
    // 한 번만 한다. 종목마다 CATransaction을 커밋하면 플러시당 수십 번
    // 레이어 트리가 렌더 서버로 넘어간다.
    private func swapItemImage(_ sec: Section, _ index: Int) {
        drawItemIntoSegments(sec, index)
    }

    private func drawItemIntoSegments(_ sec: Section, _ index: Int) {
        guard index < sec.itemOffsets.count, index < sec.frozenWidths.count,
              index < sec.itemHeights.count, !sec.segmentReps.isEmpty else { return }
        let sh = stripHeight(sec)
        let scale = backingScale
        let x0 = sec.itemOffsets[index]
        let fw = sec.frozenWidths[index]
        let ih = sec.itemHeights[index]
        let y = (sh - ih) / 2
        let segW = Self.segmentWidth
        let firstSeg = max(0, Int(x0 / segW))
        let lastSeg = min(sec.segmentReps.count - 1, Int((x0 + fw - 0.5) / segW))
        guard firstSeg <= lastSeg else { return }
        for seg in firstSeg...lastSeg {
            let rep = sec.segmentReps[seg]
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            ctx.cgContext.scaleBy(x: scale, y: scale)
            let localX = x0 - CGFloat(seg) * segW
            let rect = CGRect(x: localX, y: y, width: fw, height: ih)
            // 이전 이미지를 지우고 종목 영역으로 클리핑한 뒤 새 이미지를 그린다
            ctx.compositingOperation = .copy
            NSColor.clear.setFill()
            rect.fill()
            ctx.compositingOperation = .sourceOver
            if let img = sec.itemImages[index] {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: rect).addClip()
                let nsImg = NSImage(cgImage: img,
                                    size: NSSize(width: sec.naturalWidths[index], height: ih))
                nsImg.draw(in: CGRect(x: localX, y: y,
                                      width: sec.naturalWidths[index], height: ih),
                           from: .zero, operation: .sourceOver, fraction: 1,
                           respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
            NSGraphicsContext.restoreGraphicsState()
            sec.dirtySegments.insert(seg)
        }
    }

    private func publishDirtySegments(_ sec: Section) {
        guard !sec.dirtySegments.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for seg in sec.dirtySegments where seg < sec.segmentReps.count
            && seg < sec.segmentLayers.count {
            let img = sec.segmentReps[seg].cgImage
            for layer in sec.segmentLayers[seg] { layer.contents = img }
        }
        CATransaction.commit()
        sec.dirtySegments = []
    }

    private func textSize(_ text: String, _ font: NSFont, kern: CGFloat = 0) -> NSSize {
        if text.isEmpty { return .zero }
        let key = text + "|" + font.fontName + "|" + String(Double(font.pointSize))
            + "|" + String(Double(kern))
        if let cached = textSizeCache[key] { return cached }
        var attrs: [NSAttributedString.Key: Any] = [.font: font]
        if kern != 0 { attrs[.kern] = kern }
        let size = (text as NSString).size(withAttributes: attrs)
        if textSizeCache.count > 4096 { textSizeCache.removeAll() }
        textSizeCache[key] = size
        return size
    }

    // 반환값: 실제로 비트맵을 다시 그렸으면 true (서명이 같으면 false)
    private var fontCache: [String: NSFont] = [:]
    private func cachedFont(_ size: CGFloat, _ weight: NSFont.Weight, mono: Bool = false) -> NSFont {
        let key = "\(size)|\(weight.rawValue)|\(mono)"
        if let f = fontCache[key] { return f }
        let f = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                     : NSFont.systemFont(ofSize: size, weight: weight)
        if fontCache.count > 256 { fontCache.removeAll() }
        fontCache[key] = f
        return f
    }

    @discardableResult
    private func renderItem(_ sec: Section, _ index: Int) -> Bool {
        guard let cfg = cfg, index < sec.symbols.count else { return false }
        let s = sec.symbols[index]
        let quote = latest[s.key]
        let fs = CGFloat(sec.fontSize)
        let titleFont = cachedFont(fs, .bold)
        let priceFont = cachedFont(fs, .regular, mono: true)
        let chgFont = cachedFont(max(1, fs - 1), .semibold, mono: true)
        let srcFont = cachedFont(9, .bold)
        let lineH = fs * 1.25

        let priceText = quote.map { fmtPrice($0.price) } ?? "-"
        let chgText = quote.map {
            ($0.pct >= 0 ? "▲ +" : "▼ ") + String(format: "%.2f", $0.pct) + "%"
        } ?? ""
        let srcText = sec.srcOn ? srcLabelText(s) : ""
        let cls = connClass(s.key)
        sec.srcState[index] = srcText + "|" + cls
        // 표시값이 그대로면 비트맵을 다시 그리지 않는다. 웹소켓은 초당
        // 여러 번 오지만 포맷된 가격/등락률이 같은 경우가 많다.
        let logoReady = !sec.logoOn || s.logo == nil || logoCache[s.logo!] != nil
            || logoFailed.contains(s.logo!)
        let sig = [s.title, priceText, chgText, srcText, cls,
                   String(sec.logoOn), String(sec.logoSize), String(sec.fontSize),
                   String(sec.gap), String(cfg.leftLayout),
                   String(cfg.optNoTextShadow), String(cfg.optNoBrightnessFilter),
                   String(cfg.brightness), String(logoReady)].joined(separator: "|")
        if index < sec.renderedSig.count, sec.renderedSig[index] == sig,
           index < sec.itemImages.count, sec.itemImages[index] != nil {
            return false
        }
        if index < sec.renderedSig.count { sec.renderedSig[index] = sig }

        // 가격이 아직 없으면 샘플 숫자로 자리를 예약해 측정한다 (JS와 동일)
        let measurePrice = quote == nil ? "000,000.0" : priceText
        let measureChg = quote == nil ? "▲ +00.00%" : chgText
        let measureSrc = quote == nil && sec.srcOn ? "BINANCE" : srcText

        let titleW = textSize(s.title, titleFont, kern: 0.2).width
        let priceW = textSize(measurePrice, priceFont).width
        let chgW = textSize(measureChg, chgFont).width
        let srcW = textSize(measureSrc, srcFont).width
        let logoW: CGFloat = sec.logoOn ? CGFloat(sec.logoSize) : 0
        let padH = CGFloat(sec.gap)  // 좌우 gap/2씩
        let isLeftTop = sec.id == "left" && cfg.leftLayout != "big"

        var contentW: CGFloat = 0
        var contentH: CGFloat = 0
        if isLeftTop {
            var topW = titleW
            if sec.logoOn { topW += logoW + 6 }
            if !measureSrc.isEmpty { topW += srcW + 6 }
            var subW = priceW
            if !measureChg.isEmpty { subW += chgW + 6 }
            contentW = max(topW, subW)
            // CSS .left-top: 로고는 윗줄 안에만 있고 아랫줄은 그 아래다.
            contentH = max(logoW, lineH) + 1 + lineH
        } else if sec.id == "left" {
            var subW = priceW
            if !measureChg.isEmpty { subW += chgW + 6 }
            if !measureSrc.isEmpty { subW += srcW + 6 }
            contentW = max(titleW, subW)
            if sec.logoOn { contentW += logoW + 8 }
            contentH = max(logoW, lineH * 2)
        } else {
            var rowW = titleW + 6 + priceW
            if !measureChg.isEmpty { rowW += chgW + 6 }
            if !measureSrc.isEmpty { rowW += srcW + 6 }
            contentW = rowW
            if sec.logoOn { contentW += logoW + 8 }
            contentH = max(logoW, lineH)
        }
        let width = ceil(contentW + padH)
        let height = ceil(contentH + 4)
        sec.naturalWidths[index] = width
        sec.itemHeights[index] = height

        // 비트맵 렌더링 (backing scale 반영)
        let scale = backingScale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(width * scale))),
            pixelsHigh: max(1, Int(ceil(height * scale))),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            sec.itemImages[index] = nil
            return true
        }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: scale, y: scale)

        let shadow: NSShadow? = cfg.optNoTextShadow ? nil : {
            let sh = NSShadow()
            sh.shadowOffset = NSSize(width: 0, height: -1)
            sh.shadowBlurRadius = 3
            sh.shadowColor = NSColor.black.withAlphaComponent(0.65)
            return sh
        }()
        func drawText(_ text: String, x: CGFloat, top: CGFloat,
                      font: NSFont, color: NSColor, kern: CGFloat = 0) {
            if text.isEmpty { return }
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if kern != 0 { attrs[.kern] = kern }
            if let shadow = shadow { attrs[.shadow] = shadow }
            let size = textSize(text, font, kern: kern)
            // draw(in:)은 rect 상단부터 그린다. AppKit 좌표(아래 원점)로 변환.
            let rect = CGRect(x: x, y: height - top - lineH,
                              width: ceil(size.width) + 2, height: lineH)
            (text as NSString).draw(in: rect, withAttributes: attrs)
        }
        func drawLogo(x: CGFloat, top: CGFloat) {
            guard sec.logoOn else { return }
            let rect = CGRect(x: x, y: height - top - logoW, width: logoW, height: logoW)
            // 원형 로고(클립+배경+이미지 스케일)는 종목/크기당 한 번만 비트맵으로
            // 만들어 캐시한다. 가격 갱신 때마다 다시 클립/스케일하지 않는다.
            let logoKey = (s.logo ?? "") + "|" + String(s.title.prefix(1)) + "|"
                + String(Double(logoW)) + "|" + String(Double(scale)) + "|"
                + String(cfg.optNoBrightnessFilter) + "|" + String(cfg.brightness)
            if let cached = logoBitmapCache[logoKey] {
                NSImage(cgImage: cached, size: rect.size).draw(
                    in: rect, from: .zero, operation: .sourceOver,
                    fraction: 1, respectFlipped: true, hints: nil)
                return
            }
            let px = max(1, Int(ceil(logoW * scale)))
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let lctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            rep.size = NSSize(width: logoW, height: logoW)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = lctx
            lctx.cgContext.scaleBy(x: scale, y: scale)
            let local = CGRect(x: 0, y: 0, width: logoW, height: logoW)
            let path = NSBezierPath(ovalIn: local)
            path.addClip()
            NSColor.white.withAlphaComponent(0.92).setFill()
            local.fill()
            if let logo = logoImage(s.logo) {
                let inset = local.insetBy(dx: 1, dy: 1)
                let imgSize = logo.size
                if imgSize.width > 0 && imgSize.height > 0 {
                    let fit = min(inset.width / imgSize.width, inset.height / imgSize.height)
                    let dw = imgSize.width * fit, dh = imgSize.height * fit
                    let dest = CGRect(x: inset.midX - dw / 2, y: inset.midY - dh / 2,
                                      width: dw, height: dh)
                    logo.draw(in: dest, from: .zero, operation: .sourceOver,
                              fraction: 1, respectFlipped: true, hints: nil)
                }
            } else {
                rawColor("#2a2e39", "#2a2e39").setFill()
                local.fill()
                let letter = String(s.title.prefix(1))
                let font = cachedFont(10, .bold)
                let size = textSize(letter, font)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font, .foregroundColor: NSColor.white]
                (letter as NSString).draw(
                    in: CGRect(x: local.midX - size.width / 2,
                               y: local.midY - size.height / 2,
                               width: size.width + 2, height: size.height),
                    withAttributes: attrs)
            }
            NSGraphicsContext.restoreGraphicsState()
            // 밝기 필터는 로고 이미지에도 걸린다 (CSS .item filter).
            // 배경/이미지/폴백을 다 그린 뒤 로고 비트맵 전체 RGB에 곱한다.
            applyBrightnessFilter(to: rep)
            // 로고가 아직 로딩 중이면 자리표시자를 캐시하지 않는다 (도착 후 교체 필요)
            let logoReady = s.logo == nil || logoCache[s.logo!] != nil
                || logoFailed.contains(s.logo!)
            if logoReady, let img = rep.cgImage {
                if logoBitmapCache.count > 512 { logoBitmapCache.removeAll() }
                logoBitmapCache[logoKey] = img
                NSImage(cgImage: img, size: rect.size).draw(
                    in: rect, from: .zero, operation: .sourceOver,
                    fraction: 1, respectFlipped: true, hints: nil)
            } else if let img = rep.cgImage {
                NSImage(cgImage: img, size: rect.size).draw(
                    in: rect, from: .zero, operation: .sourceOver,
                    fraction: 1, respectFlipped: true, hints: nil)
            }
        }

        let titleColor = adjusted(.white)
        let priceColor = color("#e8eaf0", "#e8eaf0")
        let chgColor = (quote?.pct ?? 0) >= 0
            ? color("#089981", "#089981") : color("#f23645", "#f23645")
        let srcCol = srcColor(cls)
        let left = padH / 2
        let topPad: CGFloat = 2

        if isLeftTop {
            // 윗줄: 로고 + 이름 + 출처 / 아랫줄: 가격 + 등락률
            var x = left
            let topRowH = max(logoW, lineH)
            let topY = topPad + max(0, (topRowH - lineH) / 2)
            if sec.logoOn {
                // 로고는 윗줄 중앙 정렬 (두 줄 전체 중앙이 아님)
                drawLogo(x: x, top: topPad + max(0, (topRowH - logoW) / 2))
                x += logoW + 6
            }
            drawText(s.title, x: x, top: topY, font: titleFont, color: titleColor, kern: 0.2)
            x += titleW
            if !srcText.isEmpty {
                drawText(srcText, x: x + 6, top: topY + (lineH - 9 * 1.25) / 2,
                         font: srcFont, color: srcCol)
            }
            var sx = left
            let subY = topPad + topRowH + 1
            drawText(priceText, x: sx, top: subY, font: priceFont, color: priceColor)
            sx += textSize(priceText, priceFont).width
            if !chgText.isEmpty {
                drawText(chgText, x: sx + 6, top: subY, font: chgFont, color: chgColor)
            }
        } else if sec.id == "left" {
            // 큰 로고 + 이름/가격 두 줄
            var x = left
            if sec.logoOn {
                drawLogo(x: x, top: topPad + max(0, (contentH - logoW) / 2))
                x += logoW + 8
            }
            let topY = topPad + max(0, (contentH - lineH * 2) / 2)
            drawText(s.title, x: x, top: topY, font: titleFont, color: titleColor, kern: 0.2)
            var sx = x
            let subY = topY + lineH
            drawText(priceText, x: sx, top: subY, font: priceFont, color: priceColor)
            sx += textSize(priceText, priceFont).width
            if !chgText.isEmpty {
                drawText(chgText, x: sx + 6, top: subY, font: chgFont, color: chgColor)
                sx += 6 + textSize(chgText, chgFont).width
            }
            if !srcText.isEmpty {
                drawText(srcText, x: sx + 6, top: subY + (lineH - 9 * 1.25) / 2,
                         font: srcFont, color: srcCol)
            }
        } else {
            // 오른쪽 한 줄: 로고 + 이름 가격 등락률 출처
            var x = left
            if sec.logoOn {
                drawLogo(x: x, top: topPad + max(0, (contentH - logoW) / 2))
                x += logoW + 8
            }
            let topY = topPad + max(0, (contentH - lineH) / 2)
            drawText(s.title, x: x, top: topY, font: titleFont, color: titleColor, kern: 0.2)
            x += titleW + 6
            drawText(priceText, x: x, top: topY, font: priceFont, color: priceColor)
            x += textSize(priceText, priceFont).width
            if !chgText.isEmpty {
                drawText(chgText, x: x + 6, top: topY, font: chgFont, color: chgColor)
                x += 6 + textSize(chgText, chgFont).width
            }
            if !srcText.isEmpty {
                drawText(srcText, x: x + 6, top: topY + (lineH - 9 * 1.25) / 2,
                         font: srcFont, color: srcCol)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        sec.itemImages[index] = rep.cgImage
        return true
    }

    // MARK: 로고 로딩
    // 로고 캐시 상한: 현재 종목이 쓰는 로고는 남기고 나머지만 비운다
    // (전부 비우면 다음 렌더에서 로고가 잠깐 사라졌다 다시 받아진다).
    private func storeLogo(_ raw: String, _ img: NSImage) {
        if logoCache.count > 512 {
            let used = Set(sections.flatMap { $0.symbols.compactMap { $0.logo } })
            logoCache = logoCache.filter { used.contains($0.key) }
            if logoCache.count > 1024 { logoCache.removeAll() }
        }
        logoCache[raw] = img
    }
    private func noteLogoFailed(_ raw: String) {
        if logoFailed.count > 1024 { logoFailed.removeAll() }
        logoFailed.insert(raw)
    }
    private func logoImage(_ raw: String?) -> NSImage? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        if let img = logoCache[raw] { return img }
        if logoFailed.contains(raw) { return nil }
        if raw.hasPrefix("data:") {
            if let comma = raw.firstIndex(of: ","),
               let data = Data(base64Encoded: String(raw[raw.index(after: comma)...])),
               let img = NSImage(data: data) {
                storeLogo(raw, img)
                return img
            }
            noteLogoFailed(raw)
            return nil
        }
        guard let url = URL(string: raw),
              url.scheme == "http" || url.scheme == "https" else {
            noteLogoFailed(raw)
            return nil
        }
        if !logoPending.contains(raw) {
            logoPending.insert(raw)
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.logoPending.remove(raw)
                    if let data = data, data.count <= 2_000_000,
                       let img = NSImage(data: data) {
                        self.storeLogo(raw, img)
                        // 이 로고를 쓰는 종목만 다시 렌더링
                        for sec in self.sections where sec.logoOn {
                            for i in sec.symbols.indices where sec.symbols[i].logo == raw {
                                if self.renderItem(sec, i) { self.swapItemImage(sec, i) }
                            }
                            self.publishDirtySegments(sec)
                        }
                    } else {
                        self.noteLogoFailed(raw)
                    }
                }
            }.resume()
        }
        return nil
    }

    // MARK: - 연결 상태 색상 갱신
    private func updateConnectionStates() {
        guard cfg != nil else { return }
        let now = Date()
        for sec in sections where sec.srcOn && sectionVisible(sec) {
            var needRelayout = false
            for i in sec.symbols.indices {
                let s = sec.symbols[i]
                let state = srcLabelText(s) + "|" + connClass(s.key, now: now)
                if state != sec.srcState[i] {
                    if renderItem(sec, i) { swapItemImage(sec, i) }
                    let frozen = i < sec.frozenWidths.count ? sec.frozenWidths[i] : 0
                    if frozen > 0 && sec.naturalWidths[i] > frozen + 1 {
                        needRelayout = true
                    }
                }
            }
            publishDirtySegments(sec)
            // applyUpdates와 같은 5초 제한 (연결 상태 변화로 매초 전체 재구성 방지)
            if needRelayout && sectionVisible(sec)
                && Date().timeIntervalSince(sec.lastRelayoutAt) >= 5 {
                relayout(sec, preserveOffset: true)
            }
        }
    }

    // MARK: - 배지/깜빡임/알림 (JS refreshBadges 포팅)

    private func cycleHit(_ state: inout [String: (show: Bool, until: Date)],
                          _ key: String, _ dur: TimeInterval) -> Bool {
        if dur == 0 { return true }
        let now = Date()
        guard var st = state[key] else {
            state[key] = (show: true, until: now.addingTimeInterval(dur))
            return true
        }
        if now < st.until { return st.show }
        st.show = !st.show
        st.until = now.addingTimeInterval(st.show ? dur : 5)
        state[key] = st
        return st.show
    }

    private func refreshBadges() {
        guard let cfg = cfg else { return }
        let badgeDur: TimeInterval = cfg.alertDuration <= 0
            ? 0 : max(5, (cfg.alertDuration / 5).rounded() * 5)
        let tickerDur: TimeInterval = cfg.tickerFlashDuration < 0
            ? -1 : (cfg.tickerFlashDuration == 0
                ? 0 : max(5, (cfg.tickerFlashDuration / 5).rounded() * 5))
        let cooldown = min(86400, max(0, cfg.alertCooldown))
        var secDir: [String: (up: Bool, down: Bool)] = [:]

        for sec in sections {
            var ups: [String] = []
            var downs: [String] = []
            for (i, s) in sec.symbols.enumerated() {
                guard let v = latest[s.key] else { continue }
                let key = sec.id + ":" + s.key
                let tickerOver = cfg.alertEnabled
                    && (v.pct >= cfg.tickerUp || v.pct <= -cfg.tickerDown)
                let badgeOver = cfg.alertEnabled
                    && (v.pct >= cfg.badgeUp || v.pct <= -cfg.badgeDown)
                let over = tickerOver || badgeOver
                // 배지
                if badgeOver && cfg.badgeEnabled && sec.badgeOn {
                    if cycleHit(&badgeState, key, badgeDur) {
                        let text = s.title + " " + (v.pct >= 0 ? "+" : "")
                            + String(format: "%.1f", v.pct) + "%"
                        if v.pct >= cfg.badgeUp { ups.append(text) } else { downs.append(text) }
                    }
                } else {
                    badgeState[key] = nil
                }
                // 알림/메뉴바 깜빡임 (종목+방향 기준 1회, 쿨다운/재무장 규칙 동일)
                let thrUp = min(cfg.tickerUp, cfg.badgeUp)
                let thrDown = min(cfg.tickerDown, cfg.badgeDown)
                let upKey = s.key + ":up", downKey = s.key + ":down"
                let now = Date()
                if v.pct < thrUp - 0.5, alertState[upKey] != nil {
                    alertState[upKey]?.rearmed = true
                }
                if v.pct > -(thrDown - 0.5), alertState[downKey] != nil {
                    alertState[downKey]?.rearmed = true
                }
                if over {
                    let nkey = v.pct >= 0 ? upKey : downKey
                    let st = alertState[nkey]
                    let due = st == nil || (cooldown > 0
                        ? now.timeIntervalSince(st!.at) >= cooldown
                        : (st!.rearmed && now.timeIntervalSince(st!.at) >= 300))
                    if due {
                        alertState[nkey] = (at: now, rearmed: false)
                        if cfg.notifyEnabled || cfg.menuFlashEnabled {
                            onAlert?(s.title,
                                     s.title + " " + (v.pct >= 0 ? "+" : "")
                                        + String(format: "%.2f", v.pct) + "%",
                                     cfg.notifyEnabled, cfg.menuFlashEnabled)
                        }
                    }
                }
                for k in [upKey, downKey] {
                    if let st = alertState[k], st.rearmed,
                       now.timeIntervalSince(st.at) > 3600 {
                        alertState[k] = nil
                    }
                }
                if over {
                    let cid = sec.id == "left" ? "sec-left" : "sec-right"
                    var agg = secDir[cid] ?? (up: false, down: false)
                    if v.pct >= 0 { agg.up = true } else { agg.down = true }
                    secDir[cid] = agg
                }
                // 티커별 깜빡임
                var flashHit = false
                if tickerOver && tickerDur >= 0 {
                    flashHit = cycleHit(&flashState, key, tickerDur)
                } else {
                    flashState[key] = nil
                }
                let dir: String? = flashHit
                    ? (v.pct >= cfg.tickerUp ? "up" : (v.pct <= -cfg.tickerDown ? "down" : nil))
                    : nil
                if sec.flashDir[i] != dir {
                    sec.flashDir[i] = dir
                    applyFlashLayers(sec, onlyIndex: i)
                }
            }
            badgeLists[sec.id] = (up: ups, down: downs)
            applyBadgePhase(sec.id)
        }
        for cid in ["sec-left", "sec-right"] {
            secFlashAgg[cid] = secDir[cid] ?? (up: false, down: false)
            applySectionPhase(cid)
        }
    }

    private func applyFlashLayers(_ sec: Section, onlyIndex: Int? = nil) {
        guard let cfg = cfg else { return }
        guard visualsActive(sec) else {
            // 숨은 섹션/가려짐: 상태(flashDir)만 남기고 시각 애니메이션은 제거
            for layers in sec.flashOverlays.values {
                layers.forEach { $0.removeFromSuperlayer() }
            }
            sec.flashOverlays = [:]
            sec.flashOverlaySig = [:]
            return
        }
        let indices = onlyIndex.map { [$0] } ?? Array(sec.symbols.indices)
        let sh = stripHeight(sec)
        for i in indices {
            guard i < sec.flashDir.count, i < sec.itemOffsets.count,
                  i < sec.itemHeights.count, i < sec.frozenWidths.count else { continue }
            let dir = sec.flashDir[i]
            if let dir = dir {
                // 원래 CSS .item.flash::before 그대로: 종목 박스 안쪽 배경이
                // 투명 <-> 단색으로 ease-in-out 깜빡이고, 글자/로고는 그 위에
                // 그대로 보인다. 반투명 오버레이를 위에 덮으면 색이 탁해진다.
                // ::before는 .item 안이라 밝기 필터 대상이다.
                let hex = dir == "up" ? cfg.flashUpColor : cfg.flashDownColor
                let col = adjusted(rawColor(hex, dir == "up" ? "#ff3b30" : "#0a84ff")).cgColor
                let sig = [dir, hex, String(cfg.alertSpeed),
                           String(cfg.optNoBrightnessFilter), String(cfg.brightness)]
                    .joined(separator: "|")
                // 세그먼트와 같은 트림: x >= copyW+viewW인 복사본은 안 보인다
                let viewW = sec.box.bounds.width
                let visibleCopies = (0..<sec.copies).filter {
                    CGFloat($0) * sec.copyW + sec.itemOffsets[i] < sec.copyW + viewW
                }
                if let layers = sec.flashOverlays[i], layers.count == visibleCopies.count {
                    if sec.flashOverlaySig[i] != sig {
                        // 방향/색이 바뀌어도 깜빡임 위상은 유지한다 (CSS 클래스
                        // 토글과 동일). 애니메이션 복사본에 값만 바꿔 다시 건다.
                        for layer in layers {
                            if let old = layer.animation(forKey: "flash") as? CAKeyframeAnimation,
                               let anim = old.copy() as? CAKeyframeAnimation {
                                anim.values = [NSColor.clear.cgColor, col, NSColor.clear.cgColor]
                                anim.duration = max(0.2, cfg.alertSpeed)
                                layer.add(anim, forKey: "flash")
                            }
                        }
                        sec.flashOverlaySig[i] = sig
                    }
                    continue
                }
                sec.flashOverlays[i]?.forEach { $0.removeFromSuperlayer() }
                var layers: [CALayer] = []
                let begin = CACurrentMediaTime()
                for copy in visibleCopies {
                    let layer = CALayer()
                    layer.anchorPoint = CGPoint(x: 0, y: 0)
                    layer.frame = CGRect(
                        x: CGFloat(copy) * sec.copyW + sec.itemOffsets[i],
                        y: (sh - sec.itemHeights[i]) / 2,
                        width: sec.frozenWidths[i], height: sec.itemHeights[i])
                    layer.backgroundColor = NSColor.clear.cgColor
                    layer.cornerRadius = 6
                    layer.isOpaque = false
                    let anim = CAKeyframeAnimation(keyPath: "backgroundColor")
                    anim.values = [NSColor.clear.cgColor, col, NSColor.clear.cgColor]
                    anim.keyTimes = [0, 0.5, 1]
                    anim.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut),
                                            CAMediaTimingFunction(name: .easeInEaseOut)]
                    anim.duration = max(0.2, cfg.alertSpeed)
                    anim.repeatCount = .infinity
                    anim.beginTime = begin
                    layer.add(anim, forKey: "flash")
                    // 세그먼트(종목 글자/로고) 아래에 둔다: 배경만 깜빡인다
                    sec.strip.insertSublayer(layer, at: 0)
                    layers.append(layer)
                }
                sec.flashOverlays[i] = layers
                sec.flashOverlaySig[i] = sig
            } else if let layers = sec.flashOverlays[i] {
                layers.forEach { $0.removeFromSuperlayer() }
                sec.flashOverlays[i] = nil
                sec.flashOverlaySig[i] = nil
            }
        }
    }

    // 배지 교대 타이머: 깜빡임 주기 경계(가장 어두운 지점)에 정확히 맞춘다.
    // 원래 WebView는 animationiteration 이벤트로 교대했다. 1초 타이머로
    // 경과를 확인하면 최대 1초 늦고 주기가 밀린다.
    private func scheduleBadgeCycleTimer(_ secId: String, delay: CFTimeInterval) {
        badgeCycleTimers[secId]?.invalidate()
        let timer = Timer(timeInterval: max(0.01, delay), repeats: false) { [weak self] _ in
            self?.badgeCycleTimerFired(secId)
        }
        timer.tolerance = 0
        badgeCycleTimers[secId] = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func cancelBadgeCycleTimer(_ secId: String) {
        badgeCycleTimers[secId]?.invalidate()
        badgeCycleTimers[secId] = nil
    }
    private func badgeCycleTimerFired(_ secId: String) {
        badgeCycleTimers[secId] = nil
        guard let cfg = cfg else { return }
        let lists = badgeLists[secId] ?? (up: [], down: [])
        let both = !lists.up.isEmpty && !lists.down.isEmpty
        if both, let dir = badgeDir[secId], dir == "up" || dir == "down" {
            badgeDir[secId] = dir == "up" ? "down" : "up"
            if cfg.optStopBadgeBlink { badgeAltAt[secId] = CACurrentMediaTime() }
            applyBadgePhase(secId)
            return
        }
        if cfg.optStopBadgeBlink {
            badgeAltAt[secId] = nil
            return
        }
        // 한쪽만 떠 있어도 깜빡임 위상은 계속 돈다. 반대쪽이 합류하면
        // 다음 주기 경계에서 교대해야 하므로 경계 타이머를 이어 간다.
        if badgeShownDir[secId] != nil,
           let start = badgeCycleStart[secId], let cycle = badgeBlinkCycle[secId], cycle > 0 {
            let now = CACurrentMediaTime()
            let k = floor((now - start) / cycle) + 1
            badgeCycleStart[secId] = start + (k - 1) * cycle
            scheduleBadgeCycleTimer(secId, delay: start + k * cycle - now)
        }
    }

    private func applyBadgePhase(_ secId: String) {
        guard let cfg = cfg, let dict = badgeLayers[secId] else { return }
        if let gateSec = sections.first(where: { $0.id == secId }),
           !visualsActive(gateSec) {
            stopSectionVisuals(gateSec)
            return
        }
        let lists = badgeLists[secId] ?? (up: [], down: [])
        let both = !lists.up.isEmpty && !lists.down.isEmpty
        var visibleDir: String? = nil
        if both {
            if badgeDir[secId] != "up" && badgeDir[secId] != "down" {
                badgeDir[secId] = "up"
            }
            visibleDir = badgeDir[secId]
        } else if !lists.up.isEmpty {
            visibleDir = "up"; badgeDir[secId] = "up"
        } else if !lists.down.isEmpty {
            visibleDir = "down"; badgeDir[secId] = "down"
        }
        let sec = sections.first { $0.id == secId }
        var badgeSizeChanged = false
        var blinkStart: CFTimeInterval? = nil
        for dir in ["up", "down"] {
            guard let badge = dict[dir] else { continue }
            let list = dir == "up" ? lists.up : lists.down
            if dir == visibleDir {
                let text = list.joined(separator: "  ")
                let result = updateBadge(badge, sigKey: secId + "/" + dir, text: text,
                            bgHex: dir == "up" ? cfg.alertUpColor : cfg.alertDownColor,
                            bgFallback: dir == "up" ? "#ff3b30" : "#0a84ff",
                            textHex: dir == "up" ? cfg.badgeTextUp : cfg.badgeTextDown,
                            textFallback: dir == "up" ? "#000000" : "#ffffff",
                            blink: !cfg.optStopBadgeBlink,
                            blinkCycle: max(0.2, cfg.badgeSpeed),
                            restartBlink: badgeShownDir[secId] != dir)
                if result.sizeChanged { badgeSizeChanged = true }
                blinkStart = result.blinkStart
            } else {
                if !badge.bg.isHidden { badge.bg.isHidden = true }
                if badge.bg.animation(forKey: "blink") != nil {
                    badge.bg.removeAnimation(forKey: "blink")
                }
            }
        }
        badgeShownDir[secId] = visibleDir
        // 교대 타이밍 예약
        if visibleDir == nil {
            cancelBadgeCycleTimer(secId)
            badgeCycleStart[secId] = nil
            badgeAltAt[secId] = nil
        } else if cfg.optStopBadgeBlink {
            // 깜빡임 정지: 급등/급락 동시면 2초 간격으로 정확히 교대
            if both {
                let now = CACurrentMediaTime()
                if badgeAltAt[secId] == nil { badgeAltAt[secId] = now }
                if badgeCycleTimers[secId] == nil, let alt = badgeAltAt[secId] {
                    scheduleBadgeCycleTimer(secId, delay: alt + 2 - now)
                }
            } else {
                cancelBadgeCycleTimer(secId)
                badgeAltAt[secId] = nil
            }
        } else {
            let cycle = max(0.2, cfg.badgeSpeed)
            badgeBlinkCycle[secId] = cycle
            if let start = blinkStart {
                badgeCycleStart[secId] = start
                scheduleBadgeCycleTimer(secId, delay: cycle)
            } else if badgeCycleTimers[secId] == nil {
                // 애니메이션은 계속 도는데 타이머만 없는 경우: 기록된 시작
                // 시각 기준 다음 경계에 맞춘다.
                let now = CACurrentMediaTime()
                let start = badgeCycleStart[secId] ?? now
                badgeCycleStart[secId] = start
                let k = floor((now - start) / cycle) + 1
                scheduleBadgeCycleTimer(secId, delay: start + k * cycle - now)
            }
        }
        // 문구 배지
        if let idle = dict["idle"] {
            let showIdle = cfg.badgeIdleEnabled
                && !cfg.badgeIdleText.trimmingCharacters(in: .whitespaces).isEmpty
                && (sec?.badgeOn ?? false) && visibleDir == nil
            if showIdle {
                if updateBadge(idle, sigKey: secId + "/idle", text: cfg.badgeIdleText,
                            bgHex: cfg.badgeIdleColor, bgFallback: "#2a2e39",
                            textHex: cfg.badgeIdleTextColor, textFallback: "#ffffff",
                            blink: cfg.badgeIdleBlinkEnabled && !cfg.optStopBadgeBlink,
                            blinkCycle: min(60, max(0.2, cfg.badgeIdleBlinkSpeed)),
                            restartBlink: false).sizeChanged { badgeSizeChanged = true }
            } else {
                if !idle.bg.isHidden { idle.bg.isHidden = true }
                if idle.bg.animation(forKey: "blink") != nil {
                    idle.bg.removeAnimation(forKey: "blink")
                }
            }
        }
        if badgeSizeChanged { layoutBadges() }
    }

    // 반환값: 크기 변경 여부와, 깜빡임 애니메이션을 새로 건 경우 그 시작 시각
    @discardableResult
    private func updateBadge(_ badge: (bg: CALayer, text: CATextLayer), sigKey: String,
                             text: String, bgHex: String, bgFallback: String,
                             textHex: String, textFallback: String,
                             blink: Bool, blinkCycle: Double, restartBlink: Bool)
        -> (sizeChanged: Bool, blinkStart: CFTimeInterval?) {
        guard let cfg = cfg else { return (false, nil) }
        let sig = [text, bgHex, textHex, String(blink), String(blinkCycle),
                   String(cfg.badgeSize), String(cfg.badgeOpacity),
                   String(cfg.optNoTextShadow)].joined(separator: "|")
        if badgeRenderSig[sigKey] == sig && !badge.bg.isHidden && !restartBlink {
            return (false, nil)
        }
        badgeRenderSig[sigKey] = sig
        let fontSize = CGFloat(max(1, cfg.badgeSize))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let w = ceil(textSize.width) + 16
        let h = ceil(textSize.height) + 2
        let op = min(1, max(0.1, cfg.badgeOpacity))
        let scale = backingScale
        // 원래 구조 복원: 배경(둥근 모서리)과 글자는 단색으로 그리고,
        // 투명도는 그룹(badge.bg.opacity)으로만 건다. 비트맵에 알파를
        // 구우면 글자 아래 배경이 비쳐 색이 탁해진다.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badge.bg.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        badge.bg.contents = nil
        badge.bg.backgroundColor = rawColor(bgHex, bgFallback).cgColor
        badge.bg.cornerRadius = 8
        badge.bg.opacity = Float(op)
        badge.text.string = text
        badge.text.font = font
        badge.text.fontSize = fontSize
        badge.text.foregroundColor = rawColor(textHex, textFallback).cgColor
        badge.text.alignmentMode = .center
        badge.text.contentsScale = scale
        badge.text.frame = CGRect(x: 0, y: (h - textSize.height) / 2,
                                  width: w, height: textSize.height)
        if cfg.optNoTextShadow {
            badge.text.shadowOpacity = 0
        } else {
            badge.text.shadowColor = NSColor.black.withAlphaComponent(0.65).cgColor
            badge.text.shadowOffset = CGSize(width: 0, height: -1)
            badge.text.shadowRadius = 3
            badge.text.shadowOpacity = 1
        }
        badge.text.isHidden = false
        badge.bg.isHidden = false
        CATransaction.commit()
        var blinkStart: CFTimeInterval? = nil
        if blink {
            // 글자만 바뀐 경우(등락률 갱신)에는 깜빡임을 재시작하지 않는다.
            // 방향 전환/주기 변경/애니메이션 없을 때만 새로 건다.
            let cycleChanged = badgeBlinkAnimCycle[sigKey] != blinkCycle
                || badgeBlinkAnimOpacity[sigKey] != op
            if restartBlink || cycleChanged || badge.bg.animation(forKey: "blink") == nil {
                badge.bg.removeAnimation(forKey: "blink")
                let anim = CAKeyframeAnimation(keyPath: "opacity")
                anim.values = [op * 0.27, op, op * 0.27]
                anim.keyTimes = [0, 0.5, 1]
                anim.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut),
                                        CAMediaTimingFunction(name: .easeInEaseOut)]
                anim.duration = blinkCycle
                anim.repeatCount = .infinity
                anim.beginTime = CACurrentMediaTime()
                badge.bg.add(anim, forKey: "blink")
                badgeBlinkAnimCycle[sigKey] = blinkCycle
                badgeBlinkAnimOpacity[sigKey] = op
                blinkStart = anim.beginTime
            }
        } else {
            if badge.bg.animation(forKey: "blink") != nil {
                badge.bg.removeAnimation(forKey: "blink")
            }
            badgeBlinkAnimCycle[sigKey] = nil
            badgeBlinkAnimOpacity[sigKey] = nil
        }
        return (true, blinkStart)
    }

    // 테두리 빛남 비트맵: CSS box-shadow inset 0 0 0 2px, inset 0 0 18px 재현.
    // 안쪽 그림자는 구역 밖을 채운 도형의 그림자가 안쪽으로 번지게 해서 만든다.
    private func refreshGlowImages() {
        for (cid, glow) in [("sec-left", leftGlow), ("sec-right", rightGlow)] {
            guard let hex = glowHex[cid] else { continue }
            let size = glow.bounds.size
            guard size.width > 0, size.height > 0 else { continue }
            let scale = backingScale
            let sig = [hex, String(Double(size.width)), String(Double(size.height)),
                       String(Double(scale))].joined(separator: "|")
            if glowImageSig[cid] == sig { continue }
            glowImageSig[cid] = sig
            let col = rawColor(hex, "#ff3b30")
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: max(1, Int(ceil(size.width * scale))),
                pixelsHigh: max(1, Int(ceil(size.height * scale))),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            ctx.cgContext.scaleBy(x: scale, y: scale)
            let rect = CGRect(origin: .zero, size: size)
            ctx.compositingOperation = .copy
            NSColor.clear.setFill()
            rect.fill()
            ctx.compositingOperation = .sourceOver
            // 안쪽 블러 (inset 0 0 18px)
            ctx.cgContext.saveGState()
            ctx.cgContext.clip(to: rect)
            ctx.cgContext.setShadow(offset: .zero, blur: 18, color: col.cgColor)
            ctx.cgContext.setFillColor(col.cgColor)
            let outer = rect.insetBy(dx: -60, dy: -60)
            ctx.cgContext.addRect(outer)
            ctx.cgContext.addRect(rect)
            ctx.cgContext.fillPath(using: .evenOdd)
            ctx.cgContext.restoreGState()
            // 안쪽 2px 테두리 (inset 0 0 0 2px)
            col.setStroke()
            let border = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
            border.lineWidth = 2
            border.stroke()
            NSGraphicsContext.restoreGraphicsState()
            glow.contents = rep.cgImage
            glow.contentsScale = scale
        }
    }

    // 구역 스무스 교대도 주기 경계 타이머로 정확히 맞춘다 (배지와 동일).
    private func scheduleSecCycleTimer(_ cid: String, delay: CFTimeInterval) {
        secCycleTimers[cid]?.invalidate()
        let timer = Timer(timeInterval: max(0.01, delay), repeats: false) { [weak self] _ in
            self?.secCycleTimerFired(cid)
        }
        timer.tolerance = 0
        secCycleTimers[cid] = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func cancelSecCycleTimer(_ cid: String) {
        secCycleTimers[cid]?.invalidate()
        secCycleTimers[cid] = nil
    }
    private func secCycleTimerFired(_ cid: String) {
        secCycleTimers[cid] = nil
        guard let cfg = cfg, cfg.sectionFlashSmooth else { return }
        let agg = secFlashAgg[cid] ?? (up: false, down: false)
        if agg.up && agg.down, let dir = secFlashDir[cid], dir == "up" || dir == "down" {
            secFlashDir[cid] = dir == "up" ? "down" : "up"
            applySectionPhase(cid)
            return
        }
        if secFlashShown[cid] != nil,
           let start = secCycleStart[cid] {
            let cycle = max(0.2, cfg.alertSpeed)
            let now = CACurrentMediaTime()
            let k = floor((now - start) / cycle) + 1
            secCycleStart[cid] = start + (k - 1) * cycle
            scheduleSecCycleTimer(cid, delay: start + k * cycle - now)
        }
    }

    private func applySectionPhase(_ cid: String) {
        guard let cfg = cfg else { return }
        guard containerVisualsActive(cid) else {
            stopContainerVisuals(cid)
            return
        }
        let agg = secFlashAgg[cid] ?? (up: false, down: false)
        let flashBg = cid == "sec-left" ? leftFlashBg : rightFlashBg
        let glow = cid == "sec-left" ? leftGlow : rightGlow
        var dir: String? = nil
        if cfg.sectionFlashSmooth {
            if agg.up && agg.down {
                if secFlashDir[cid] != "up" && secFlashDir[cid] != "down" {
                    secFlashDir[cid] = "up"
                }
                dir = secFlashDir[cid]
            } else if agg.up {
                dir = "up"; secFlashDir[cid] = "up"
            } else if agg.down {
                dir = "down"; secFlashDir[cid] = "down"
            }
        } else {
            // 스무스 끔: 원래대로 2초 벽시계 교대, 빛남은 정적 표시
            if agg.up && agg.down {
                dir = Int(Date().timeIntervalSince1970 / 2) % 2 == 0 ? "up" : "down"
            } else if agg.up { dir = "up" } else if agg.down { dir = "down" }
        }
        let active = dir != nil && (cfg.sectionFlash || cfg.borderGlowEnabled)
        if active, let dir = dir {
            let hex = dir == "up" ? cfg.flashUpColor : cfg.flashDownColor
            let col = rawColor(hex, dir == "up" ? "#ff3b30" : "#0a84ff")
            let sig = [dir, String(cfg.sectionFlashSmooth), String(cfg.sectionFlash),
                       String(cfg.borderGlowEnabled), String(cfg.alertSpeed), hex]
                .joined(separator: "|")
            let restart = secFlashShown[cid] != sig
            // 위상 서명(스무스 여부/주기/배경 켜짐)이 같으면 방향이 바뀌어도
            // 배경 깜빡임 위상은 유지하고 색만 바꾼다 (CSS 클래스 토글과 동일).
            // 스무스 교대는 주기 경계에서 일어나므로 그때는 새로 시작한다.
            let phaseSig = [String(cfg.sectionFlashSmooth), String(cfg.alertSpeed),
                            String(cfg.sectionFlash)].joined(separator: "|")
            let phaseRestart = secFlashPhaseSig[cid] != phaseSig
                || cfg.sectionFlashSmooth && restart
            flashBg.isHidden = !cfg.sectionFlash
            glow.isHidden = !cfg.borderGlowEnabled
            glowHex[cid] = hex
            refreshGlowImages()
            let cycle = max(0.2, cfg.alertSpeed)
            let needBgAnim = cfg.sectionFlash
                && (phaseRestart || flashBg.animation(forKey: "secFlash") == nil)
            let needGlowAnim = cfg.borderGlowEnabled && cfg.sectionFlashSmooth
                && (phaseRestart || glow.animation(forKey: "secFlash") == nil)
            if cfg.sectionFlash && restart && !needBgAnim,
               let old = flashBg.animation(forKey: "secFlash") as? CAKeyframeAnimation,
               let anim = old.copy() as? CAKeyframeAnimation {
                anim.values = [NSColor.clear.cgColor, col.cgColor, NSColor.clear.cgColor]
                flashBg.backgroundColor = col.cgColor
                flashBg.add(anim, forKey: "secFlash")
            }
            secFlashPhaseSig[cid] = phaseSig
            if needBgAnim || needGlowAnim {
                // 배경과 빛남이 같은 위상으로 움직이도록 시작 시각을 공유한다
                let begin = CACurrentMediaTime()
                if needBgAnim {
                    flashBg.backgroundColor = col.cgColor
                    flashBg.removeAnimation(forKey: "secFlash")
                    let bgAnim = CAKeyframeAnimation(keyPath: "backgroundColor")
                    bgAnim.values = [NSColor.clear.cgColor, col.cgColor, NSColor.clear.cgColor]
                    bgAnim.keyTimes = [0, 0.5, 1]
                    bgAnim.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut),
                                              CAMediaTimingFunction(name: .easeInEaseOut)]
                    bgAnim.duration = cycle
                    bgAnim.repeatCount = .infinity
                    bgAnim.beginTime = begin
                    flashBg.add(bgAnim, forKey: "secFlash")
                }
                if needGlowAnim {
                    glow.removeAnimation(forKey: "secFlash")
                    let glowAnim = CAKeyframeAnimation(keyPath: "opacity")
                    glowAnim.values = [0, 1, 0]
                    glowAnim.keyTimes = [0, 0.5, 1]
                    glowAnim.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut),
                                                CAMediaTimingFunction(name: .easeInEaseOut)]
                    glowAnim.duration = cycle
                    glowAnim.repeatCount = .infinity
                    glowAnim.beginTime = begin
                    glow.add(glowAnim, forKey: "secFlash")
                }
                if cfg.sectionFlashSmooth {
                    secCycleStart[cid] = begin
                    scheduleSecCycleTimer(cid, delay: cycle)
                }
            }
            if cfg.borderGlowEnabled && !cfg.sectionFlashSmooth {
                // 스무스 끔이면 빛남은 원래 CSS처럼 정적으로 켜져 있다
                if glow.animation(forKey: "secFlash") != nil {
                    glow.removeAnimation(forKey: "secFlash")
                }
                glow.opacity = 1
                cancelSecCycleTimer(cid)
            } else if cfg.sectionFlashSmooth && secCycleTimers[cid] == nil {
                let now = CACurrentMediaTime()
                let start = secCycleStart[cid] ?? now
                secCycleStart[cid] = start
                let k = floor((now - start) / cycle) + 1
                scheduleSecCycleTimer(cid, delay: start + k * cycle - now)
            }
            secFlashShown[cid] = sig
        } else {
            if !flashBg.isHidden { flashBg.isHidden = true }
            if !glow.isHidden { glow.isHidden = true }
            if flashBg.animation(forKey: "secFlash") != nil {
                flashBg.removeAnimation(forKey: "secFlash")
            }
            if glow.animation(forKey: "secFlash") != nil {
                glow.removeAnimation(forKey: "secFlash")
            }
            cancelSecCycleTimer(cid)
            secCycleStart[cid] = nil
            secFlashPhaseSig[cid] = nil
            secFlashShown[cid] = nil
        }
    }
}
