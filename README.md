# 文件桌 · FileDesktop

[简体中文](#简体中文) · [English](#english)

## 简体中文

文件桌是用 SwiftUI 和 AppKit 编写的 macOS 文件管理器。文件浏览、搜索和加解密都在本机完成，无需账号。

### 功能

- **浏览与搜索**。在列表或网格中浏览文件，通过路径补全直达目录，按名称或访达标签递归搜索文件和文件夹。隐藏项目有独立标记，搜索结果显示所在目录。
- **文件操作**。支持范围多选、复制粘贴、移动、重命名、标签、快速预览和移到废纸篓。可与访达互相复制粘贴，移动重名项目时可逐项选择替换或跳过。支持批量隐藏和取消隐藏，使用 macOS 隐藏属性，保留原文件名。
- **加密与解压**。给单个文件创建受密码保护的 `.filedesk` 副本，解锁后可预览、编辑并重新加密。压缩包可用 7-Zip 就地解压。
- **工作区与外观**。侧栏提供常用位置、收藏和最近使用。左右侧栏均可收起。设置支持简体中文、英文、浅色或深色外观，以及自定义强调色。

### 部署

运行需要 **macOS 14 或更高版本**。从源码构建需要 Git 和 **Swift 5.9 或更高版本**。如果还没有安装开发工具，请先运行 `xcode-select --install`。构建 1.0.20：

```bash
git clone --branch 1.0.20 --depth 1 https://github.com/ChenShayZeak/FileDesk.git
cd FileDesk
bash scripts/build-app.sh
open dist
```

在打开的访达窗口中，将 `FileDesktop.app` 拖入「应用程序」。从那里双击启动，或用聚焦搜索 `FileDesktop`。首次访问桌面、文稿、下载或外接磁盘时，macOS 可能会请求权限。

**更新已安装的客户端**。每次启动时，文件桌都会在后台检查 GitHub 上的正式版本标签。只有发现更高版本时才会弹窗。选择「安装更新」后，文件桌会下载对应源码、编译、校验并替换本机应用。选择「取消」可继续使用当前版本。也可随时通过「帮助 → 检查更新…」手动检查。从 1.0.10 发起更新时，主窗口底部会显示各阶段的进度。安装成功后，旧进程退出，新版本自动启动。从 1.0.9 或更早版本升级到 1.0.10 时，由旧版执行更新。如果安装成功后没有自动重启，请退出文件桌，再从「应用程序」打开。更新需要网络、Git、Swift 开发工具和应用所在目录的写入权限。

**开发与发布**。在仓库根目录运行 `swift test`。打包脚本会把当前提交上的正式标签（如 `1.0.20` 或 `v1.0.20`）写入应用版本。更新器会跳过预发布标签。[源码](Sources/FileDesk) · [测试](Tests/FileDeskTests) · [打包脚本](scripts/build-app.sh)

### 用法

| 操作 | 方法 |
| --- | --- |
| 前往目录 | 按 `⌘⇧G` 可看到最近前往的 5 个目录。用 ↑ / ↓ 将路径填入输入框，回车进入，或继续输入子目录名。输入文件的完整路径并按回车，会进入所在目录并选中该文件。直接输入也会显示匹配目录，Tab 接受补全。例如输入 `~/Dow` 并按 Tab 可补全为 `~/Downloads/`。支持相对路径、空格和 `..`。用 `⌘⇧O` 打开文件夹选择器，`⌘[` / `⌘]` 后退或前进。 |
| 搜索与排序 | 按 `⌘F` 后选择「当前文件夹」或「全局」。当前范围包含子目录，全局使用这台 Mac 的 Spotlight 索引。可单独选择标签，也可与关键词组合筛选。点「取消」返回原目录。在「显示」菜单选择按名称、修改时间、大小或种类排序。按 `⌘⇧.` 切换隐藏项目，默认显示。切换时只有受影响的项目做过渡，仍可见的文件保留选中状态。 |
| 隐藏与取消隐藏 | 选中一个或多个文件或文件夹，从右键菜单或底部「文件操作」菜单选择「隐藏项目」。开启「显示隐藏文件」时仍可看到带「隐藏」标记的项目。按 `⌘⇧.` 切换显示。要恢复，右键选择「取消隐藏」。以点号开头的名称（如 `.env`）自带隐藏效果，需手动改名才能去掉开头的点号。 |
| 新建文件 | 在文件区右键，选择「新建文件」和格式，输入名称并保存。支持 TXT、Markdown、RTF、CSV、JSON 和 HTML，自动补全扩展名，文件保存在当前浏览的目录。 |
| 选择与复制 | 在网格空白处按住鼠标拖动即可框选。点击窗口空白处清除选择。先点第一项，按住 Shift 点最后一项，选中整个范围。也可以按住 Shift，用 ↑ / ↓ 逐行扩大或缩小选区。按住 ⌘ 点击可逐项添加或取消。按 `⌘C` 复制，打开目标目录按 `⌘V` 粘贴，也可粘贴到访达。用 `⌥⌘C` 复制绝对路径，每项一行。 |
| 共享到其他 App | 选中一个或多个文件或文件夹，点击顶部共享按钮，或在右键菜单、底部「文件操作」中选择「共享…」。macOS 会列出支持当前所选项目的共享服务。共享 .filedesk 文件时传递的是加密副本。 |
| 拖到其他 App | 从列表或网格把文件或文件夹拖入支持文件拖放的 App。多选后，从任一已选项开始拖动即可一起传递。拖出加密文件时传递的是原始 `.filedesk` 文件。 |
| 移动与删除 | 选中一个或多个项目，拖到列表、网格或左侧栏中的目标文件夹即可移动，也可右键选择「移到…」。打开两个文件桌窗口时，拖到另一窗口的文件区空白处即可移入该窗口当前目录。目标已有同名项目时，核对来源和目标路径后选择「替换」或「跳过」，默认跳过。**替换文件夹会覆盖目标文件夹及其内容。** 单独选中项目后，再单击可重命名，快速双击可打开。按 `⌘⌫` 后，按回车确认移到废纸篓，Esc 取消。确认后按 `⌘Z` 可还原刚删除的一批项目。原位置已有同名项目时，原件保留在废纸篓。`⌘⇧N` 新建文件夹。 |
| 收藏与历史 | 点目录标题旁的星标切换收藏。按 `⌘⇧G` 可在「前往文件夹」中选择最近访问的路径。将鼠标移到「最近使用」的记录上，点右侧 × 即可移除记录并保留原文件。「最近使用」记录已打开的文件，随改名和删除同步。切回文件桌或按 `⌘R` 可同步访达中的变化。 |
| 预览、标签与终端 | 双击普通文件会用默认应用打开。右侧可查看属性或快速预览。右键文件或文件夹选择「编辑标签…」，即可添加或移除访达标签。点右上角的终端按钮，在当前目录打开终端。 |
| 关闭窗口与退出 | 点击红色关闭按钮可关闭主窗口。文件桌会继续运行，点击 Dock 中的文件桌图标可重新打开窗口。按 `⌘Q` 退出应用。 |
| 从访达打开 | 右键点击文件夹，选择「用文件桌打开」，也可在「服务」子菜单中找到它。在终端运行 `open -b local.filedesk.app .` 可打开当前目录。 |
| 在其他 App 中定位 | 打开「设置 → 将文件桌设置为默认」。外部打开文件夹或定位文件会新建文件桌窗口，普通文件会在所在目录中选中。按 `⌘N` 也可新建独立窗口。已运行的来源 App 可能需要重开。如果 Safari 下载列表的放大镜仍打开访达，按 `⌘Q` 退出 Safari，重新打开后再点放大镜。明确指定 Finder 的 App 仍会打开访达。关闭此开关可恢复原文件查看器。 |
| 语言与外观 | 按 `⌘,` 打开设置。语言可选跟随系统、简体中文或 English，重启应用后生效。外观可选跟随系统、白天或夜间模式。点击自定义颜色色块可打开系统色盘，主题色立即生效。使用 Xcode 26 或更新工具链构建时，macOS 26 及以上支持液态玻璃效果。 |

**创建压缩包**。选中一个或多个文件或文件夹，从右键菜单或底部「文件操作」选择「压缩为」，再选 ZIP、7z、TAR、TAR.GZ、TAR.BZ2 或 TAR.XZ。压缩包生成在当前浏览的目录中，遇到重名会自动加上数字。从搜索结果打包时，会保留相对路径。创建压缩包使用 macOS 自带工具。

**解压压缩包**。选中压缩包，按 `⌘⇧E` 或点右下角的解压图标。如果缺少 `7zz`，选择「安装并解压」即可下载并校验官方 7-Zip，安装到当前用户的应用支持目录。结果保存在压缩包旁的新文件夹，重名时自动追加数字。支持 ZIP、7z、RAR、TAR、GZip、BZip2、XZ、Zstandard 及常见组合格式（如 `.tar.gz`）。加密压缩包需使用可输入密码的解压工具。

**加密文件**。文件桌使用 AES-256-GCM 分块加密，通过 PBKDF2-HMAC-SHA256 从密码派生密钥。

1. 右键文件，选择「加密文件…」并设置密码。例如，`笔记.txt` 会生成 `笔记.txt.filedesk`。默认保留原件，也可在提示中将明文原件移到废纸篓。
2. 双击加密副本并输入密码。文件桌会创建临时解密副本，可在应用内编辑不超过 2 MiB 的 UTF-8 文本，或使用快速预览和默认应用。
3. 在外部应用编辑时，先在那里保存并关闭，再回到文件桌点「保存并关闭」。文件桌会将修改重新加密并清理临时副本。写回失败会保留副本供重试，强制退出也可能留下明文。
4. 右键选择「修改密码…」可用旧密码设置新密码。改名后仍使用原密码。即使在访达中去掉了 `.filedesk`，仍可在文件桌中双击解锁。保留原始扩展名（如 `.pdf`）有助于预览解密后的文件。

## English

FileDesktop is a macOS file manager built with SwiftUI and AppKit. Browsing, search, encryption, and decryption run locally. No account is required.

### Features

- **Browsing and search.** Browse in list or grid view, jump to folders with path completion, and search subfolders by name or Finder tag. Hidden items have a badge. Search results show their enclosing folder.
- **File operations.** Select ranges, copy and paste, move, rename, tag, preview, and move items to the Trash. Copy and paste between FileDesktop and Finder, or choose whether to replace each conflicting item when moving files. Hide or unhide multiple items using the macOS hidden flag while preserving filenames.
- **Encryption and extraction.** Create a password-protected `.filedesk` copy of a file, unlock it to preview or edit, then save changes back to the encrypted copy. Extract archives in place with 7-Zip.
- **Workspace and appearance.** The sidebar gives you common locations, favorites, and recently opened files. Both sidebars can be collapsed. Settings include English and Simplified Chinese, light and dark appearances, and a custom accent color.

### Deployment

FileDesktop runs on **macOS 14 or later**. Building from source requires Git and **Swift 5.9 or later**. If the developer tools are missing, run `xcode-select --install` first. To build version 1.0.20, run:

```bash
git clone --branch 1.0.20 --depth 1 https://github.com/ChenShayZeak/FileDesk.git
cd FileDesk
bash scripts/build-app.sh
open dist
```

Drag `FileDesktop.app` from the Finder window into Applications. Double-click it there or search for `FileDesktop` in Spotlight. macOS may ask for permission the first time you access Desktop, Documents, Downloads, or an external drive.

**Update an installed copy.** FileDesktop checks stable GitHub tags in the background on each launch and prompts you only when a newer version is available. Choose **Cancel** to stay on the current version or use **Help → Check for Updates…** to check manually. Once you confirm installation, it fetches that source, builds and verifies the app, and replaces the installed copy. When you start an update from 1.0.10, the main window shows progress along the bottom. After installation, the old process exits and the new version opens automatically. Upgrades to 1.0.10 from 1.0.9 or earlier use the older updater. If the app stays open after installation, quit it and reopen it from Applications. Updates require a network connection, Git, Swift developer tools, and write access to the installation directory.

**Development and releases.** Run `swift test` at the repository root. The build script sets the app version from a stable tag on the current commit, such as `1.0.20` or `v1.0.20`. The updater skips prerelease tags. [Source](Sources/FileDesk) · [Tests](Tests/FileDeskTests) · [Build script](scripts/build-app.sh)

### Usage

| Task | How |
| --- | --- |
| Go to a folder | Press `⌘⇧G` to see up to five recent folders. Use ↑ / ↓ to fill in a path, then press Return to open it or type a subfolder name. Enter a file path and press Return to select it in its enclosing folder. Typing also shows matching folders. Press Tab to accept a completion. For example, type `~/Dow` and press Tab to complete `~/Downloads/`. Relative paths, spaces, and `..` are supported. Use `⌘⇧O` for the folder chooser and `⌘[` / `⌘]` to go back or forward. |
| Search and sort | Press `⌘F` and choose **Current Folder** (including subfolders) or **This Mac** (using Spotlight). Filter by tag alone or combine a tag with a keyword. Choose **Cancel** to return to the original folder. Use **View** to sort by name, modification time, size, or kind. Press `⌘⇧.` to toggle hidden items, which are shown by default. Affected items animate, and files that remain visible stay selected. |
| Hide and unhide | Select one or more files or folders, then choose **Hide Items** from the context menu or the file actions menu at the bottom. With **Show Hidden Files** on, hidden items remain visible with a badge. Press `⌘⇧.` to toggle visibility. Right-click and choose **Unhide** to clear the hidden flag. Dotfiles such as `.env` stay hidden by name until you rename them to remove the leading dot. |
| Create a file | Right-click in the file pane, choose **New File** and a format, enter a name, and save. TXT, Markdown, RTF, CSV, JSON, and HTML are supported. The extension is added automatically and the file is created in the folder you are browsing. |
| Select and copy | In grid view, drag from empty space to select the items inside the rectangle. Click empty space in the window to clear the selection. Click the first item, then Shift-click the last to select the range. Hold Shift and press ↑ or ↓ to extend or shrink the selection by one row. Command-click toggles individual items. Press `⌘C`, open the destination, then press `⌘V`. You can also paste into Finder. Use `⌥⌘C` to copy absolute paths, one per line. |
| Share to another app | Select one or more files or folders, then click the toolbar share button or choose **Share…** from the context menu or **File Actions**. macOS lists sharing services that support the selection. Sharing a .filedesk file sends the encrypted file. |
| Drag to another app | Drag files or folders from the list or grid into an app that accepts file drops. To drag a group, start on any selected item. Dragging an encrypted file shares the original encrypted file. |
| Move and delete | Drag one or more selected items onto a folder in the list, grid, or sidebar, or right-click and choose **Move To…**. To move items between FileDesktop windows, drop them on empty space in the destination window’s file area. If a name already exists, check the source and destination paths, then choose **Replace** or **Skip**. Skip is the default. **Replacing a folder overwrites the destination folder and its contents.** Click a selected item again to rename it, or double-click to open it. Press `⌘⌫`, then Return to confirm or Esc to cancel. After confirming, press `⌘Z` to restore the batch. If an original path is occupied, its trashed item stays in the Trash. Press `⌘⇧N` to create a folder. |
| Favorites and history | Click the star beside a folder title to toggle it as a favorite. Press `⌘⇧G` to revisit recent paths in Go to Folder. Hover over a recent file and click × to remove its entry and keep the file. Recently opened files track renames and deletions. Switch back to FileDesktop or press `⌘R` to pick up changes from Finder. |
| Preview, tags, and Terminal | Double-click a file to open it in the default app. Use the right panel for properties or Quick Look. Right-click a file or folder and choose **Edit Tags…** to add or remove Finder tags. The terminal button at the top right opens Terminal in the current folder. |
| Close the window and quit | Click the red close button to close the main window. FileDesktop keeps running. Click its Dock icon to reopen the window, or press `⌘Q` to quit the app. |
| Open from Finder | Right-click a folder and choose **Open in FileDesktop**. It may appear in the **Services** submenu. From Terminal, run `open -b local.filedesk.app .` to open the working directory. |
| Reveal from another app | Enable **Settings → Set FileDesktop as Default**. External folder opens and file reveals open a new FileDesktop window. Ordinary files are selected in their enclosing folder. Press `⌘N` to open another window. Reopen the source app if needed. If the magnifying glass in Safari Downloads still opens Finder, quit Safari with `⌘Q`, reopen it, and click the magnifying glass again. Apps that target Finder explicitly still open Finder. Turn the setting off to restore the previous viewer. |
| Language and appearance | Press `⌘,` for Settings. Choose the system language, Simplified Chinese, or English, then reopen the app. Appearance can follow the system or use Light or Dark. Click the custom color swatch to open the system color picker. Accent changes apply immediately. Builds made with Xcode 26 or later use Liquid Glass on macOS 26 or later. |

**Create an archive.** Select one or more files or folders, then choose **Compress As** from the context menu or the file actions menu at the bottom. Choose ZIP, 7z, TAR, TAR.GZ, TAR.BZ2, or TAR.XZ. FileDesktop creates the archive in the folder you are browsing, adding a number if the name is taken. Archiving search results preserves their relative paths. All six formats use the built-in macOS archiver.

**Extract an archive.** Select it and press `⌘⇧E`, or click the extract button at the bottom right. If `7zz` is missing, choose **Install and Extract** to download and verify the official 7-Zip build and install it in your user Application Support directory. Files go into a new folder beside the archive, with a numeric suffix if the name is taken. Supported formats include ZIP, 7z, RAR, TAR, GZip, BZip2, XZ, Zstandard, and common combinations such as `.tar.gz`. Password-protected archives require an extractor that accepts passwords.

**Encrypt a file.** FileDesktop encrypts file contents in chunks with AES-256-GCM and derives the key from your password with PBKDF2-HMAC-SHA256.

1. Right-click a file, choose **Encrypt File…**, and enter a password. For example, `notes.txt` produces `notes.txt.filedesk`. The original is kept by default. You can choose to move the plaintext original to the Trash.
2. Double-click the encrypted copy and enter its password. FileDesktop creates a temporary decrypted copy. Edit UTF-8 text up to 2 MiB in the app, use Quick Look, or open it in its default app.
3. If you edit in another app, save and close the document there first, then choose **Save and Close** in FileDesktop. FileDesktop encrypts your changes and removes the temporary copy. If saving fails, it keeps the copy for a retry. A forced quit may also leave a plaintext copy behind.
4. Right-click and choose **Change Password…** to set a new password using the old one. Renamed files still use their original password. Even if Finder removed the `.filedesk` extension, you can unlock the file inside FileDesktop. Keeping the original extension (such as `.pdf`) helps Quick Look identify the decrypted file.
