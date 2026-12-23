# 安装器源码

两个 C# 单文件程序（.NET Framework 4 自带 `csc.exe` 即可编译，无需装 Visual Studio）。

| 文件 | 产出 | 说明 |
|------|------|------|
| `Installer.cs` | `PLDY一键安装.exe` | 只装 PLDY（给已有源泉的电脑） |
| `InstallerBundle.cs` | `PLDY合装_源泉+批量打印.exe` | 源泉 + PLDY 合装（给没有源泉的电脑） |

## 编译

```bat
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:exe /platform:anycpu ^
  /codepage:65001 /optimize+ ^
  /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll ^
  /out:PLDY合装_源泉+批量打印.exe InstallerBundle.cs
```

## 合装版的载荷（重要）

`InstallerBundle.cs` 自己不含源泉压缩包。合装版 exe 的末尾按下面格式追加了一份 zip：

```
[ exe 二进制 ][ zip 原始字节 ][ "PLDYZIP1"(8) ][ zipLen(8, int64 LE) ][ 保留 8 字节 ]
```

运行时 `ReadSelfPayload()` 读 `all.Length-24` 处的 `PLDYZIP1`，再读 `all.Length-16` 的
`zipLen`，从 `all.Length-24-zipLen` 拷贝出 zip，`ExtractZip()` 解到 `%LOCALAPPDATA%\YQArch`。
所以**编译出来的 exe 不能直接用**，必须再追加 zip 和那 24 字节尾。

## 安装器会碰的东西

- 注册表：`HKCU\Software\Autodesk\AutoCAD\<版本>\<产品>\Profiles\<配置>\General` 的 `ACAD` 值（追加路径，不删原有）
- 文件：每个 AutoCAD support 目录下的 `acaddoc.lsp`（追加段落，原文件备份 `.bak_pldy` / `.bak_yq`）
- 合装版还会新建 `%LOCALAPPDATA%\YQArch\` 并解压 670 个文件

## 开关

- `--probe` 只探测不写：打印检测到的支持目录、是否可写、载荷大小，然后退出
- `--payload-check` 只验证尾部载荷能读出、条目数、是否含 `yqarch.vlx`

## 已实测流程

见仓库根 `README.md` 的「已验证 / 未验证」一节。
