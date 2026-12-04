---
name: 둘러방
description: 실제로 촬영한 3D 공간으로 방을 보는 매물 앱 (iOS)
colors:
  sage: "#578049"
  sage-ink: "#4A6E3F"
  sage-soft: "#EDF4E9"
  sage-line: "#D2E4C9"
  ink: "#1C1C1E"
  warm-sub: "#6F695F"
  warm-faint: "#B3ADA3"
  field: "#F3F0EA"
  group: "#F8F6F2"
  line: "#ECE7DF"
  white: "#FFFFFF"
  danger: "#C8303D"
  warning: "#A65800"
  success: "#4A6E3F"
  night: "#121212"
  night-fill: "#FFFFFF24"
  night-sub: "#FFFFFFB3"
  scrim: "#0000008C"
  toast: "#000000C7"
  photo-shade: "#0000004D"
  camera-note: "#FFFFFFF0"
  scan-cover: "#4854D6"
  plan-door: "#A65800"
  plan-window: "#5AAAE6"
  here: "#0A84FF"
  kakao: "#FEE500"
  kakao-ink: "#000000D9"
typography:
  large-title:
    fontFamily: "SF Pro (system)"
    fontSize: "34pt"
    fontWeight: 700
  title:
    fontFamily: "SF Pro (system)"
    fontSize: "28pt"
    fontWeight: 700
  title3:
    fontFamily: "SF Pro (system)"
    fontSize: "20pt"
    fontWeight: 700
  headline:
    fontFamily: "SF Pro (system)"
    fontSize: "17pt"
    fontWeight: 600
  body:
    fontFamily: "SF Pro (system)"
    fontSize: "17pt"
    fontWeight: 400
  subheadline:
    fontFamily: "SF Pro (system)"
    fontSize: "15pt"
    fontWeight: 400
  footnote:
    fontFamily: "SF Pro (system)"
    fontSize: "13pt"
    fontWeight: 400
  caption:
    fontFamily: "SF Pro (system)"
    fontSize: "12pt"
    fontWeight: 400
  caption2:
    fontFamily: "SF Pro (system)"
    fontSize: "11pt"
    fontWeight: 400
rounded:
  s: "8pt"
  m: "12pt"
  l: "16pt"
  pill: "999pt"
spacing:
  xxs: "2pt"
  xs: "4pt"
  s: "8pt"
  m: "12pt"
  l: "16pt"
  xl: "20pt"
  xxl: "24pt"
  xxxl: "32pt"
  huge: "40pt"
components:
  button-primary:
    backgroundColor: "{colors.sage}"
    textColor: "{colors.white}"
    typography: "{typography.body}"
    rounded: "{rounded.m}"
    height: "52pt"
  button-secondary:
    backgroundColor: "{colors.sage-soft}"
    textColor: "{colors.sage-ink}"
    typography: "{typography.subheadline}"
    rounded: "{rounded.m}"
    height: "46pt"
  chip:
    backgroundColor: "{colors.field}"
    textColor: "{colors.ink}"
    typography: "{typography.subheadline}"
    rounded: "{rounded.pill}"
    height: "36pt"
  chip-selected:
    backgroundColor: "{colors.ink}"
    textColor: "{colors.white}"
    rounded: "{rounded.pill}"
  quick-filter-selected:
    backgroundColor: "{colors.sage}"
    textColor: "{colors.white}"
    rounded: "{rounded.pill}"
    height: "34pt"
  field:
    backgroundColor: "{colors.field}"
    textColor: "{colors.ink}"
    typography: "{typography.body}"
    rounded: "{rounded.m}"
    height: "50pt"
  search-field:
    backgroundColor: "{colors.field}"
    textColor: "{colors.ink}"
    typography: "{typography.subheadline}"
    rounded: "{rounded.pill}"
    height: "44pt"
  group:
    backgroundColor: "{colors.group}"
    rounded: "{rounded.l}"
  photo-badge-3d:
    backgroundColor: "{colors.sage}"
    textColor: "{colors.white}"
    typography: "{typography.caption2}"
    rounded: "{rounded.pill}"
