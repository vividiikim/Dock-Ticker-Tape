# Dock TickerTape

[English](README.md)

[Dock TickerTape 실행 영상 보기](https://muse.ai/s/dock-tickertape-baepo-hompeiji-xkl74xgxoxqqkxmxm/MvNK5q5lmoSAE3G9UBtJI2PZ9eEe0vVyL83fRo_ybj0)

© 2026 vividii kim · Version 1.0

Dock / 작업 표시줄을 따라 흐르는 실시간 시장 티커 테이프입니다.
TradingView 없이 무료 데이터 소스만으로 동작합니다.

## 소스 코드

- **macOS** — [`macos/`](macos/) · [macOS README](macos/README.ko.md)
- **Windows (Beta, 준비 중)** — [`windows/`](windows/) · [Windows README](windows/README.ko.md)
- 저장소: https://github.com/vividiikim/Dock-Ticker-Tape

## 다운로드

다운로드 빌드는 [Releases](https://github.com/vividiikim/Dock-Ticker-Tape/releases)를 보세요.
최신 릴리즈: https://github.com/vividiikim/Dock-Ticker-Tape/releases/latest

## 후원 / 정보

- 제작: vividii kim. © 2026 vividii kim. All rights reserved.
- 후원: [Buy Me a Coffee](https://buymeacoffee.com/vividiikim) (QR 코드는 설정창 맨 아래와 앱 정보에 표시됩니다)
- 홈페이지: https://muse.ai/s/dock-tickertape-baepo-hompeiji-xkl74xgxoxqqkxmxm/MvNK5q5lmoSAE3G9UBtJI2PZ9eEe0vVyL83fRo_ybj0
- 기본 언어는 영어입니다. 기존 설정이 있는 사용자는 설정한 언어가 유지됩니다.
- 기본 종목/옵션은 제작자가 내보낸 설정 파일을 기준으로 합니다.

## 앱 설명

© 2026 vividii kim · Version 1.0

TradingView를 쓰지 않고 무료 데이터 소스만으로 동작합니다.
설정은 기존 경로(`~/Library/Application Support/TickerTapeBeta/symbols.json`)를
그대로 사용하므로 이전 설정이 유지됩니다.

## 구성
- `ticker_template.html`: 화면 템플릿 (별도 파일). 빌드 시 앱 번들 Resources에 복사됩니다. 화면 수정은 이 파일에서 하세요.
- 시세 수집(웹소켓+폴링+폴백)과 종목-소스 매핑, 메뉴바 티커, 연결 진단은
  전부 Swift 시세 저장소가 담당합니다. 화면(JS)은 Swift가 밀어 넣는
  렌더 데이터만 그립니다.

## 로그인 시 자동 실행
메뉴바 아이콘 메뉴 > **로그인 시 자동 실행**을 켜면 로그인할 때 Dock TickerTape가 자동으로 시작됩니다 (macOS 13 이상). 끄는 것도 같은 메뉴에서 합니다.

## 빌드
`build.command`를 더블클릭하면 빌드해서 /Applications에 넣고 실행합니다.
(차단되면 우클릭 → 열기, 또는 시스템 설정 → 개인정보 보호 및 보안 → 그래도 열기)

## 데이터 소스
- Binance / Bybit / OKX: 코인 선물·현물
- Upbit: 원화 코인
- Yahoo Finance: 주식·지수·환율·선물·코인

설정에서 전체 소스를 고를 수 있고(자동 권장), 종목별로도 지정할 수 있습니다.
자동 모드에서는 종목 종류에 맞는 소스를 쓰고, 실패하면 대체 소스로 재시도합니다
(코인: Binance→Bybit→OKX, 주식 등: Yahoo).
화면 종목 옆 작은 글씨가 실제 가져온 소스입니다. 출처 글씨 색깔은 연결
상태(실시간/폴링/대기/오래됨·실패)마다 다르게 표시되며, 기본값은
초록=실시간, 파랑=폴링, 주황=대기, 빨강=오래됨/실패입니다. 설정의
"출처 글씨 색깔 (연결 상태별)"에서 상태별 색상을 직접 바꿀 수 있고,
"출처 색상만 기본값으로" 버튼으로 네 색상만 기본값으로 되돌릴 수 있으며
(반영은 "저장하고 적용"을 눌렀을 때),
"연결 상태 / 마지막 갱신"에서 소스별 상태와 마지막 갱신 시각을 볼 수 있습니다.

## 종목 편집 형식
한 줄에 하나씩:
```
거래소:심볼 | 표시이름 | 로고URL | 소스
BINANCE:BTCUSDT.P | BTC.P | https://example.com/btc.png | binance
PYTH:NVDA | NVDA
```
- 로고URL: 비우면 기본 로고 매핑 사용 (코인/주식/지수/환율 기본 로고 내장).
  파일 경로(예: /Users/이름/logo.png, ~/logo.png, file://...)도 됩니다.
  로컬 파일은 앱이 읽어 data URI로 바꿔 표시합니다 (2MB 이하).
- 소스: auto/binance/bybit/okx/upbit/yahoo 중 하나, 비우면 전체 설정 따름.
- 로고 표시는 구역별(왼쪽/오른쪽 위/오른쪽 아래) on/off 가능.

## 주의
- Yahoo Finance는 비공식 엔드포인트라 간헐적으로 막힐 수 있습니다.
- 기존 설정에 제거된 소스가 지정된 종목은 자동으로 처리됩니다(주식 등은 Yahoo).
- 코인 현물/선물 구분: 심볼에 `.P`가 붙으면 선물(예: `BINANCE:BTCUSDT.P`),
  없으면 현물(예: `BINANCE:BTCUSDT`)로 보고 각각의 API·웹소켓에 연결합니다.
  Bybit/OKX도 마찬가지이며, 폴백으로 소스가 바뀌어도 같은 시장끼리만
  대체합니다. 종목 검색에서도 현물/선물을 따로 골라 추가할 수 있습니다.

## 외부 통신 안내
- 이 앱은 시세를 받기 위해 Binance / Bybit / OKX / Upbit / Yahoo Finance 등
  데이터 제공자에게 직접 접속합니다. 접속하는 제공자는 조회하는 심볼(종목)과
  접속 정보(예: IP 주소, 접속 시각, User-Agent)를 볼 수 있습니다.
- 로고는 기본 내장 매핑의 원격 로고 URL이나, 종목 편집에서 직접 적은 원격
  로고 URL이 있으면 화면(WebKit)이 그 URL에 접속해 이미지를 가져옵니다.
  그 서버도 접속 정보를 볼 수 있습니다.
- 원격 로고는 선택 사항입니다. 기본 로고 매핑도 원격 URL을 쓰므로, 원격
  접속을 피하려면 로고 표시를 구역별로 끄면 됩니다. 로컬 파일 경로를
  로고로 지정하면 그 로고는 외부 접속 없이 표시됩니다.
- 설정·프리셋은 이 맥에만 저장되며, 위 데이터 제공자 외의 서버로
  전송되지 않습니다.

## 프리셋 / 설정 이동 / 갱신·쿨다운
- 프리셋: 설정 오른쪽 열에서 이름 입력 후 저장하면 종목+옵션 전체 설정이 저장됩니다(입력 중인 값 포함). 같은 이름으로 저장하면 덮어쓰기 확인창이 뜨고, 불러오면 바로 적용됩니다. 구버전 프리셋(종목만)은 종목만 적용됩니다. 기본값 리셋을 해도 프리셋과 언어는 유지됩니다.
- 배지 위치는 구역별·급등/급락별로 따로 조절할 수 있고, 연동 토글을 켜면 급등/급락 위치가 함께 움직입니다. 배경색과 배경 투명도(0=투명, 1=불투명)는 프레임/밝기에서 조절합니다.
- 배지 없을 때 문구: 설정 배지 그룹에서 켜고 문구를 적으면, 그 섹션에 급등/급락 배지가 표시되지 않을 때 문구 배지가 대신 표시됩니다(등락률 배지가 뜨면 그쪽 우선). 섹션별 배지 토글·배지 글자 크기·투명도를 따르고, 위치는 그 섹션 급등 배지 위치를 따르며, 색깔은 문구 배지 배경 색깔/글씨 색깔로 따로 정할 수 있고, 문구 배지 깜빡임 켜기와 깜빡이는 속도(주기)도 따로 조절할 수 있습니다.
- 종목 검색 시 Binance/Bybit/OKX/Upbit 심볼 목록은 10분간 캐싱되어 반복 검색이 빠릅니다.
- 설정 내보내기/가져오기: 종목·옵션·프리셋 전체를 JSON 파일로 내보내 다른 맥에서 가져올 수 있습니다. 로고 파일 경로는 그 맥에도 같은 파일이 있어야 합니다.
- 코인(Binance/Bybit/OKX/Upbit)은 웹소켓 실시간 스트리밍입니다. 끊기면 자동 재연결하고, 그 동안은 폴링으로 폴백합니다.
- 주식 갱신 주기: 5~300초 (기본 15초). 주식/지수(Yahoo)에만 적용됩니다. 너무 짧으면 소스 차단 위험이 커집니다.
- 알림 쿨다운: 0이면 기준 돌파 시 1회만 알림. 숫자를 넣으면 같은 종목·같은 방향 반복 알림이 그 간격 이상일 때만 가고, 기준 위에 계속 있으면 쿨다운마다 재알림합니다.
