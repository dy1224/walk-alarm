# 산책 알람 (Walk Alarm)

걸어야 멈추는 알람. 알람이 울리면 폰을 들고 방 → 복도 → 엘리베이터 → 산책지로 나가야 하고,
주변 밝기(Bv)가 계속 변하는 동안만 소리가 멈춘다. 멈춰 서면 다시 울린다.

맥 없이 만든다. 코드는 윈도우에서 쓰고, 빌드는 GitHub Actions의 macOS 러너에서,
설치는 윈도우의 Sideloadly로 무료 Apple ID 서명을 붙여서 한다.

- 최소 iOS: **26.0**
- 언어/프레임워크: Swift 6 · SwiftUI · (2단계 이후) AlarmKit, AVFoundation
- 프로젝트 정의: **XcodeGen** (`project.yml`). `.xcodeproj`는 저장소에 넣지 않고 러너에서 생성한다.

---

## 현재 진행 상태

| 단계 | 내용 | 상태 |
| --- | --- | --- |
| 1 | 빈 앱 + 빌드 워크플로 + 로그 화면 | ✅ 실기기 통과 (2026-09-25) |
| 2 | AlarmKit 알람 1개 + "미션 시작" 버튼으로 앱 열기 | ✅ 실기기 통과 (2026-09-25) |
| 3 | 카메라 Bv 측정 + 실시간 그래프 + CSV 내보내기 | ✅ v0.3.0 build 6, 측정 1회차 완료 |
| 4 | 상태 머신 + 앱 내 울림/일시정지 + 연쇄 알람 + "도착했어요" | 🔄 실기기 확인 대기 (build 9에 포함) |
| 5 | "오늘 꼭 할 일" 하나를 적어야 해제 + 산책 켜기/끄기 | 🔄 v0.5.0 build 9 · 실기기 확인 대기 |

(5단계) "도착했어요"를 누르면 바로 꺼지지 않고 **오늘 꼭 할 일 하나**를 적어야 꺼진다. 적는 동안에는 소리가 멈추고,
60초 동안 입력이 없거나 앱을 벗어나면 다시 울린다. 적은 할 일은 그날 알람 화면에 보인다. 내용은 기기에만 두고 로그·CSV에는 글자 수만 남긴다.
알람 화면의 "산책하고 적기"를 끄면 걷지 않고 할 일만 적어 끈다.

(4단계) 알람이 울리면 "미션 시작"으로 앱이 열리고 **울림 화면**이 전체를 덮는다. 앱 안에서 경고음이
무음 스위치와 상관없이 반복해서 울리고, 폰을 들고 걸어서 **밝기가 연속으로 바뀌고 걸음 수도 늘어나는 동안만** 소리가 멈춘다.
멈춰 서면 15초 뒤 다시 울리고, 앱을 벗어나면 바로 다시 울린다. 화면을 두드리면 60초 동안 소리만 멈춘다(엘리베이터·신호등용, 시간은 안 쌓임).
걸은 시간이 10분 쌓이면 "도착했어요"를 누를 수 있다. 본 알람과 함께 **2분 간격 연쇄 알람 15개**를 미리 예약해 두고, 해제할 때만 취소한다.

상태 머신 (`Core/AlarmStateMachine.swift` 한 곳에서만 전환, 전환마다 로그):

```
IDLE → (알람 시각) → RINGING
RINGING → (밝기 연속 변화 + 걸음 증가) → MOVING
MOVING → (밝기 변화 없음 / 걸음 없음 / 앱 이탈) → RINGING
RINGING·MOVING → (화면 두드림) → GRACE
GRACE → (TAP_GRACE_SEC 경과 / 앱 이탈) → RINGING
GRACE → (다시 이동 시작) → MOVING
MOVING·GRACE → (도착했어요 버튼, 누적 ≥ UNLOCK_SEC) → WRITING
RINGING → (산책 끔 / 이미 도착함, 할 일 적기 버튼) → WRITING
WRITING → (입력 없이 60초 / 앱 이탈) → RINGING
WRITING → (할 일 적음) → DISMISSED → (닫기) → IDLE
```

(3단계) "측정" 탭: 후면 카메라 프레임의 EXIF BrightnessValue(Bv)를 1초마다 평균 내어
최근 60초 그래프와 판정 미리보기(변화 횟수·무변화 시간)를 보여 주고, 측정마다 CSV 두 개(1초 요약·프레임 원자료)를 남긴다.

(2단계) 저장한 시각에 AlarmKit 시스템 알람을 매일 울린다. 알람 화면에는 "미션 시작" 버튼 하나만 있고,
누르면 알람이 멈추면서 앱이 열린다. 무료 Apple ID 서명에서 AlarmKit이 잠금·무음 상태로 울리는 것을 확인했다.