---

# Design System: 둘러방

값의 원본은 `Dulleobang/App/Theme.swift` 의 `DB` 입니다. 이 문서와 코드가 다르면 코드를 따르고 이 문서를 고쳐 주세요.

## Overview

**Creative North Star: "실측 노트"**

흰 바탕에 따뜻한 베이지 회색 글자를 쓰고, 세이지 그린 하나로 누를 곳과 3D 공간을 표시합니다. 방을 고르는 사람이 가격, 크기, 실측 치수를 빨리 읽게 하는 것이 먼저라서 장식은 적고 숫자와 이름이 화면의 중심에 옵니다. 화면 구조는 발표 자료의 StayView 데모를 따르고, 컨트롤은 iOS 기본 컨트롤(탭 바, 내비게이션, 시트, 분할 컨트롤, 메뉴)을 씁니다.

**Key Characteristics:**
- 밝은 화면(라이트 모드 고정). 3D 뷰어만 어두운 화면입니다.
- 초록은 누를 곳, 선택, 3D 표시에만 씁니다.
- 구분은 여백, 정렬, 글자 크기로 합니다. 카드와 알약은 누를 수 있거나 따로 떨어진 항목일 때만 씁니다.
- 글자 크기는 iOS 글자 스타일(Dynamic Type)을 따릅니다.

## Colors

따뜻한 베이지 회색 바탕 위에 세이지 그린 하나를 쓰는 차분한 색입니다.

