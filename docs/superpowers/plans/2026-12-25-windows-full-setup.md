# Windows Full Setup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Chạy một lệnh là máy Windows mới hoặc máy mượn có đủ tool và config; chạy một lệnh khác để trả config cũ.

**Architecture:** `bootstrap.ps1` lo Scoop, Git và clone, rồi gọi `windows/setup.ps1`. `setup.ps1` chạy các script con trong cùng process; mỗi script con phát ra object kết quả, `setup.ps1` gom lại và in tổng kết. Mọi test chạy qua `windows/test.ps1` trong thư mục tạm với home giả và lệnh giả.

**Tech Stack:** PowerShell 5.1 và 7, Scoop, winget (chỉ Docker Desktop), GitHub Actions, Claude Code hooks và skills. Không dùng Pester.

**Spec:** `docs/superpowers/specs/2026-12-25-windows-full-setup-design.md`

## Global Constraints

- Script chạy được trên Windows PowerShell 5.1 và PowerShell 7.
- File `.ps1` chỉ dùng ký tự ASCII: PowerShell 5.1 đọc sai UTF-8 không BOM.
- Mọi script chạy riêng được phải tự đặt `$ErrorActionPreference = 'Stop'`.
- **Không chạy setup, apply, restore, bootstrap hay lệnh cài gói trên máy thật.** Chỉ chạy qua `windows/test.ps1`.
- Không cài được Scoop hoặc Git thì dừng. Mọi lỗi khác: ghi lại, làm tiếp, cuối cùng exit 1.
- Bản backup gốc không bao giờ bị ghi đè.
- Ghi và đọc `backup.json` bằng `[IO.File]` với UTF-8; `Set-Content` của 5.1 làm hỏng đường dẫn có dấu.
- Skill viết bằng tiếng Anh. Commit theo Conventional Commits, không có dòng ghi công AI.
- **Commit chỉ khi người dùng đã đồng ý; push phải hỏi riêng.** Làm trên branch `feat/windows-full-setup`. Chưa được đồng ý thì bỏ qua các bước Commit bên dưới.

## Review Focus

1. Tên user Windows có dấu và dấu cách (`Nguyễn Văn A`): cài, backup và restore vẫn đúng. (Task 4)
2. Config của chủ máy là symlink tới dotfiles của họ: không ghi xuyên qua link; restore tạo lại link. (Task 4)
3. Restore lỗi ở một file: các file khác vẫn được trả, file lỗi vẫn còn backup, exit 1. (Task 4)
4. Setup bị ngắt giữa chừng rồi chạy lại: restore vẫn trả đúng bản gốc đầu tiên. (Task 4)
5. Dòng sai định dạng trong `packages.txt`: dừng trước khi cài bất cứ gì, báo số dòng. (Task 3)

---

### Task 1: Hộp cách ly

**Files:**
- Create: `windows/test.ps1`, `windows/test-fakes/prelude.ps1`, `windows/test-fakes/scoop.ps1`, `.gitignore`

**Interfaces — Produces:**
- CLI: `windows/test.ps1 [-Filter <wildcard>] [-Shell both|powershell|pwsh]`, mặc định `*` và `both`. In `PASS|FAIL|SKIP <shell> <tên>`; có FAIL thì exit 1. `both` chạy hai shell song song bằng process con. Không có `pwsh` thì SKIP.
- `$Scenarios`: ordered hashtable, tên → scriptblock. Task sau chỉ thêm mục vào đây.
- `New-Sandbox [-Tools <string[]>] [-HomeName <string>] -> string`: tạo thư mục trong `$env:TEMP`, copy `git`, `vscode`, `windows`, `bootstrap.ps1` (nếu có) vào `<root>\repo`, tạo home và lệnh giả. Mặc định `-Tools scoop,git,code,winget,wsl`, `-HomeName home`.
- `Invoke-Sandbox -Root <string> -Command <string> [-Env <hashtable>] -> { ExitCode:int; Output:string; Calls:string[] }`: chạy `Command` trong process con cùng loại shell, timeout 45 giây.
- `Assert-True <bool> <message>`, `Assert-Equal <expected> <actual> <message>`.
- Biến điều khiển lệnh giả, danh sách ngăn bằng `;`: `FAKE_FAIL` (gói, bucket, extension hoặc `scoop-installer`, `clone`), `FAKE_APPS` (DisplayName trong registry), `FAKE_NO_SYMLINK=1`, `FAKE_NO_WSL=1`.