---

## 파일 트리

```
walk-alarm/
├── project.yml                     XcodeGen 프로젝트 정의
├── README.md
├── .gitignore
├── .github/
│   └── workflows/
│       └── build.yml               macOS 러너에서 서명 없는 .ipa 빌드
└── WalkAlarm/
    ├── App/
    │   └── WalkAlarmApp.swift      @main, 시작 로그
    ├── Core/
    │   ├── AppLogger.swift         파일 로그 (Documents/Logs/*.log)
    │   ├── LogStore.swift          화면 표시용 실시간 로그 버퍼
    │   ├── AppInfo.swift           버전·기기 정보
    │   ├── Theme.swift             Night/Dawn/Signal/Ink 색, 세리프 글꼴
    │   ├── AlarmSettings.swift     알람 시각 저장 (UserDefaults)
    │   ├── AlarmScheduler.swift    AlarmKit 권한·매일 알람·연쇄 알람 15개 예약/취소, 울림 감지
    │   ├── AlarmStateMachine.swift 울림 세션 상태 머신 (IDLE/RINGING/MOVING/GRACE/DISMISSED), 1초 판정
    │   ├── AlarmSound.swift        앱 내 경고음 (.playback, 반복, 멈춤 = 볼륨 0)
    │   ├── DailyTask.swift         오늘 꼭 할 일 저장·검사, 산책 켜기/끄기 설정
    │   ├── StepCounter.swift       CMPedometer 걸음 수, 권한 상태
    │   ├── DetectionSettings.swift 판정 파라미터 7개 (UserDefaults)
    │   ├── RingRecorder.swift      울림 세션 CSV (1초 한 줄 + 사건)
    │   ├── BrightnessMeter.swift   후면 카메라 프레임 EXIF Bv 읽기, 프리뷰용 세션
    │   ├── BrightnessModel.swift   (측정 탭) 1초 평균 B(t), 판정 미리보기, 측정 시작/멈춤
    │   ├── MeasurementRecorder.swift  측정 CSV (1초 요약 / 프레임 원자료)
    │   └── AlarmIntents.swift      알람 화면 "미션 시작" 버튼 (멈춤 + 앱 열기 + 울림 시작)
    ├── Views/
    │   ├── RootView.swift          탭 3개 (알람 / 측정 / 디버그) + 울림 화면 전체 덮기
    │   ├── RingingView.swift       울림 화면 (남은 시간, 빛의 선, 잠깐 멈춤, 도착했어요, 해제 연출)
    │   ├── WritingView.swift       할 일 적기 화면 (알람을 끄는 마지막 단계)
    │   ├── HomeView.swift          알람 설정 화면
    │   ├── MeasureView.swift       밝기 측정: 현재 Bv, 60초 그래프, 판정 미리보기, 구간 표시, CSV
    │   ├── DebugView.swift         디버그 화면 (울림 테스트, 판정 파라미터, 연쇄 알람, 울림 CSV, 로그)
    │   ├── LogViewerView.swift     로그 전체 보기
    │   └── Components/
    │       ├── GlassCard.swift     Liquid Glass 카드, InfoRow
    │       ├── LightLine.swift     실시간 Bv로 출렁이는 빛의 선
    │       └── CameraPreview.swift 흐린 배경용 카메라 프리뷰
    ├── Resources/
    │   └── Assets.xcassets/        앱 아이콘, AccentColor, LaunchBackground
    └── Support/
        └── Info.plist              권한 문구(카메라·동작·알람), UIBackgroundModes: audio
```

---

## 1. 빌드 (GitHub Actions)

저장소를 **공개(public)** 로 만들어야 macOS 러너를 무료로 쓸 수 있다.

```powershell
# 저장소 만들고 첫 푸시
cd walk-alarm
git init -b main
git add .
git commit -m "1단계: 빈 앱 + 빌드 워크플로 + 로그 화면"
gh repo create walk-alarm --public --source . --remote origin --push
```

푸시하면 `build` 워크플로가 자동으로 돈다.

```powershell
gh run watch                 # 진행 상황 보기
gh run view --log-failed     # 실패했을 때 실패한 단계 로그만 보기
```

성공하면 `WalkAlarm-unsigned-ipa` 라는 이름의 artifact가 생긴다.

```powershell
gh run download --name WalkAlarm-unsigned-ipa
```

`WalkAlarm-unsigned.ipa` 파일이 내려온다. 이 파일은 **서명이 없어서** 그대로는 설치되지 않는다.
서명은 다음 단계에서 Sideloadly가 붙인다.

