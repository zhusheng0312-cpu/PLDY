# PLDY — AutoCAD 批量打印，打完自动合并成一个 PDF

把源泉设计的「批量打印」接上「自动合并」：在源泉批量打印对话框里选好图框、点确定，
出来的直接是一个合并好的 PDF，不用再一张一张合。

---

## 下载（Release v4.2）

| # | 版本 | Release 里的文件（直接下载） | 仓库 `dist/` 里的同名文件 |
|---|------|------------------------------|---------------------------|
| ① | 合装版（源泉 + PLDY） | `PLDY-v4.2-bundle-yqarch-plus-pldy.exe` | `PLDY合装_源泉+批量打印.exe` |
| ② | 单装版（只装 PLDY） | `PLDY-v4.2-pldy-only.exe` | `PLDY一键安装.exe` |
| ③ | 手动包 | `PLDY-v4.2-manual-pack.zip` | `PLDY批量打印_分享版.zip` |

Release 页面：<https://github.com/zhusheng0312-cpu/PLDY/releases/tag/v4.2>

## 三个版本，按需下载

| # | 版本 | 文件（都在 `dist/`） | 大小 | 装给什么样的电脑 | 它做什么 |
|---|------|---------------------|------|-----------------|---------|
| ① | **合装版（源泉 + PLDY）** | `PLDY合装_源泉+批量打印.exe` | 18.5 MB | **没有装源泉**的电脑 | 双击一次：先装源泉设计，再装 PLDY，两个一起装好 |
| ② | **单装版（只装 PLDY）** | `PLDY一键安装.exe` | 1.2 MB | **已经有源泉**的电脑 | 只装 PLDY，不动你原来的源泉 |
| ③ | **手动包** | `PLDY批量打印_分享版.zip` | 55 KB | 不想用 exe，或想自己拷文件 | 5 个文件手动部署：`pldy.lsp`、`pldy_utf8.lsp`、`pldy-merge.ps1`、`修复PDF打开.cmd`、`使用说明.txt` |

**一句话选版：** 没装过源泉 → ① 合装版；已有源泉 → ② 单装版；exe 被拦或没权限 → ③ 手动包。

---

## 安装

### ① 合装版（推荐给朋友：没有源泉的电脑）

1. 关掉 AutoCAD
2. 双击 `PLDY合装_源泉+批量打印.exe`
3. 它自动做这几件事：
   - 把源泉解到 `%LOCALAPPDATA%\YQArch`（用户目录，**不需要管理员权限**）
   - 把 `%LOCALAPPDATA%\YQArch\sys` 和 `…\support\PLDY` 两个目录登记进这台电脑上**每一个** AutoCAD 配置文件的搜索路径
   - 在 `acaddoc.lsp` 里加两段启动：先源泉 `(load "yqstart.lsp")`，再 PLDY；原文件分别备份成 `.bak_yq` / `.bak_pldy`
   - 自检并打印结果
4. 重启 AutoCAD：顶部出现「源泉设计」菜单，命令行敲 `pldy` 出源泉批量打印对话框

> 安装前想先看一眼环境？在 PowerShell 里跑 `PLDY合装_源泉+批量打印.exe --probe`，只检测不写任何东西。
> 对方电脑从没打开过 AutoCAD → 程序会提示「先打开一次 AutoCAD，再运行本程序」，不会乱写。

### ② 单装版（用于已经有源泉的电脑）

1. 关掉 AutoCAD
2. 双击 `PLDY一键安装.exe`
3. 它把 PLDY 装进每个 AutoCAD 支持目录下的 `PLDY\` 文件夹，登记搜索路径，并在 `acaddoc.lsp` 里加 PLDY 自动加载（备份 `.bak_pldy`）
4. 重启 AutoCAD，敲 `pldy`

### ③ 手动包（不想跑 exe 就用这个）

1. 解压到任一文件夹，比如 `…\AppData\Roaming\Autodesk\AutoCAD 2022\R24.1\chs\support\PLDY`
2. 把这个文件夹加进 AutoCAD 的「支持文件搜索路径」
3. AutoCAD 里 `APPLOAD` 加载 `pldy.lsp`（中文系统用 GBK 版 `pldy.lsp`；切了 UTF-8 的机器用 `pldy_utf8.lsp`）
4. 想开机自动加载，在 `acaddoc.lsp` 里加：
   `(if (findfile "pldy.lsp") (load "pldy"))`

---

## 用法

| 命令 | 作用 |
|------|------|
| `pldy` | 打开源泉的「批量打印」对话框。选打印机 / 纸张 / 图框，点确定 → 打印完**自动把单页合并成一个 PDF**，单页自动清掉 |
| `pldyb` | 只打印，不合并（单页留着） |
| `pldym` | 把已经打好的单页 PDF 合并成一个 |
| `pldycln` | 清掉打印留下的单页文件 |
| `pldyui` | 自带批量打印面板（不依赖源泉） |

第一次 `pldy` 会问一次导出文件夹（选源泉对话框里「导出路径」那个文件夹即可），记住以后不再问。

**图框识别：** A0~A4 标准尺寸 + 图层 / 块名关键字；列表里 Ctrl 多选只打选中的，不选就是全部。
**打印白页修正：** 打印样式为「白图打印样式.ctb」且未指定打印样式时，自动改为按打印样式出图。

---

## 已验证 / 未验证

已验证（2026-12-08 在 AutoCAD 2022 上实测）：

- 合装版：670 个文件解到 `%LOCALAPPDATA%\YQArch`，`yqarch.vlx` 自检 OK
- 把注册表里原有的 `E:\源泉设计\…` 路径临时删掉、只留合装版装的那份，新开 AutoCAD → 「源泉设计」菜单出现、`pldy` 对话框能弹出
- 用完已把注册表和 `acaddoc.lsp` **原样恢复**，并删掉测试装的 `YQArch`

未验证（实话）：

- AutoCAD 2020 / 2024 / 2026 等其他版本：安装器会扫描这些版本的 support 目录，但只实测过 2022
- 从没打开过 AutoCAD 的电脑：安装器会提示先打开一次
- 朋友电脑上如果有杀软拦未签名 exe：选「更多信息 → 仍要运行」即可

---

## 仓库结构

```
dist/        三个可直接下载的版本（exe × 2 + zip × 1）
src/         插件源码：pldy.lsp（GBK）、pldy_utf8.lsp（UTF-8）、pldy-merge.ps1、修复PDF打开.cmd
installer/   安装器源码：Installer.cs（单装版）、InstallerBundle.cs（合装版，内嵌载荷）
使用说明.txt  给最终用户看的完整说明（GBK 编码）
```

---

## 卸载

1. 删掉 `…\support\PLDY\` 文件夹
2. `acaddoc.lsp` 里删掉「PLDY 批量打印合并 PDF」那一段（或直接还原 `.bak_pldy`）
3. 合装版还要删掉 `%LOCALAPPDATA%\YQArch\`，并删掉 `acaddoc.lsp` 里「源泉设计 —— 合装程序写入」那段（或还原 `.bak_yq`）
4. AutoCAD 支持路径里删掉 `…\PLDY` 和 `…\YQArch\sys` 这两条

---

## 说明

- 合装版里嵌了**源泉设计**（第三方插件）用于给朋友装；源泉的版权归源泉作者所有。
- 本仓库的 PLDY 部分（`pldy.lsp`、`pldy-merge.ps1`、安装器源码）是本项目自己的代码。