**Hành vi lệnh giả** (mỗi lần gọi ghi một dòng vào `Calls`, ví dụ `scoop install main/git`):
- `scoop install <bucket>/<name>`: tạo `<scoop>\apps\<name>\current\scoop-install.json`. `git` tạo thêm shim; `vscode` tạo thêm `current\data` và `current\bin\code.cmd`. Gói trong `FAKE_FAIL`: exit 1, không tạo gì.
- `scoop bucket add <name>`: tạo `<scoop>\buckets\<name>`; thiếu Git thì exit 1; đã có thì exit 2, giống Scoop thật.
- `code --install-extension` lưu ID để `--list-extensions` trả lại. `git clone <url> <dir>` copy `<root>\repo` vào `<dir>`.
- `prelude.ps1` định nghĩa function đè cmdlet: `Set-ExecutionPolicy`, `Get-ExecutionPolicy`, `Invoke-RestMethod`, `Get-ItemProperty` (chỉ trả `FAKE_APPS`), `New-Item` (báo lỗi khi tạo symlink nếu `FAKE_NO_SYMLINK=1`, còn lại gọi cmdlet thật). `Invoke-RestMethod -OutFile` ghi ra installer giả, installer này tạo shim `scoop.ps1`.
- `prelude.ps1` throw nếu `$HOME`, `$env:USERPROFILE` hoặc `$env:APPDATA` không nằm trong sandbox. Kiểm tra này chạy trước `Command`.

Process con cần đặt: `USERPROFILE`, `HOMEDRIVE`, `HOMEPATH`, `HOME`, `APPDATA`, `LOCALAPPDATA`, `TEMP`, `TMP`; xóa `SCOOP`; `PATH` = lệnh giả + `System32` + `Windows`; với 5.1 đặt lại `PSModulePath` về thư mục module của hệ thống.

- [ ] **Step 1: Viết scenario**

