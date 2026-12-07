# Discord Phoenix + Sunbird, 한 줄 설치

친구한테 Discord로 보낼 때 아래 두 줄만 붙여넣으면 된다.

## 설치 (PowerShell)

```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/CrashedSystem/phoenix-oneclick/main/Phoenix-Install.ps1 -OutFile $env:TEMP\p.ps1; & $env:TEMP\p.ps1"
```

먼저 확인만:

```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/CrashedSystem/phoenix-oneclick/main/Phoenix-Install.ps1 -OutFile $env:TEMP\p.ps1; & $env:TEMP\p.ps1 -DryRun"
```

## 뭐 하는 건지

1. Discord의 미공개 Rust 클라이언트(Phoenix) 261 MB를 Discord 자사 CDN이 아닌 공개 미러에서 받아 **SHA-256 검증** 후 설치
2. 설치된 `Discord.exe`/`DiscordCanary.exe`의 **Authenticode 서명이 `Discord Inc.`인지 확인** — 다르면 중단
3. Sunbird 런처를 받아 **Sunbird 공식 `version.json`의 CRC-32와 대조**
4. 접근 게이트를 여는 런처를 띄우고 `phoenix.dll`이 실제로 로드됐는지 확인

## 옵션

| 옵션 | 뜻 |
| --- | --- |
| `-DryRun` | 받아서 검증만, 설치 안 함 |
| `-Interactive` | Discord 설치를 GUI로 클릭해서 |
| `-AutoStart` | 로그인 시 자동 실행 |
| `-NoAutoUpdate` | Sunbird 로더 자동 업데이트 끔 |
| `-Uninstall` | 전부 제거 |

## 경고

- Phoenix는 Discord 내부 알파다. 게이트 우회 + 클라이언트 모드는 **Discord 약관 위반**이고 **계정 정지 리스크**가 있다.
- Sunbird 런처와 `phoenix.dll`은 **코드 서명이 없어서** SmartScreen이 경고한다. 정상이다.
- 백신이 `phoenix.dll`을 잡을 수 있다. 그건 오탐이 아니라 "Discord.exe를 패치하는 DLL"이라는 사실에 대한 정확한 탐지다.
- 정품 Discord(`%LOCALAPPDATA%\Discord`)와 로그인 데이터는 건드리지 않는다. 둘 다 동시에 실행 가능.

## 제거

```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/CrashedSystem/phoenix-oneclick/main/Phoenix-Install.ps1 -OutFile $env:TEMP\p.ps1; & $env:TEMP\p.ps1 -Uninstall"
```

## 검증 기준

| 대상 | 기준 |
| --- | --- |
| Discord setup | SHA-256 `99ad256d…528f8` (스크립트에 고정) |
| Discord 클라이언트 | Authenticode `CN=Discord Inc.` |
| Sunbird 런처 | `version.json` CRC-32 (라이브), 실패 시 SHA-256 `bfdd6cc8…2bcd7` |
| Sunbird 로더 | Sunbird 자신이 CRC 검증 |
