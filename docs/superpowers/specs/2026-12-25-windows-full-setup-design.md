# Thiết kế: full setup cho Windows

Trạng thái: đã duyệt 2026-12-25

## Mục đích

Sang máy mới hoặc mượn máy người khác, chạy một lệnh là có đủ tool và config đúng ý. Mượn xong, chạy một lệnh để trả lại config cũ của chủ máy.

**Trong phạm vi:** Windows 10/11, danh sách tool bên dưới, config Git và VS Code, restore config.

**Ngoài phạm vi:** code cho Linux/macOS, gỡ tool khi restore, tự đăng nhập tài khoản, config riêng của IntelliJ, Claude Code, Codex và herdr.

**Không được xảy ra:** mất config gốc của chủ máy; một tool lỗi làm dừng cả setup; báo thành công khi có tool cài hỏng.

## Hướng đã xét

| Hướng | Đánh đổi |
|---|---|
| Mỗi tool một script | Tùy biến riêng được, nhưng nhiều file gần giống nhau |
| **Một danh sách, một script cài (bạn chọn)** | Thêm tool là thêm một dòng; việc đặc biệt vẫn cần script riêng |
| `scoop import` | Ít code nhất, nhưng cài trùng tool chủ máy đã có |

Bạn cũng đã chọn: ghi đè config, có backup và `restore.ps1`.
Bạn đã xem và không phản đối: Scoop làm chính, winget chỉ cho Docker Desktop.

## Cấu trúc

```text
bootstrap.ps1             # lệnh dán vào máy mới
git/  vscode/             # config dùng chung, sau này Linux/macOS dùng lại
windows/                  # đổi tên từ scripts/
  setup.ps1               # chạy tất cả, in tổng kết
  packages.txt            # danh sách tool
  install-packages.ps1
  install-docker.ps1
  install-vscode-extensions.ps1
  apply-config.ps1
  restore.ps1
  lib.ps1                 # hàm dùng chung: phát hiện tool, backup
  test.ps1                # chạy setup trong hộp cách ly
.claude/                  # hook và skill cho Claude Code
.github/workflows/        # test trên máy ảo Windows
```

Các script `install-git`, `install-java`, `install-node`, `install-vscode`, `install-scoop`, `apply-git-config` và `apply-vscode-settings` được gộp vào các file trên rồi xóa.

## Cách chạy

```powershell
# Máy mới, chưa có Git
irm https://raw.githubusercontent.com/mercury1605/my-dev-setup/master/bootstrap.ps1 | iex

# Đã clone sẵn
powershell -ExecutionPolicy Bypass -File windows/setup.ps1

# Trả máy
powershell -ExecutionPolicy Bypass -File windows/restore.ps1
```

`bootstrap.ps1` cài Scoop và Git nếu thiếu, clone repo vào `~/my-dev-setup`, rồi gọi `setup.ps1`. Nếu thư mục đã có, dùng lại và không tự `git pull`.

## Danh sách tool

| Tool | Gói |
|---|---|
| Git | `main/git` |
| Node LTS (kèm npm), pnpm | `main/nodejs-lts`, `main/pnpm` |
| Python | `main/python` |
| JDK 21 | `java/temurin21-jdk` |
| Maven, Gradle | `main/maven`, `main/gradle` |
| GitHub CLI | `main/gh` |
| Claude Code, Codex, herdr | `main/claude-code`, `main/codex`, `main/herdr` |
| VS Code, IntelliJ IDEA | `extras/vscode`, `extras/idea` |
| Chrome, DBeaver, Postman | `extras/googlechrome`, `extras/dbeaver`, `extras/postman` |
| Font JetBrainsMono (settings VS Code đang dùng) | `nerd-fonts/JetBrainsMono-NF` |
| Docker Desktop | winget `Docker.DockerDesktop` |

Mỗi dòng trong `packages.txt` có gói, lệnh cần tìm và tên app trong registry (bỏ trống được):

```text
main/maven           | mvn    |
extras/googlechrome  | chrome | Google Chrome*
extras/postman       |        | Postman*
```

Tool được coi là đã có nếu Scoop đã cài gói đó, hoặc lệnh có trong PATH, hoặc tên app có trong danh sách phần mềm đã cài của Windows. Bỏ qua `python.exe` trong `WindowsApps`: đó có thể chỉ là lối tắt mở Microsoft Store.

## Xử lý lỗi

- Không cài được Scoop hoặc Git: dừng ngay, vì mọi bước sau đều cần.
- Tool, extension hoặc Docker lỗi: ghi lại, làm tiếp.
- Cuối cùng in ba nhóm: đã cài, đã có sẵn, lỗi. Có lỗi thì exit code 1. Chạy lại chỉ làm phần còn thiếu.
- Docker cần quyền admin và WSL2. Thiếu thì ghi lỗi kèm việc cần làm tay; script không tự bật WSL hay khởi động lại máy.

## Config và restore