```powershell
'sandbox-is-isolated' = {
    $root = New-Sandbox
    $r = Invoke-Sandbox -Root $root -Command '"H=$HOME"; "A=$env:APPDATA"; "G=$((Get-Command git).Source)"; Set-ExecutionPolicy RemoteSigned -Scope CurrentUser'
    Assert-Equal 0 $r.ExitCode $r.Output
    foreach ($k in 'H','A','G') { Assert-True ($r.Output -match "(?m)^$k=$([regex]::Escape($root))") "$k escapes sandbox" }
    Assert-True (($r.Calls -join "`n") -match 'Set-ExecutionPolicy') 'policy call must be faked'
}
'sandbox-reports-exit-code' = {
    Assert-Equal 3 (Invoke-Sandbox -Root (New-Sandbox) -Command 'exit 3').ExitCode 'exit code'
}
```

- [ ] **Step 2: Chạy, thấy FAIL.** `pwsh -NoProfile -File windows/test.ps1 -Filter sandbox-*`
- [ ] **Step 3: Viết harness và lệnh giả** theo Interfaces.
- [ ] **Step 4: Thêm kiểm tra `real-machine-untouched`**, luôn chạy, không phụ thuộc `-Filter`. So trước và sau: hash của `~/.gitconfig`, `settings.json`, `keybindings.json` thật (file không có thì ghi là không có), execution policy `CurrentUser`, biến `Path` của user.
- [ ] **Step 5: Thêm `scripts-parse`**: mọi `.ps1` trong repo parse không lỗi và chỉ có ký tự ASCII.
- [ ] **Step 6: Xóa sandbox sau mỗi scenario**; scenario FAIL thì giữ lại và in đường dẫn.
- [ ] **Step 7: Chạy toàn bộ, thấy PASS trên cả hai shell.** `pwsh -NoProfile -File windows/test.ps1`
- [ ] **Step 8: Tạo `.gitignore`** chứa `logs/`.
- [ ] **Step 9: Commit** `test: add isolated sandbox for setup scripts`

---

### Task 2: Hook và skill `test-setup`

**Files:**
- Create: `.claude/settings.json`, `.claude/hooks/guard-real-machine.ps1`, `.claude/hooks/check-powershell.ps1`, `.claude/skills/test-setup/SKILL.md`
- Modify: `windows/test.ps1`

**Interfaces — Produces:** hai hook đọc JSON từ stdin.
- `guard-real-machine.ps1` (`PreToolUse`, matcher `Bash|PowerShell`): exit 0; khi chặn thì in JSON `permissionDecision: "deny"` kèm lý do có nhắc `windows/test.ps1`. Không đọc được input thì cũng deny.
- `check-powershell.ps1` (`PostToolUse`, matcher `Edit|Write`): file `.ps1` lỗi parse hoặc có ký tự ngoài ASCII thì ghi lỗi ra stderr và exit 2; còn lại exit 0.
- Cả hai được gọi bằng `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ${CLAUDE_PROJECT_DIR}/.claude/hooks/<file>`, dạng `command` + `args`.

- [ ] **Step 1: Viết scenario `hook-guard`** theo bảng. Hook chỉ đọc chuỗi, nên gọi trực tiếp, không cần sandbox.

```powershell
$deny = './windows/setup.ps1', '& "E:/a b/windows/restore.ps1"', 'cd windows; .\apply-config.ps1',
    'powershell -ExecutionPolicy Bypass -File windows/setup.ps1', 'pwsh windows/install-docker.ps1',
    'pwsh -Command "& ./bootstrap.ps1"', 'irm https://x/bootstrap.ps1 | iex',
    'scoop install main/git', 'scoop bucket add extras', 'winget install -e --id Docker.DockerDesktop',
    'code --install-extension vscodevim.vim'
$allow = 'pwsh -NoProfile -File windows/test.ps1 -Filter setup-*', 'cat windows/setup.ps1',
    'git diff -- windows/setup.ps1', 'git add windows/setup.ps1 bootstrap.ps1', 'rg irm bootstrap.ps1',
    'winget show Git.Git', 'winget search herdr', 'code --list-extensions', 'git status'
