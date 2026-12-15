# Layout — drcFix (Virtuoso SKILL)

Calibre DRC 결과(ASCII results DB)를 읽어서, Virtuoso에 열린 레이아웃의 단순한 DRC 위반을 룰 테이블대로 자동 수정하는 SKILL 스크립트입니다.
자동으로 못 고치는 위반은 마커와 로그로 남깁니다. Claude 없이 회사 서버에서 단독으로 동작합니다.

> ⚠️ 아직 실제 Virtuoso에서 실행해 보지 않은 코드입니다. 처음에는 반드시 테스트 셀이나 레이아웃 복사본에서 `?dryRun t`로 시작하세요.

## 파일

| 파일 | 내용 |
|---|---|
| `skill/drcFix.il` | 본체 (파서, 수정 로직, 마커, undo) |
| `skill/drcFix_config.il` | 룰 테이블 **예시**. 룰 이름과 수치를 실제 PDK 값으로 바꿔서 사용 |
| `skill/example/sample_drc.db` | 형식 확인용 가짜 결과 DB |
| `skill/example/make_test_cell.il` | 위 DB와 짝이 맞는 테스트 셀 생성 |

## 1. Calibre 설정

룰 덱(runset)에 아래 설정이 있어야 합니다.

```
DRC RESULTS DATABASE "drc.db" ASCII
DRC CELL NAME NO          // 결과를 탑 셀 좌표(flat)로 출력
```

`DRC CELL NAME YES`로 나온 서브셀 결과는 읽기만 하고 수정 없이 SKIP 처리합니다.

## 2. 룰 테이블 작성 (`drcFix_config.il`)

```lisp
drcFixGrid = 0.001                          ; manufacturing grid
drcFixAddRule(?rule "M1.W.1" ?type 'minWidth ?layer list("M1" "drawing") ?value 0.10 ?space 0.10)
drcFixAddRule(?rule "^M[0-9]+\\.S\\." ?regex t ?type 'report)
```

| `?type` | 하는 일 | 필요한 키 |
|---|---|---|
| `minWidth` | 얇은 구간에 패치를 덧대 폭을 `?value`까지 키움 | `?layer ?value` |
| `fillGap` | 노치나 같은 도형 안의 틈을 메움 | `?layer` |
| `minArea` | 작은 사각형을 긴 쪽 방향으로 늘려 면적을 `?value`(um²)까지 키움 | `?layer ?value` |
| `enclosure` | `?inner` 컷(비아/컨택) 주변의 `?layer`를 `?value` 또는 `list(ex ey)`만큼 키움 | `?layer ?inner ?value` |
| `report` | 수정하지 않고 마커와 로그만 남김 | - |

- 룰은 **위에서부터 처음 매칭되는 것**이 적용됩니다. 구체적인 룰을 regex 룰보다 위에 두세요.
- `?space`를 주면, 패치가 그 거리 안에서 다른 도형에 닿을 경우 수정하지 않습니다. 새 spacing 위반이나 쇼트를 막는 용도이니 해당 레이어의 최소 spacing 값을 넣는 걸 권장합니다.
- 테이블에 없는 룰은 `UNMAPPED`로 로그에 남습니다.

## 3. 실행 (CIW)

```lisp
load("/path/skill/drcFix.il")
load("/path/skill/drcFix_config.il")

drcFixRun("/path/drc.db" ?dryRun t)   ; 형상은 그대로, 마커만 생성 → 결과 확인
drcFixClearMarkers()
drcFixRun("/path/drc.db")             ; 실제 패치 생성 (저장은 하지 않음)
drcFixUndo()                          ; 마음에 안 들면 이번 패치 전부 제거
```

그다음 저장하고 Calibre DRC를 다시 돌립니다. 위반이 줄어들 때까지 반복하고, 마지막에 **LVS를 꼭** 확인하세요.

`drcFixRun` 옵션:

| 옵션 | 기본값 | 설명 |
|---|---|---|
| `?cv` | 현재 편집 창 | 대상 셀뷰 |
| `?dryRun` | `nil` | `t`면 패치 없이 마커만 생성 |
| `?logFile` | `./drcFix.log` | 로그 파일 |
| `?mark` | `t` | 고치지 못한 위반에 마커를 그림 |

로그 한 줄 예시:

```
FIXED    M1.W.1                   (0.9900 2.0000)(1.0900 2.5000)  width +0.0200 along x
SKIP     M1.S.NOTCH               (4.0000 1.0000)(4.0500 1.2000)  gap is between 2 separate shapes (sameShape)
REPORT   M1.S.2                   (7.0000 7.0000)(7.0800 7.4000)  manual fix
```

## 4. 테스트 셀로 먼저 해보기

1. `example/make_test_cell.il`의 레이어 이름을 내 테크에 있는 이름으로 바꿉니다.
2. `drcFix_config.il`에서도 같은 레이어 이름을 쓰도록 맞춥니다.
3. CIW에서 실행합니다.

```lisp
load("/path/skill/example/make_test_cell.il")
drcFixMakeTestCell("MY_SCRATCH_LIB")
drcFixRun("/path/skill/example/sample_drc.db" ?dryRun t)
```

정상이면 `DRY=3 REPORT=1`이 나옵니다(minWidth, minArea, enclosure 각 1건 + spacing 1건).

## 안전 장치와 한계

- 패치는 원래 도형과 **별도의 사각형**으로 추가하고 merge하지 않습니다. Calibre는 같은 레이어를 합쳐서 보기 때문에 DRC 결과는 같고, 이 덕분에 `drcFixUndo()`가 정확하게 동작합니다.
- 수정은 열린 셀뷰의 **탑 레벨 도형만** 대상으로 합니다. 서브셀 안의 위반은 `SKIP`으로 남기니, 그 셀을 열어서 고치세요.
- 패치가 다른 도형에 닿거나 `drcFixMaxGrow`보다 커지는 경우에는 수정하지 않습니다.
- `fillGap`은 서로 다른 net 사이는 절대 메우지 않습니다. GDS로 가져온 레이아웃에는 net 정보가 없으므로, 기본값 `?sameShape t`에서는 한 도형 안의 노치(또는 맞닿은 사각형 두 개)만 메웁니다.
- stdVia/customVia 객체의 enclosure 위반은 비아 파라미터를 수정하라는 메시지만 남깁니다.
- 다음 위반은 `report`로 두고 직접 고치세요.
  - 서로 다른 net 사이의 spacing
  - density, antenna
  - 코너 대 코너, 대각선 위반
  - 디바이스 근처 룰
- 마커 레이어(기본 `y0 drawing`)는 테크에 존재해야 합니다. `drcFixClearAllMarkers()`는 그 레이어의 도형을 **전부** 지우므로, 해당 레이어를 다른 용도로 쓰지 않을 때만 사용하세요.

## 보안

PDK 룰 수치, 룰 덱, GDS는 이 저장소에 넣지 마세요. 실제 값은 사내에서 `drcFix_config.il`에만 채우면 됩니다.
외부에서 받은 스크립트를 사내 서버에 반입할 때는 회사 규정을 따르세요.