- Ưu tiên symlink, không được thì copy, như hiện tại.
- Trước khi ghi đè lần đầu, bản gốc được lưu vào `~/.my-dev-setup/backup/`. `backup.json` ghi đường dẫn gốc, hoặc ghi rằng trước đó chưa có file. Bản gốc này không bao giờ bị ghi đè.
- Chạy lại setup mà file đang dùng đã bị sửa khác repo: lưu thêm một bản có timestamp trước khi ghi đè.
- `restore.ps1` trả từng file về chỗ cũ, xóa file mà trước đó chưa có, rồi xóa bản backup đã trả xong. Sau đó nhắc đăng xuất GitHub, Claude, Codex, Chrome, Postman và xóa Git credential.
- **VS Code cài qua Scoop chạy portable mode**, đọc settings trong `scoop/apps/vscode/current/data/user-data/User` chứ không phải `%APPDATA%\Code\User`. Script phải chọn đúng thư mục theo bản đang cài.

## Nội dung config

Lấy máy hiện tại làm chuẩn, với các ngoại lệ sau:

- **`settings.json`**: bỏ `remote.portsAttributes` (của riêng một project) và `[go]` (Go không có trong danh sách tool).
- **`keybindings.json`**: thêm vào repo.
- **`extensions.txt`**: theo máy, cộng thêm Prettier vì settings dùng nó làm formatter mặc định mà máy chưa cài. Đổi file sang UTF-8.
- **`.gitconfig`**: thêm `core.autocrlf`, `init.defaultBranch`, alias `cl` và `credential.helper=manager` (Git của Scoop không tự bật). Bỏ credential của a private Git server. Tên theo máy là `ThuyNguyen`; repo đang ghi `TNguyen`.

## Kiểm tra mà không ảnh hưởng máy thật

| Lớp | Chạy ở đâu | Kiểm tra được | Không kiểm tra được |
|---|---|---|---|
| 1. Cú pháp | Máy bạn, chỉ đọc file | Lỗi parse trên PowerShell 5.1 | Lỗi khi chạy |
| 2. Hộp cách ly | Máy bạn, thư mục tạm | Luồng setup, xử lý lỗi, backup, restore | Cài tool thật |
| 3. GitHub Actions | Máy ảo Windows dùng một lần | Cài thật, VS Code portable, restore | UAC, Docker Desktop, máy trắng hoàn toàn |

**Lớp 2, `windows/test.ps1`:** copy repo vào thư mục tạm, chạy trong tiến trình con với home và `APPDATA` giả. `PATH` chỉ có thư mục hệ thống Windows và các lệnh giả `scoop`, `winget`, `git`, `code`. Chạy trên cả PowerShell 5.1 và 7, so hash config thật trước và sau.

Đây là chuyển hướng, không phải máy ảo: script vẫn chạy bằng user thật và vẫn ghi được registry. Vì vậy lệnh đụng registry hoặc tải từ mạng, như `Set-ExecutionPolicy` và `irm`, cũng phải được thay bằng bản giả.

**Lớp 3, `.github/workflows/windows.yml`:** lớp 1 và 2 chạy mỗi lần push. Cài thật rồi restore thì bấm chạy tay.

**Không chọn:** Windows Sandbox và Hyper-V (Windows Home không có); VM Windows trong Docker (cần thêm khoảng 4 GB RAM và 32-64 GB đĩa, trong khi máy có 16 GB RAM và lúc kiểm tra chỉ còn trống 2,9 GB).

Đã thử lớp 2 với script hiện tại: config thật không đổi, và tìm thêm một bug. Khi chạy riêng `apply-*.ps1` mà không có quyền tạo symlink, script báo OK nhưng không tạo file nào, còn file gốc đã bị chuyển thành `.bak`. Script mới phải tự đặt `$ErrorActionPreference = "Stop"`.

## Công cụ cho Claude Code

Tất cả nằm trong `.claude/` và được commit cùng repo.

- **Hook chặn chạy nhầm** (`PreToolUse`, Bash và PowerShell): chặn Claude chạy setup, apply, restore, bootstrap hoặc lệnh cài gói của Scoop/winget trên máy thật; chỉ cho chạy qua `windows/test.ps1`. Hook so khớp câu lệnh nên tránh được nhầm lẫn, không phải lớp bảo mật tuyệt đối. Bạn tự chạy trong terminal thì không bị chặn.
- **Hook check cú pháp** (`PostToolUse`, Edit và Write): sửa file `.ps1` xong là parse ngay bằng PowerShell 5.1.
- **Skill `test-setup`**: chọn lớp kiểm tra, chạy, đọc kết quả, theo dõi GitHub Actions bằng `gh`.
- **Skill `add-tool`**: tìm gói, kiểm tra manifest (portable mode, tên lệnh, ghi chú), thêm vào `packages.txt`, chạy test.
- **Không thêm subagent**: repo nhỏ, `/code-review` đã đủ.
- **Không thêm MCP**: `gh` lo GitHub Actions, Context7 đã có sẵn trên máy bạn.

## Thứ tự làm

1. Hộp cách ly, hook, skill.
2. Viết lại setup, chạy test ở lớp 1 và 2 trong lúc làm.
3. Workflow GitHub Actions. Cần bạn đồng ý commit và push mới chạy được.

## Tài liệu

Cập nhật README và `CLAUDE.md` theo cấu trúc mới, gồm mục Known issues và chỗ gợi ý Windows Sandbox. Thêm `.gitignore` cho `logs/`.

## Để người làm tự quyết

Tên hàm, định dạng log, cách chia nhỏ commit.