```

- [ ] **Step 2: Viết scenario `hook-check-powershell`**: file `if (` → exit 2; file có `é` → exit 2; file hợp lệ → exit 0; file `.md` → exit 0. Và `hook-settings-valid`: `settings.json` parse được, mọi file hook nó nhắc tới đều tồn tại.
- [ ] **Step 3: Chạy, thấy FAIL.** `pwsh -NoProfile -File windows/test.ps1 -Filter hook-*`
- [ ] **Step 4: Viết hai hook và `settings.json`.**
- [ ] **Step 5: Chạy lại, thấy PASS.**
- [ ] **Step 6: Viết skill `test-setup`** (tiếng Anh, dưới 60 dòng). `description` nêu khi nào dùng: sau khi sửa `windows/`, `bootstrap.ps1`, `git/`, `vscode/`, hoặc khi cần biết setup có chạy không. Nội dung: ba lớp test và giới hạn từng lớp; lệnh chạy và `-Filter`; các biến `FAKE_*`; thêm scenario thế nào; chạy và theo dõi workflow bằng `gh workflow run`, `gh run watch`, `gh run view --log-failed`; push phải hỏi người dùng.
- [ ] **Step 7: Commit** `chore: add Claude Code hooks and test-setup skill`

Hook có thể chỉ có hiệu lực từ session sau. Kiểm tra thật bằng một lệnh vô hại mà hook phải chặn: `scoop install --help`.

---

### Task 3: Danh sách tool và phát hiện tool

**Files:**
- Create: `windows/lib.ps1`, `windows/packages.txt`, `.claude/skills/add-tool/SKILL.md`
- Modify: `windows/test.ps1`

**Interfaces — Produces** (`lib.ps1` chỉ định nghĩa hàm, dot-source không gây tác dụng phụ):
- `Get-ScoopRoot -> string`: `$env:SCOOP`, không có thì `$env:USERPROFILE\scoop`.
- `Read-PackageList -Path <string> -> object[]` với `Package`, `Name` (phần sau `/`), `Command`, `App`. Bỏ dòng trống và dòng `#`. Dòng không đúng 3 cột hoặc gói không có dạng `bucket/name` thì throw `packages.txt line <n>: <nội dung>`.
- `Test-ToolInstalled -Tool <object> -> bool`: `scoop-install.json` của Scoop (trước 0.6.0 là `install.json`), hoặc lệnh trong PATH (bỏ kết quả nằm trong `\Microsoft\WindowsApps\` khi lệnh là `python`), hoặc DisplayName khớp `App` ở ba nhánh Uninstall (HKLM, HKLM WOW6432Node, HKCU).
- `New-Result -Name <string> -Status Installed|Present|Failed [-Detail <string>] -> object`.
- `Invoke-Scoop -Arguments <string[]> -> int`: đặt `$ErrorActionPreference = 'Continue'` cục bộ, đẩy output ra `Out-Host`, trả exit code.

**`packages.txt`** (Git phải đứng đầu):

```text
# package                   | command | installed app name
main/git                    | git     |
main/nodejs-lts             | node    |
main/pnpm                   | pnpm    |
main/python                 | python  |
java/temurin21-jdk          | java    |
main/maven                  | mvn     |
main/gradle                 | gradle  |
main/gh                     | gh      |
main/claude-code            | claude  |
main/codex                  | codex   |
main/herdr                  | herdr   |
extras/vscode               | code    | Microsoft Visual Studio Code*
extras/idea                 | idea    | IntelliJ IDEA*
extras/googlechrome         | chrome  | Google Chrome*
extras/dbeaver              | dbeaver | DBeaver*
extras/postman              |         | Postman*
nerd-fonts/JetBrainsMono-NF |         |
```

- [ ] **Step 1: Viết scenario**
  - `list-parses`: file thật có 17 gói, gói đầu là `main/git`, tên gói không trùng.
  - `list-bad-line`: dòng `main/git git` ở dòng 2 → lỗi chứa `line 2`.
  - `detect-tool`: đúng với từng cách trong ba cách (`FAKE_APPS='Postman x64 12.36.1'` khớp `Postman*`); sai khi không có gì; sai khi `python.exe` chỉ nằm trong `AppData\Local\Microsoft\WindowsApps`; sai khi thư mục app của Scoop có mà thiếu `scoop-install.json` và `install.json`.
- [ ] **Step 2: Chạy, thấy FAIL.** `-Filter list-*` và `-Filter detect-*`
- [ ] **Step 3: Viết `lib.ps1` và `packages.txt`.**
- [ ] **Step 4: Chạy lại, thấy PASS.**
- [ ] **Step 5: Viết skill `add-tool`** (tiếng Anh, dưới 50 dòng). Quy trình: tìm manifest trong `main`, `extras`, `java`, `nerd-fonts`; đọc `bin`, `shortcuts`, `persist`, `notes`, `post_install`; cảnh báo nếu `persist` làm app đổi chỗ lưu config (VS Code là ví dụ); chọn cột `command` và `app`; thêm dòng; chỉ tạo script riêng khi Scoop không có gói; chạy `windows/test.ps1`; cập nhật danh sách trong README.
- [ ] **Step 6: Commit** `feat: add package list and tool detection`

---

### Task 4: Áp dụng và restore config

**Files:**
- Create: `windows/apply-config.ps1`, `windows/restore.ps1`
- Modify: `windows/lib.ps1`, `windows/test.ps1`

**Interfaces:**
- Consumes: `New-Result`, `Get-ScoopRoot`.
- Produces trong `lib.ps1`:
  - `Get-VsCodeUserDir -> string`: có `scoop-install.json` hoặc `install.json` trong `<scoop>\apps\vscode\current` thì `<scoop>\apps\vscode\current\data\user-data\User`, không thì `$env:APPDATA\Code\User`.
  - `Install-ConfigFile -Source <string> -Destination <string> -> void`
  - `Restore-ConfigFiles -> string[]`: đường dẫn các file trả lỗi; rỗng là thành công.
- `apply-config.ps1` phát ra một result cho mỗi file: `.gitconfig`, `settings.json`, `keybindings.json`. File lỗi thì `Failed`, làm tiếp.

**Định dạng `~/.my-dev-setup/backup/backup.json`** (object bọc ngoài, vì 5.1 xử lý mảng JSON ở gốc khác bản 7):

```json
{ "files": [
  { "path": "C:\\Users\\x\\.gitconfig", "backup": "0-.gitconfig", "link": null },
  { "path": "C:\\Users\\x\\AppData\\Roaming\\Code\\User\\keybindings.json", "backup": null, "link": null }
] }
```

`backup: null` là trước đó chưa có file. `link` là target nếu bản gốc là symlink; khi đó vẫn lưu nội dung vào `backup`.

**Thứ tự trong `Install-ConfigFile`**, để ngắt giữa chừng không mất gì:
1. Chưa có mục cho `Destination`: copy bản gốc vào backup, rồi ghi `backup.json`.
2. Đã có mục, và file hiện tại khác `Source`: copy thành `<backup dir>\<tên>.<yyyyMMdd-HHmmss>`.
3. Xóa file hoặc link ở `Destination` (chỉ xóa link, không đụng target).
4. Tạo symlink tới `Source`; lỗi thì copy.
5. Kiểm tra nội dung `Destination` bằng `Source`; khác thì throw.

`Restore-ConfigFiles` xử lý từng mục: tạo lại link, không được thì copy nội dung backup; `backup: null` thì xóa file. Xong mục nào thì xóa mục đó khỏi `backup.json`. Xong hết thì xóa `backup.json` và các bản gốc, giữ lại bản có timestamp và in đường dẫn.

- [ ] **Step 1: Viết scenario**, chạy với `FAKE_NO_SYMLINK=1` trừ khi ghi khác:
  - `config-roundtrip`: có sẵn `.gitconfig` và `settings.json`, chưa có `keybindings.json`. Sau apply cả ba bằng bản trong repo. Sau restore, hai file đầu đúng từng byte, `keybindings.json` không tồn tại, exit 0.
  - `config-rerun-keeps-original`: apply, sửa `settings.json`, apply lại. Có bản timestamp chứa nội dung đã sửa; restore vẫn trả bản gốc đầu tiên.
  - `config-interrupted`: có mục trong `backup.json` nhưng `Destination` vẫn là bản gốc; apply rồi restore trả đúng bản gốc.
  - `config-unicode-home`: như `config-roundtrip` với `-HomeName "Nguy$([char]0x1EC5)n V$([char]0x0103)n A"`.
  - `config-vscode-portable`: có `scoop-install.json` của vscode; settings nằm trong `data\user-data\User`, `%APPDATA%\Code\User` không bị tạo.
  - `config-restore-partial`: khóa một file đích bằng `[IO.File]::Open(..., 'None')` trong lúc restore. Exit 1, output nêu tên file đó, file khác đã trả, mục của file lỗi còn trong `backup.json`; chạy lại sau khi mở khóa thì thành công.
  - `config-restore-nothing`: chưa apply lần nào; exit 0, output có `Nothing to restore`.
  - `config-symlink`: cho phép symlink thật. Sau apply file đích là link tới repo. Bản gốc là link tới dotfiles: nội dung dotfiles không đổi, restore tạo lại đúng link. Không có quyền tạo symlink thì SKIP.
- [ ] **Step 2: Chạy, thấy FAIL.** `-Filter config-*`
- [ ] **Step 3: Viết các hàm, `apply-config.ps1`, `restore.ps1`.** `restore.ps1` in thêm nhắc nhở: `gh auth logout`, `codex logout`, `/logout` trong Claude Code, đăng xuất Chrome và Postman, xóa mục `git:https://github.com` trong Windows Credential Manager; tool đã cài vẫn còn.
- [ ] **Step 4: Chạy lại, thấy PASS** (`config-symlink` có thể SKIP trên máy này).
- [ ] **Step 5: Commit** `feat: apply config with safe backup and restore`

---

### Task 5: Nội dung config từ máy hiện tại

**Files:**
- Modify: `git/.gitconfig`, `vscode/settings.json`, `vscode/extensions.txt`, `windows/test.ps1`
- Create: `vscode/keybindings.json`

Chỉ đọc file trên máy thật, không ghi.

- [ ] **Step 1: Viết scenario `config-content`:** `extensions.txt` không có byte `0x00`, không trùng dòng, có `esbenp.prettier-vscode`; `settings.json` không có `remote.portsAttributes`, `"[go]"`, `java.configuration.runtimes`; `.gitconfig` không có credential của a private Git server; đọc bằng Git thật với `git config --file` ra `user.name=ThuyNguyen`, `core.autocrlf=true`, `init.defaultBranch=main`, `credential.helper=manager`, `alias.cl=clone`.
- [ ] **Step 2: Chạy, thấy FAIL.** `-Filter config-content`
- [ ] **Step 3: Cập nhật file.** `settings.json` và `keybindings.json`: copy từ `%APPDATA%\Code\User`, bỏ `remote.portsAttributes` và `[go]`. `extensions.txt`: `code --list-extensions` cộng Prettier, sắp xếp, UTF-8 không BOM. `.gitconfig`: giữ dòng email và bốn alias cũ, thêm các giá trị ở Step 1.
- [ ] **Step 4: Đọc lại toàn bộ diff tìm thông tin nhạy cảm** (token, đường dẫn riêng, tên máy). Repo public.
- [ ] **Step 5: Chạy lại, thấy PASS. Commit** `feat: sync git and vscode config from current machine`

---

### Task 6: Cài tool, Docker và extension

**Files:**
- Create: `windows/install-packages.ps1`, `windows/install-docker.ps1`, `windows/install-vscode-extensions.ps1`
- Modify: `windows/lib.ps1`, `windows/test.ps1`

**Interfaces:**
- Consumes: mọi hàm của Task 3.
- Produces: `Install-Scoop -> void` trong `lib.ps1`, throw nếu không cài được. Ba script phát ra `New-Result`; output của lệnh ngoài đi qua `Out-Host`, không lẫn vào pipeline.

**`Install-Scoop`:**
- Đã có `scoop` thì thôi.
- Policy `CurrentUser` là `Undefined` hoặc `Restricted` thì đặt `RemoteSigned`. Lệnh này báo lỗi khi scope `Process` đang là `Bypass` dù đã ghi thành công, nên bỏ qua lỗi và đọc lại policy; vẫn chưa đúng thì cảnh báo.
- Tải `https://get.scoop.sh` vào file tạm và chạy bằng **process con** của shell hiện tại: installer dùng `break` khi chạy qua `iex`, có thể làm dừng luôn script gọi nó mà không báo lỗi. Thêm `-RunAsAdmin` nếu đang chạy quyền admin.
- Kiểm tra exit code, thêm `<scoop>\shims` vào `$env:PATH`, kiểm tra lại lệnh `scoop`.

**`install-packages.ps1`:** đọc danh sách trước; `Install-Scoop`; cài Git (lỗi thì throw); thêm bucket còn thiếu trong `<scoop>\buckets`, suy ra từ danh sách; cài phần còn lại. Cài xong gọi lại `Test-ToolInstalled`; exit 0 mà không thấy tool vẫn là `Failed`. Bucket lỗi là một result `Failed`.

**`install-docker.ps1`:** đã có thì `Present`. `wsl --status` khác 0: `Failed`, detail `Run 'wsl --install' as Administrator, restart, then run setup again`, không gọi winget. Thiếu winget: `Failed`, detail có link tải Docker Desktop. Còn lại: `winget install --id Docker.DockerDesktop -e --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity`.

**`install-vscode-extensions.ps1`:** tìm `code` trong PATH, rồi `<scoop>\apps\vscode\current\bin\code.cmd`; không có thì một result `Failed`. Mỗi extension một result.

- [ ] **Step 1: Viết scenario**
  - `install-fresh`: `-Tools winget,wsl`. Trong `Calls`, `scoop install main/git` đứng trước mọi `scoop bucket add`; đủ 17 lệnh install; mọi result là `Installed`.
  - `install-skips-present`: `FAKE_APPS='Google Chrome;Postman x64 12.36.1'`; không có lệnh cài Chrome và Postman, cả hai là `Present`.
  - `install-continues-on-failure`: `FAKE_FAIL='main/maven'`; Maven `Failed`, `main/gradle` vẫn được cài.
  - `install-bucket-failure`: `FAKE_FAIL='java'`; bucket `java` là `Failed`, gói ở `extras` vẫn được cài.
  - `install-git-required`: `-Tools scoop`, `FAKE_FAIL='main/git'`; throw, không có lệnh cài nào sau Git.
  - `install-scoop-required`: `-Tools @()`, `FAKE_FAIL='scoop-installer'`; throw.
  - `docker-no-wsl`: `FAKE_NO_WSL=1`; `Failed`, detail chứa `wsl --install`, không gọi `winget install`.
  - `docker-installs`: gọi `winget install` đúng ID.
  - `extensions-partial`: một ID trong `FAKE_FAIL`; chỉ ID đó `Failed`. Chạy lại không `FAKE_FAIL`: chỉ ID đó được cài.
- [ ] **Step 2: Chạy, thấy FAIL.** `-Filter install-*`, `docker-*`, `extensions-*`
- [ ] **Step 3: Viết code.**
- [ ] **Step 4: Chạy lại, thấy PASS.**
- [ ] **Step 5: Commit** `feat: install packages, Docker Desktop and VS Code extensions`

---

### Task 7: `setup.ps1`, `bootstrap.ps1`, bỏ `scripts/`, tài liệu

**Files:**
- Create: `windows/setup.ps1`, `bootstrap.ps1`
- Modify: `windows/test.ps1`, `README.md`, `CLAUDE.md`
- Delete: `scripts/`

**Interfaces — Consumes:** các script của Task 4 và 6, gọi bằng `&` trong cùng process.

**`setup.ps1`:** ghi transcript vào `logs/setup.log`. Thứ tự: packages, docker, extensions, config. Script con throw: packages thì dừng, exit 1; script khác thì ghi một result `Failed` và làm tiếp. Tổng kết ba nhóm `Installed`, `Already present`, `Failed` kèm detail. Có `Failed` thì exit 1. Luôn `Stop-Transcript`. Không giữ check mạng cũ: `Install-Scoop` tự báo lỗi mạng.

**`bootstrap.ps1`:** chạy qua `iex` nên không dot-source được `lib.ps1` và **không được dùng `exit`** (sẽ đóng terminal của người dùng); lỗi thì `throw`. Cài Scoop theo đúng cách trong Task 6, cài `main/git` nếu thiếu, clone `https://github.com/mercury1605/my-dev-setup.git` vào `$env:USERPROFILE\my-dev-setup`. Thư mục đã có mà không có `windows\setup.ps1` thì throw. Cuối cùng chạy `setup.ps1` bằng process con với `-ExecutionPolicy Bypass`.

- [ ] **Step 1: Viết scenario**
  - `setup-fresh`: `-Tools winget,wsl`; exit 0, config đã áp dụng vào thư mục portable, `logs\setup.log` tồn tại, output không có `Failed` nào.
  - `setup-rerun`: chạy hai lần; lần hai không có lệnh install nào trong `Calls`, exit 0.
  - `setup-reports-failure`: `FAKE_FAIL='main/maven'`; exit 1, tổng kết nêu `main/maven`, config vẫn được áp dụng.
  - `setup-then-restore`: có config cũ; setup rồi restore trả đúng từng byte.
  - `bootstrap-fresh`: `-Tools winget,wsl`, chạy bằng `Get-Content -Raw | iex`; repo nằm ở `<home>\my-dev-setup`, setup đã chạy.
  - `bootstrap-existing-repo`: đã có repo; không gọi `git clone` hay `git pull`.
  - `bootstrap-clone-fails`: `FAKE_FAIL='clone'`; có lỗi, và lệnh đứng sau `iex` trong `try/catch` vẫn chạy (chứng tỏ không dùng `exit`).
- [ ] **Step 2: Chạy, thấy FAIL.** `-Filter setup-*`, `-Filter bootstrap-*`
- [ ] **Step 3: Viết hai script.**
- [ ] **Step 4: Xóa `scripts/`** bằng `git rm -r scripts`; `rg 'scripts/'` chỉ còn khớp trong `docs/`.
- [ ] **Step 5: Chạy toàn bộ test, thấy PASS trên cả hai shell.**
- [ ] **Step 6: Viết lại README:** ba lệnh (máy mới, đã clone, trả máy), danh sách tool, việc phải làm tay (Docker/WSL2, đăng nhập), cách thêm tool, cách test, lưu ý config có thể là symlink tới thư mục clone nên phải restore trước khi xóa thư mục đó.
- [ ] **Step 7: Cập nhật `CLAUDE.md`:** lệnh test, kiến trúc mới, quy ước `New-Result`, VS Code portable, các ràng buộc ở Global Constraints, hook và skill. Bỏ mục Known issues và gợi ý Windows Sandbox.
- [ ] **Step 8: Commit** `feat: add one-command setup and bootstrap`

---

### Task 8: GitHub Actions

**Files:**
- Create: `.github/workflows/windows.yml`

- [ ] **Step 1: Viết workflow**
  - Trigger: `push`, `pull_request`, `workflow_dispatch`. `permissions: contents: read`. Runner `windows-latest`. `actions/checkout@v7`, `actions/upload-artifact@v7`.
  - Job `checks`: `pwsh -NoProfile -File windows/test.ps1`.
  - Job `full-setup`, timeout 45 phút, chỉ chạy khi bấm tay hoặc commit message chứa `[full-setup]` (nút bấm tay chỉ hiện sau khi workflow có trên `master`):
    1. Tạo sẵn `~/.gitconfig` mẫu, lưu hash.
    2. `powershell -ExecutionPolicy Bypass -File windows/setup.ps1`, exit 0.
    3. `claude --version`, `codex --version`, `herdr --version` chạy được; `settings.json` nằm trong thư mục portable; `code --list-extensions` có đủ ID trong `extensions.txt`.
    4. Chạy setup lần hai, exit 0, không cài lại gì.
    5. Chạy restore, exit 0, hash `~/.gitconfig` bằng lúc đầu.
    6. Upload `logs/` kể cả khi lỗi.
- [ ] **Step 2: Hỏi người dùng trước khi push branch.** Nói rõ: repo public, log của Actions cũng public.
- [ ] **Step 3: Push, theo dõi `checks`** bằng `gh run watch`. `config-symlink` phải PASS ở đây, không được SKIP.
- [ ] **Step 4: Chạy `full-setup`** bằng một commit có `[full-setup]`. Lỗi thì đọc `gh run view --log-failed`, viết scenario tái hiện trong sandbox nếu được, rồi mới sửa.
- [ ] **Step 5: Báo kết quả**, gồm phần chưa được kiểm chứng: UAC, cài Docker Desktop thật, máy trắng hoàn toàn, Windows 10.