### 워크플로가 하는 일

1. 러너에 설치된 Xcode 중 가장 높은 버전을 고르고, 26 미만이면 멈춘다
2. `brew install xcodegen` → `xcodegen generate`
3. `xcodebuild -sdk iphoneos -configuration Release CODE_SIGNING_ALLOWED=NO`
4. `Payload/WalkAlarm.app` 을 zip으로 묶어 `.ipa` 생성
5. artifact 업로드

러너 이미지에 Xcode 26이 없으면 `build.yml` 의 `runs-on: macos-26` 을 바꿔야 한다.
실패 로그의 "Runner에 설치된 Xcode 목록" 단계를 보면 어떤 버전이 있는지 알 수 있다.

---

## 2. 설치 (윈도우 + Sideloadly, 무료 Apple ID)

### 준비물

- [ ] Sideloadly ([sideloadly.io](https://sideloadly.io)) — 설치 중 안내에 따라 **Apple 웹사이트판** iTunes와 iCloud가 필요하다 (Microsoft Store 버전은 안 된다)
- [ ] 아이폰 USB 케이블
- [ ] Apple ID (무료 계정으로 충분)
- [ ] 아이폰 iOS 26 이상

### 순서

1. 아이폰을 USB로 연결하고, 아이폰에서 "이 컴퓨터를 신뢰" 를 누른다
2. Sideloadly를 켜고 `WalkAlarm-unsigned.ipa` 를 창에 끌어다 놓는다
3. Apple ID를 입력한다 (2단계 인증을 쓰면 **앱 암호**가 아니라 계정 암호를 넣고, 뜨는 인증 코드를 입력한다)
4. `Start` 를 누른다. 서명 후 설치까지 몇 분 걸린다
5. 설치가 끝나면 아이폰에서:
   - **설정 > 개인정보 보호 및 보안 > 개발자 모드** 를 켜고 재부팅
   - **설정 > 일반 > VPN 및 기기 관리** 에서 내 Apple ID를 **신뢰**
6. 홈 화면의 "산책 알람" 을 실행한다

### 무료 Apple ID의 제약

- 서명이 **7일** 마다 만료된다. 만료되면 Sideloadly로 같은 과정을 다시 하면 된다 (앱 데이터는 유지)
- 한 Apple ID로 7일에 앱 10개까지
- 무료 계정은 쓸 수 있는 entitlement가 제한된다. **2단계의 AlarmKit이 무료 서명에서 동작하지 않을 가능성이 있다.**
  그 경우 유료 개발자 계정($99/년)을 쓸지 다른 방식으로 갈지 결정해야 한다

---

## 3. 실기기 테스트 체크리스트

### 5단계 (지금)

- [ ] "도착했어요"를 누르면 소리가 멈추고 키보드와 함께 할 일 적기 화면이 뜬다
- [ ] 빈칸, `ㅋㅋ`, `ㅁㄴㅇㄹ`로는 꺼지지 않는다
- [ ] 입력 없이 60초가 지나면 다시 울리고, "할 일 적기"로 돌아가면 쓰던 글이 남아 있다
- [ ] 할 일을 적으면 알람과 연쇄 알람이 꺼지고, 알람 화면에 오늘 할 일이 보인다
- [ ] "산책하고 적기"를 끄면 걷지 않고 할 일만 적어 끌 수 있다

### 4단계 (함께 확인)

- [ ] 잠금·무음 상태에서 알람이 울린다
- [ ] 시스템 알람을 끈 뒤에도 2분 뒤 연쇄 알람이 울린다
- [ ] 걸으면 소리가 멈추고, 서면 15초 뒤 다시 울린다
- [ ] 렌즈만 가렸다 떼면 MOVING으로 넘어가지 않는다 (걸음 조건)
- [ ] 이동 중에 멈춰 서서 렌즈만 가렸다 떼면 약 15초 뒤 다시 울린다 (로그: `걸음 없음`)
- [ ] 화면을 두드리면 60초간 조용하고, 그동안 누적 시간은 오르지 않는다
- [ ] 앱을 벗어나면 계속 울린다
- [ ] 누적 10분 전에는 "도착했어요" 버튼이 눌리지 않는다
- [ ] 10분을 채우고 버튼을 누른 뒤 할 일을 적으면 알람이 완전히 꺼지고 연쇄 알람도 사라진다
- [ ] 배경이 누적 시간에 따라 밤에서 새벽으로 밝아진다

### 3단계 (측정 1회차 완료, 2026-09-25)

- [ ] 측정 탭에서 "측정 시작" → 카메라 권한 허용 → 1초마다 Bv가 바뀌고 그래프가 그려진다
- [ ] 손으로 카메라를 가리거나 불빛에 비추면 Bv가 크게 변하고 그래프에 점(유의미한 변화)이 찍힌다
- [ ] 폰을 가만히 두면 15초 뒤 "멈춤으로 판정"이 된다
- [ ] 방 → 복도 → 엘리베이터 → 밖까지 걸으며 구간 버튼을 누르고, 끝나면 "측정 멈추기"
- [ ] CSV 두 개(`-seconds.csv`, `-frames.csv`)를 내보낼 수 있다
- [ ] 측정 중 홈으로 나갔다 오면 그동안 기록이 비고(로그에 "카메라 중단"), 돌아오면 이어진다

### 2단계 (통과, 2026-09-25)

- [x] 알람을 켜면 AlarmKit 권한을 묻고, 허용하면 알람 화면에 "N시간 M분 뒤"가 보인다
- [x] 디버그 화면 "알람 (AlarmKit)"에 권한 "허용됨", 매일 알람 1개(`scheduled`)가 보인다
- [x] "1분 뒤 알람 테스트" → 화면 잠금 + 무음 스위치 켬 → 1분 뒤 시스템 알람이 소리와 함께 울린다
- [x] 알람 화면에 "미션 시작" 버튼 하나만 있고, 누르면 (잠금 해제 후) 앱이 열리며 "미션 시작으로 열렸어요"가 보인다
- [x] 로그에 `테스트 알람 예약` → `alerting` → `미션 시작 버튼으로 앱 열림`이 남는다

### 1단계 (통과, 2026-09-25)

- [x] Sideloadly 서명·설치가 끝까지 성공한다
- [x] 홈 화면에 아이콘이 생기고 앱이 실행된다 (바로 튕기지 않는다)
- [x] 알람 화면에 큰 시각이 보이고, 눌러서 시각을 바꾸면 저장된다
- [x] 앱을 끄고 다시 켜도 바꾼 시각이 남아 있다
- [x] 디버그 화면에 앱 정보(버전·iOS·기기)가 보인다
- [x] "테스트 로그 남기기" 를 누르면 로그가 늘어난다
- [x] "로그 파일 내보내기" 로 공유 시트가 뜨고 파일을 내보낼 수 있다
- [x] 앱을 껐다 켠 뒤에도 이전 로그가 파일에 남아 있다 (내보내서 확인)

---

## 판정 파라미터 (4단계)

디버그 화면에서 조정하고 UserDefaults에 저장한다. DELTA_BV는 3단계 측정으로 0.5 → 0.7
(손 떨림 거짓 이동 3/20 → 0/20, 걷기 판정 91% 유지).

| 파라미터 | 값 | 의미 |
| --- | --- | --- |
| DELTA_BV | 0.7 Bv | 한 번의 변화로 인정할 최소 밝기 차 |
| WINDOW_SEC | 10 s | 변화 횟수를 세는 구간 |
| MIN_CHANGES | 3회 | 이동으로 판정할 최소 변화 횟수 |
| MIN_STEPS | 5걸음 | 같은 WINDOW_SEC 안에서 이동으로 인정할 최소 걸음 증가 |
| STILL_SEC | 15 s | 다시 울리기까지의 시간 (밝기 변화 또는 걸음 중 하나라도 이만큼 없으면) |
| TAP_GRACE_SEC | 60 s | 화면을 두드렸을 때 소리를 미루는 시간 |
| UNLOCK_SEC | 600 s | "도착했어요" 버튼이 활성화되는 누적 이동 시간 (10분) |

MOVING 진입과 유지 모두 **밝기 변화 AND 걸음 증가**가 필요하다. 걸음 수 권한이 없으면 걸음 조건을 끄고 밝기만으로 판정하며, 울림 화면에 표시한다.

---

## 디자인: 새벽으로 나가는 길

| 이름 | 값 | 용도 |
| --- | --- | --- |
| Night | `#0E1224` | 이동 전, 앱 기본 배경 |
| Dawn | `#E9B99A` → `#A7C4DC` | 이동이 쌓일수록 번지는 새벽 하늘 |
| Signal | `#FF5A4E` | 울림 상태(멈춤 경고)에만 |
| Ink | `#F3F1EC` | 주요 텍스트 |

강조는 **배경 그라데이션**과 **빛의 선** 두 가지에만 쓴다. 나머지는 차분하게 둔다.
큰 시각은 New York(세리프) 가벼운 굵기, 그 외 UI는 SF Pro. 대문자 라벨은 쓰지 않는다.