### Primary
- **세이지** (#578049): 큰 버튼 바탕, 고른 칩, 3D 표시, 지도 핀. 흰 글자와 4.6:1.
- **세이지 잉크** (#4A6E3F): 연한 초록 바탕 위의 초록 글자, 상태 표시 글자.
- **연한 세이지** (#EDF4E9) **와 초록 테두리** (#D2E4C9): 보조 버튼과 바로가기 바탕, 그 테두리.

### Neutral
- **잉크** (#1C1C1E): 본문 글자.
- **따뜻한 보조 글자** (#6F695F): 설명, 날짜, 보조 정보. 흰 바탕 5.4:1, 입력칸 바탕 4.8:1.
- **흐린 베이지** (#B3ADA3): 아이콘과 자리표시 전용이고 글자에는 쓰지 않습니다 (2.2:1).
- **입력칸** (#F3F0EA), **묶음 바탕** (#F8F6F2), **선** (#ECE7DF).

### 상태
- **위험** (#C8303D): 오류 글자, 지우기, 관심 하트.
- **주의** (#A65800): 기다림, 덜 찍힌 곳.
- **완료** (#4A6E3F): 완료, 들어감.
- 3D 뷰어(어두운 화면)에서는 같은 이름의 밝은 값이 자동으로 쓰입니다. 흰 글자를 올리는 바탕에는 `dangerFill`, `warningFill` 을 씁니다.

### 어두운 화면과 사진 위
- **밤** (#121212): 3D 뷰어 아래 도구 막대 바탕.
- **밤 버튼** (흰색 14%) 과 **밤 보조 글자** (흰색 70%): 어두운 바탕 위의 버튼 바탕, 보조 글자, 고르지 않은 칸의 글자.
- **가림막** (검정 55%): 3D 화면과 사진 위 글자의 바탕, 카메라 화면 위 안내 뒤. 잠깐 뜨는 알림 바탕은 검정 78% 입니다.
- **사진 그늘** (검정 30%): 사진 위아래에 깔아 그 위의 버튼과 칩이 보이게 합니다.
- **촬영 알림** (흰색 94%): 촬영 화면의 흰 표시(넓이)와 짧은 알림 바탕. 글자는 잉크입니다.
- **촬영 덮개** (#4854D6, 62%): 방 촬영 중 카메라 화면에서 아직 안 찍힌 곳을 덮는 파랑. 글자나 버튼에는 쓰지 않습니다.
- **카카오** (#FEE500) 와 **카카오 글자** (검정 85%): 카카오 로그인 버튼에만 씁니다.

### Named Rules
**글자 대비 규칙.** 글자는 바탕과 4.5:1 이상이어야 합니다. 흐린 베이지는 글자에 쓰지 않습니다.
**초록 하나 규칙.** 초록은 누를 곳, 선택, 3D 표시에만 씁니다. 장식으로 칠하지 않습니다.

## Typography

**Body Font:** SF Pro (iOS 기본 글꼴)
**Character:** 앱 전체를 한 글꼴로 쓰고, 굵기와 크기 단계로 위계를 만듭니다.

### Hierarchy
- **Large Title** (700, 34pt): 첫 화면의 큰 제목.
- **Title** (700, 28pt): 매물 상세의 가격.
- **Title 3** (700, 20pt): 구역 제목 ("3D 공간", "상세 정보").
- **Headline** (600, 17pt): 목록의 가격, 시트 제목.
- **Body / Subheadline** (400, 17pt / 15pt): 본문과 목록 글자.
- **Footnote / Caption** (400, 13pt / 12pt): 보조 정보, 상태 표시.
- **Caption 2** (11pt): 사진 위 3D 표시, 지도 핀. 이보다 작게 쓰지 않습니다.

### Named Rules
**글자 스타일 규칙.** 크기는 `.font(.caption)` 처럼 iOS 글자 스타일로만 정합니다. 숫자로 정한 크기는 로고 글자뿐입니다. 지도 핀과 사진 위 표시처럼 커지면 가리는 곳은 `dynamicTypeSize` 로 상한만 둡니다.
**굵게 규칙.** 굵은 글씨는 가격, 구역 제목, 고른 상태에만 씁니다.

## Layout

간격은 2, 4, 8, 12, 16, 20, 24, 32, 40pt 만 씁니다 (`DB.Space`). 화면 가장자리 여백은 20pt, 목록 화면은 16pt 이고, 구역 사이는 24~32pt, 한 묶음 안은 4~12pt 입니다. 아이폰 전용이고 세로 화면만 씁니다.

## Elevation & Depth

평평한 화면이 기본입니다. 그림자는 지도, 사진, 3D, 카메라 화면 위에 떠 있는 것에만 쓰고, 값은 `DB.Shadow` 의 세 가지뿐입니다 (`.dbShadow(.card)`).

### Shadow Vocabulary
- **card** (검정 15%, 흐림 10pt, 아래로 4pt): 알림 배너, 지도 미리보기 카드, 고른 지도 핀, 촬영 안내.
- **pin** (검정 25%, 흐림 4pt, 아래로 2pt): 지도 핀과 묶음 표시, 지도 위 빠른 필터와 필터 버튼, 사진 위 하트와 3D 칩, 눈높이 바 손잡이.
- **bar** (검정 8%, 흐림 8pt, 위로 2pt): 매물 상세 아래 버튼 줄, 지도 아래 목록 시트.

## Shapes

모서리는 작은 사진 8pt, 버튼과 입력칸과 카드 12pt, 화면 위에 뜬 큰 묶음 16pt 입니다 (`DB.Radius`). 알약 모양은 누르는 칩과, 사진이나 3D 화면 위의 표시에만 씁니다.

## Components

### Buttons
- **Primary:** 세이지 바탕, 흰 글자, 높이 52pt, 모서리 12pt. 화면에서 가장 중요한 동작 하나에만 씁니다.
- **Secondary:** 연한 세이지 바탕, 세이지 잉크 글자, 높이 46pt.
- **작은 알약 버튼:** 보이는 크기는 작아도 누르는 곳은 44pt 입니다.

### Chips
- **Style:** 입력칸 색 바탕, 잉크 글자, 높이 36pt (누르는 곳 44pt).
- **State:** 고르면 잉크 바탕에 흰 글자. 지도와 홈의 빠른 필터는 고르면 세이지 바탕입니다.

### Cards / Containers
- **쓰는 곳:** 누를 수 있는 것(매물 카드, 바로가기, 지도 미리보기)과 마이페이지 메뉴 묶음.
- **쓰지 않는 곳:** 누를 수 없는 정보 묶음(가격 아래 4칸, 3D 공간 요약, 옵션). 여백과 글자 크기로 나눕니다.

### Inputs / Fields
- **Style:** 입력칸 색 바탕, 높이 50pt, 모서리 12pt. 검색칸은 높이 44pt 의 알약 모양이고, 홈과 채팅이 같은 모양입니다.
- **Error:** 칸 아래에 위험 색 글자로 무엇이 틀렸고 어떻게 고치는지 씁니다.

### Navigation
- 탭 바(홈, 둘러보기, 채팅, 마이페이지)와 내비게이션 스택은 iOS 기본 것을 씁니다. 홈과 마이페이지 맨 위는 데모 화면을 따라 직접 만든 머리말입니다.
- 둘 중 하나 고르기는 iOS 분할 컨트롤(`SegmentedPills`)을 씁니다.

### 상태 표시 (StatusLabel)
- 사진 밖의 상태(3D 공간, LiDAR 실측, 인증 중개사, 3D 생성 상태)는 바탕 없이 아이콘과 글자로 씁니다. 사진 위에서만 바탕이 있는 표시(3D 알약, 인증 동그라미)를 씁니다.

### 매물 사진 칸
- 높이 320pt 입니다. 위아래에 그늘(`photoShade`)을 깔고, 아래 왼쪽에 사진 수, 3D로 보기, 평면도 칩을 둡니다.
- 3D 를 준비하는 동안(서버가 만드는 중, 이 기기로 받는 중) 사진 칸이 짧은 방 미리보기 영상이 됩니다. 사진마다 3초, 넘어갈 때 0.8초 겹침, 확대는 1.15배까지이고 첫 사진은 제자리에서 시작합니다. 아래 가장자리에 사진마다 한 칸인 흰 막대(2pt, 빈 칸은 흰 35%)가 차오르고 사진 칩 아이콘이 재생 표시로 바뀝니다. 누르거나 밀면 멈춥니다. 동작 줄이기에서는 움직이지 않고 겹쳐 넘기기만 합니다.
- 3D 를 받는 동안 3D 칩은 세이지 바탕에 흰 진행 고리와 '3D 준비 중'입니다.

### 시작 화면
- 흰 바탕 가운데에 로고(앱 아이콘 그림, 96pt)만 둡니다. 시스템 시작 화면(`UILaunchScreen`: `LaunchBackground`, `LaunchLogo`)과 앱 안 `LaunchView` 가 같은 그림을 같은 자리에 두어 이어져 보이고, 앱 안 화면에서 로고 아래 앱 이름(title2, heavy, 잉크)과 아래쪽 불러오는 표시가 천천히 나타납니다. 첫 화면이 준비되면 걷힙니다.

### 3D 뷰어
- 어두운 화면입니다. 위 머리말은 검정, 아래 도구 막대는 `night` 바탕이고 버튼은 44pt 입니다. 입주 예상에는 "AI로 만든 예상 모습"을 늘 표시합니다.
- 처음 여는 동안에는 불러오는 표시 뒤에 방 미리보기 영상을 검정 35% 로 어둡게 깔고(영상 사진을 불러오기 전에는 첫 사진), 장면이 열리고 0.5초 뒤에 0.5초 동안 걷습니다.
- 평면에서 카메라는 가구 상자 속으로 들어가지 않습니다. 가구 가까이 가면 경사를 따라 미리 올라가 그 가구를 30 cm 위에서 내려다봅니다(한 번에 튀어 오르지 않게).
- 방 메시에서 찾은 가구 윗면(가구 목록이 없는 촬영 방)은 화면에 따로 그리지 않습니다. 그 위에 얹으면 카드에 '기존 가구 위에 얹음', 겹치면 '기존 가구와 겹침'으로 씁니다.

### 촬영 화면
- Polycam 의 공간 촬영 화면을 따릅니다. 위아래는 검은 띠이고, 카메라는 그 사이에 사진 비율(3:4) 그대로 둡니다. 보이는 것이 저장되는 사진입니다.
- 카메라 위 왼쪽은 흰 표시(넓이나 사진 수, 가구 수), 오른쪽은 경고 아이콘 하나, 가운데 위는 짧은 알림, 오른쪽 가운데는 손전등, 아래쪽은 지금 할 일 한두 줄입니다.
- 흰 표시와 짧은 알림은 `cameraNote` 바탕에 잉크 글자, 아래쪽 안내는 가림막 바탕에 흰 글자입니다. 경고 아이콘은 `dangerFill`(사진이 망가지는 중)과 `warningFill`(습관) 두 가지입니다.
- 아래 띠 가운데는 흰 고리 버튼(시작, 일시정지, 이어 찍기, 저장 중)이고 고리 위 초록이 진행입니다. 오른쪽 완료 버튼은 사진이 모이면 세이지 바탕으로 켜집니다.
- 방 촬영(LiDAR)을 시작하면 카메라 화면을 `scanCover` 로 덮습니다. LiDAR 가 본 면은 덮개가 걷히고 흰 그물(면 16%, 선 50%)로 보입니다. RoomPlan 이 찾은 벽, 문, 창은 흰 선(1 cm), 가구 상자는 가는 흰 선(5 mm, 75%)으로 그립니다. RoomPlan 의 안내("천천히 움직여 주세요")는 가운데 위 짧은 알림으로 띄웁니다.
- 완료를 누르면 카메라 자리에 지금까지 찍은 것을 3D 로 보여 줍니다. `night` 바탕에 LiDAR 그물은 회색 점토, 벽은 흰 선, 가구는 가는 흰 선, 사진을 찍은 자리는 세이지 선입니다. 아래 띠 왼쪽은 '더 찍기'(테두리만), 오른쪽은 '올리기' 또는 '끝내기'(세이지 바탕)입니다.
- 촬영 화면이 열려 있는 동안에는 화면이 어두워지거나 잠기지 않습니다.

## Do's and Don'ts

### Do:
- **Do** 색, 글자 크기, 간격, 모서리, 그림자는 `DB` 값과 iOS 글자 스타일에서만 고릅니다. 새 값이 필요하면 `Theme.swift` 에 먼저 추가합니다.
- **Do** 누르는 것은 44pt 이상으로 만듭니다.
- **Do** 정보 줄의 여러 값은 쉼표로 잇습니다 ("원룸, 7평, 4층"). 같은 값의 단위만 바꾼 것은 괄호에 씁니다 ("23.1㎡ (7평)").
- **Do** 문 0개처럼 없는 값은 쓰지 않습니다.

### Don't:
- **Don't** 화면 문구에 가운뎃점, 줄표, 장식용 화살표, 이모지를 쓰지 않습니다.
- **Don't** 누를 수 없는 상태 표시를 알약이나 카드로 감싸지 않습니다.
- **Don't** 아이콘을 둥근 상자에 넣어 장식하지 않습니다.
- **Don't** `Color.red`, `.orange` 같은 시스템 색을 바로 쓰지 않습니다. `DB.danger`, `DB.warning`, `DB.success` 를 씁니다. 카메라 화면 위의 촬영 고리, 촬영 지도, 가구 촬영 표시만 iOS 시스템 색(초록, 노랑, 주황, 빨강)을 씁니다.
- **Don't** 서버 상태 이름, API 경로, 개발 용어를 사용자 화면에 내보내지 않습니다.
