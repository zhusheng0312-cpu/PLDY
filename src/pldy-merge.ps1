<#
  pldy-merge.ps1  —  PLDY 批量打印插件 · PDF 合并器
  ------------------------------------------------------------------
  零安装：只用 Windows 自带 PowerShell + .NET Framework，不依赖
  Ghostscript / pdftk / qpdf / Python / Adobe。

  用法：
    powershell -NoProfile -ExecutionPolicy Bypass -File pldy-merge.ps1 `
               -List "jobs.txt" -Out "D:\out\合并.pdf"

    jobs.txt：UTF-8，每行一个 PDF 的绝对路径，按想要的页序排列。

  若本机装了 Ghostscript / pdftk / qpdf，会优先用它们（更快），
  都找不到时用内嵌的 C# 合并引擎。
#>

[CmdletBinding()]
param(
    [string]$Out,
    [string]$List,
    [string[]]$In,
    [switch]$Force,
    [switch]$Profiles
)

$ErrorActionPreference = 'Stop'

function Write-Info($m) { Write-Host "[PLDY] $m" }

# 读文本：先按 UTF-8 严格解，失败则按系统 ANSI(936) 解
function Read-TextAuto([string]$p) {
    $bytes = [System.IO.File]::ReadAllBytes($p)
    $strict = New-Object System.Text.UTF8Encoding($false, $true)
    try { return $strict.GetString($bytes) } catch { return [System.Text.Encoding]::GetEncoding(936).GetString($bytes) }
}
# ---------------- 收集输入 ----------------
$files = New-Object System.Collections.Generic.List[string]

if ($List) {
    if (-not (Test-Path -LiteralPath $List)) { throw "清单文件不存在: $List" }
    $text = Read-TextAuto $List
    foreach ($line in ($text -split "`r?`n")) {
        $t = $line.Trim().Trim('"')
        if ($t.Length -eq 0) { continue }
        if ($t.StartsWith('OUT=')) {
            # 输出路径走清单里，避开命令行传中文的编码问题
            if (-not $Out) { $Out = $t.Substring(4).Trim().Trim('"') }
            continue
        }
        $files.Add($t)
    }
}
if ($In) { foreach ($f in $In) { if ($f -and $f.Trim().Length -gt 0) { $files.Add($f.Trim().Trim('"')) } } }

if ($files.Count -eq 0) { throw "没有输入 PDF。" }
if (-not $Out -or $Out.Trim().Length -eq 0) { throw "没有指定输出 PDF（-Out 或清单首行 OUT=）。" }

$missing = @()
foreach ($f in $files) { if (-not (Test-Path -LiteralPath $f)) { $missing += $f } }
if ($missing.Count -gt 0) { throw ("以下 PDF 不存在:`n" + ($missing -join "`n")) }

$outFull = [System.IO.Path]::GetFullPath($Out)
$outDir  = [System.IO.Path]::GetDirectoryName($outFull)
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

if ($files.Count -eq 1) {
    Copy-Item -LiteralPath $files[0] -Destination $outFull -Force
    Write-Info "只有 1 页，直接复制 -> $outFull"
    exit 0
}

# ---------------- 外部工具优先 ----------------
function Find-Tool([string]$name, [string[]]$extra) {
    $c = Get-Command $name -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in $extra) { if ($p -and (Test-Path -LiteralPath $p)) { return $p } }
    return $null
}

if (-not $Force) {
    $gs = Find-Tool 'gswin64c' @(
        "$env:ProgramFiles\gs\gs10.05.1\bin\gswin64c.exe",
        "$env:ProgramFiles\gs\gs10.04.0\bin\gswin64c.exe",
        "$env:ProgramFiles\gs\gs10.03.1\bin\gswin64c.exe",
        "$env:ProgramFiles\gs\gs10.02.1\bin\gswin64c.exe",
        "$env:ProgramFiles\gs\gs10.01.2\bin\gswin64c.exe",
        "$env:ProgramFiles\gs\gs9.56.1\bin\gswin64c.exe",
        "$env:ProgramFiles\gs\gs9.55.0\bin\gswin64c.exe",
        "${env:ProgramFiles(x86)}\gs\gs9.56.1\bin\gswin64c.exe"
    )
    if ($gs) {
        Write-Info "使用 Ghostscript 合并 ..."
        $args = @('-q','-dNOPAUSE','-dBATCH','-dSAFER','-sDEVICE=pdfwrite',
                  '-dCompatibilityLevel=1.7','-dPDFSETTINGS=/prepress',
                  "-sOutputFile=$outFull") + $files
        & $gs @args
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $outFull)) {
            Write-Info "完成 -> $outFull"
            exit 0
        }
        Write-Info "Ghostscript 失败，改用内置引擎。"
    }
}

# ---------------- 内置 C# 合并引擎 ----------------
$cs = @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;

namespace PldyPdf
{
    public class PdfRef
    {
        public int Num;
        public int Gen;
        public PdfRef(int n, int g) { Num = n; Gen = g; }
    }

    public class PdfName
    {
        public string Value;
        public PdfName(string v) { Value = v; }
    }

    public class CompEntry
    {
        public int Stream;
        public int Index;
    }

    public class PdfDoc
    {
        public string Path;
        public byte[] Data;
        public Dictionary<int, int> Offsets = new Dictionary<int, int>();
        public Dictionary<int, CompEntry> Compressed = new Dictionary<int, CompEntry>();
        public Dictionary<int, Dictionary<string, object>> Decoded = new Dictionary<int, Dictionary<string, object>>();
        public Dictionary<int, byte[]> ObjStmContent = new Dictionary<int, byte[]>();
        public Dictionary<int, Dictionary<int, byte[]>> ObjStmObjects = new Dictionary<int, Dictionary<int, byte[]>>();
        public int RootNum = -1;
        public int Size;
        public string Version = "1.5";
    }

    public class Lexer
    {
        public byte[] B;
        public int P;

        public Lexer(byte[] b, int p) { B = b; P = p; }

        public bool Eof { get { return P >= B.Length; } }

        public void SkipWs()
        {
            while (P < B.Length)
            {
                byte c = B[P];
                if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C || c == 0x00) { P++; continue; }
                if (c == 0x25) { while (P < B.Length && B[P] != 0x0A && B[P] != 0x0D) P++; continue; }
                break;
            }
        }

        static bool IsDelim(byte c)
        {
            return c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C || c == 0x00
                || c == 0x2F || c == 0x28 || c == 0x29 || c == 0x3C || c == 0x3E
                || c == 0x5B || c == 0x5D || c == 0x7B || c == 0x7D || c == 0x25;
        }

        public string ReadWord()
        {
            SkipWs();
            int s = P;
            while (P < B.Length && !IsDelim(B[P])) P++;
            if (P == s && P < B.Length) P++;
            return Encoding.ASCII.GetString(B, s, Math.Max(0, P - s));
        }

        public object ParseValue(int depth)
        {
            if (depth > 60) return null;
            SkipWs();
            if (Eof) return null;
            byte c = B[P];

            if (c == 0x2F) // /
            {
                P++;
                int s = P;
                while (P < B.Length && !IsDelim(B[P])) P++;
                return new PdfName(Encoding.ASCII.GetString(B, s, P - s));
            }
            if (c == 0x28) return ReadLiteral();
            if (c == 0x3C) // <
            {
                if (P + 1 < B.Length && B[P + 1] == 0x3C) { P += 2; return ReadDict(depth); }
                return ReadHex();
            }
            if (c == 0x5B) // [
            {
                P++;
                List<object> arr = new List<object>();
                while (true)
                {
                    SkipWs();
                    if (Eof) break;
                    if (B[P] == 0x5D) { P++; break; }
                    arr.Add(ParseValue(depth + 1));
                }
                return arr;
            }
            if (c == 0x5D || c == 0x3E || c == 0x29 || c == 0x7B || c == 0x7D) { P++; return null; }

            string tok = ReadWord();
            if (tok.Length == 0) { if (P < B.Length) P++; return null; }
            if (tok == "true") return true;
            if (tok == "false") return false;
            if (tok == "null") return null;

            long n;
            if (long.TryParse(tok, NumberStyles.Integer, CultureInfo.InvariantCulture, out n))
            {
                int save = P;
                string w2 = ReadWord();
                long g;
                if (w2.Length > 0 && long.TryParse(w2, NumberStyles.Integer, CultureInfo.InvariantCulture, out g))
                {
                    string w3 = ReadWord();
                    if (w3 == "R") return new PdfRef((int)n, (int)g);
                }
                P = save;
                return (double)n;
            }
            double d;
            if (double.TryParse(tok, NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return d;
            return new PdfName(tok);
        }

        Dictionary<string, object> ReadDict(int depth)
        {
            Dictionary<string, object> dict = new Dictionary<string, object>();
            while (true)
            {
                SkipWs();
                if (Eof) break;
                if (B[P] == 0x3E)
                {
                    if (P + 1 < B.Length && B[P + 1] == 0x3E) { P += 2; break; }
                    P++; break;
                }
                object k = ParseValue(depth + 1);
                PdfName kn = k as PdfName;
                if (kn == null) continue;
                SkipWs();
                if (Eof) break;
                if (B[P] == 0x3E && P + 1 < B.Length && B[P + 1] == 0x3E) { P += 2; dict[kn.Value] = null; break; }
                object v = ParseValue(depth + 1);
                dict[kn.Value] = v;
            }
            return dict;
        }

        byte[] ReadLiteral()
        {
            P++; // (
            int nest = 1;
            MemoryStream ms = new MemoryStream();
            while (P < B.Length)
            {
                byte c = B[P++];
                if (c == 0x5C) // backslash
                {
                    if (P < B.Length) { ms.WriteByte(B[P]); P++; }
                    continue;
                }
                if (c == 0x28) nest++;
                if (c == 0x29) { nest--; if (nest == 0) break; }
                ms.WriteByte(c);
            }
            return ms.ToArray();
        }

        byte[] ReadHex()
        {
            P++; // <
            MemoryStream ms = new MemoryStream();
            int hi = -1;
            while (P < B.Length)
            {
                byte c = B[P++];
                if (c == 0x3E) break;
                int v = -1;
                if (c >= 0x30 && c <= 0x39) v = c - 0x30;
                else if (c >= 0x41 && c <= 0x46) v = c - 0x37;
                else if (c >= 0x61 && c <= 0x66) v = c - 0x57;
                else continue;
                if (hi < 0) hi = v;
                else { ms.WriteByte((byte)((hi << 4) | v)); hi = -1; }
            }
            if (hi >= 0) ms.WriteByte((byte)(hi << 4));
            return ms.ToArray();
        }
    }

    public class Merger
    {
        static readonly Regex RefRx = new Regex(@"(?<![0-9])(\d+)[\x00\r\n\t ]+(\d+)[\x00\r\n\t ]+R(?![A-Za-z0-9])", RegexOptions.Compiled);

        List<string> _log = new List<string>();
        public string[] Log { get { return _log.ToArray(); } }

        public void Merge(string[] inputs, string output)
        {
            List<PdfDoc> docs = new List<PdfDoc>();
            foreach (string f in inputs) docs.Add(Load(f));

            // 分配新对象号
            Dictionary<PdfDoc, Dictionary<int, int>> maps = new Dictionary<PdfDoc, Dictionary<int, int>>();
            int next = 1;
            foreach (PdfDoc d in docs)
            {
                Dictionary<int, int> m = new Dictionary<int, int>();
                List<int> nums = new List<int>(d.Offsets.Keys);
                foreach (int k in d.Compressed.Keys) nums.Add(k);
                nums.Sort();
                foreach (int n in nums) { if (n > 0 && !m.ContainsKey(n)) m[n] = next++; }
                maps[d] = m;
            }

            // 页面树根
            List<int> pageRoots = new List<int>();
            int totalPages = 0;
            foreach (PdfDoc d in docs)
            {
                int pr = FindPagesRoot(d);
                if (pr <= 0) { _log.Add("跳过（无法定位页面树）: " + d.Path); continue; }
                pageRoots.Add(pr);
                Dictionary<string, object> pdict = ResolveDict(d, pr);
                object cnt;
                if (pdict != null && pdict.TryGetValue("Count", out cnt) && cnt is double)
                    totalPages += (int)(double)cnt;
                else
                    totalPages += CountPages(d, pr, 0);
            }

            Encoding Bin = Encoding.GetEncoding(28591);
            int catalogNum, pagesNum;
            MemoryStream body = new MemoryStream();
            List<long> offs = new List<long>();
            offs.Add(0);
            byte[] fileHead = new byte[] { 0x25,0x50,0x44,0x46,0x2D,0x31,0x2E,0x37,0x0A,
                                           0x25,0xE2,0xE3,0xCF,0xD3,0x0A };
            long baseOff = fileHead.Length;

            Action<string> emit = delegate(string s)
            {
                byte[] bb = Encoding.ASCII.GetBytes(s);
                body.Write(bb, 0, bb.Length);
            };

            // 声明预留的两个编号
            catalogNum = next++;
            pagesNum = next++;

            // 逐 doc 输出对象
            foreach (PdfDoc d in docs)
            {
                Dictionary<int, int> m = maps[d];
                foreach (KeyValuePair<int, int> kv in SortedPairs(m))
                {
                    int oldNum = kv.Key;
                    int newNum = kv.Value;
                    byte[] raw = GetRawObjectBytes(d, oldNum);
                    if (raw == null) raw = Encoding.ASCII.GetBytes("null");

                    string txt = Bin.GetString(raw);

                    // 引用重编号
                    txt = RefRx.Replace(txt, delegate(Match mm)
                    {
                        int on = int.Parse(mm.Groups[1].Value, CultureInfo.InvariantCulture);
                        PdfDoc owner = d;
                        int nn;
                        if (owner != null && maps[owner].TryGetValue(on, out nn))
                            return nn.ToString(CultureInfo.InvariantCulture) + " 0 R";
                        return mm.Value;
                    });

                    string header = newNum.ToString(CultureInfo.InvariantCulture) + " 0 obj\n";
                    long off = baseOff + body.Position;
                    emit(header);
                    byte[] payload = Bin.GetBytes(txt);
                    body.Write(payload, 0, payload.Length);
                    emit("\nendobj\n");
                    while (offs.Count <= newNum) offs.Add(-1);
                    offs[newNum] = off;
                }
            }

            // 页面树根去掉 /Parent
            List<int> newRoots = new List<int>();
            foreach (PdfDoc d in docs)
            {
                Dictionary<int, int> m = maps[d];
                int pr = FindPagesRoot(d);
                if (pr > 0 && m.ContainsKey(pr)) newRoots.Add(m[pr]);
            }

            // catalog
            {
                long off = baseOff + body.Position;
                emit(catalogNum.ToString(CultureInfo.InvariantCulture) + " 0 obj\n<< /Type /Catalog /Pages " + pagesNum.ToString(CultureInfo.InvariantCulture) + " 0 R >>\nendobj\n");
                while (offs.Count <= catalogNum) offs.Add(-1);
                offs[catalogNum] = off;
            }
            // pages
            {
                StringBuilder kids = new StringBuilder();
                foreach (int k in newRoots) kids.Append(k.ToString(CultureInfo.InvariantCulture)).Append(" 0 R ");
                long off = baseOff + body.Position;
                emit(pagesNum.ToString(CultureInfo.InvariantCulture) + " 0 obj\n<< /Type /Pages /Count " + totalPages.ToString(CultureInfo.InvariantCulture) + " /Kids [ " + kids.ToString() + "] >>\nendobj\n");
                while (offs.Count <= pagesNum) offs.Add(-1);
                offs[pagesNum] = off;
            }

            int maxNum = next - 1;

            // 输出
            MemoryStream outMs = new MemoryStream();
            outMs.Write(fileHead, 0, fileHead.Length);
            body.Position = 0;
            body.CopyTo(outMs);

            long xrefPos = outMs.Position;
            StringBuilder xref = new StringBuilder();
            int size = maxNum + 1;
            xref.Append("xref\n0 ").Append(size.ToString(CultureInfo.InvariantCulture)).Append("\n");
            xref.Append("0000000000 65535 f \n");
            for (int i = 1; i < size; i++)
            {
                long o = (i < offs.Count) ? offs[i] : -1;
                if (o < 0) xref.Append("0000000000 00000 f \n");
                else xref.Append(o.ToString("D10", CultureInfo.InvariantCulture)).Append(" 00000 n \n");
            }
            xref.Append("trailer\n<< /Size ").Append(size.ToString(CultureInfo.InvariantCulture))
                .Append(" /Root ").Append(catalogNum.ToString(CultureInfo.InvariantCulture)).Append(" 0 R >>\n");
            xref.Append("startxref\n").Append(xrefPos.ToString(CultureInfo.InvariantCulture)).Append("\n%%EOF\n");

            byte[] xb = Encoding.ASCII.GetBytes(xref.ToString());
            outMs.Write(xb, 0, xb.Length);

            string tmp = output + ".pldytmp";
            File.WriteAllBytes(tmp, outMs.ToArray());
            if (File.Exists(output)) File.Delete(output);
            File.Move(tmp, output);

            _log.Add("合并 " + docs.Count + " 个文件 / " + totalPages + " 页 -> " + output);
        }

        IEnumerable<KeyValuePair<int,int>> SortedPairs(Dictionary<int,int> m)
        {
            List<KeyValuePair<int,int>> l = new List<KeyValuePair<int,int>>(m);
            l.Sort(delegate(KeyValuePair<int,int> a, KeyValuePair<int,int> b) { return a.Key.CompareTo(b.Key); });
            return l;
        }

        IEnumerable<KeyValuePair<int,int>> SortedPairsAll(Dictionary<PdfDoc, Dictionary<int,int>> maps)
        {
            List<KeyValuePair<int,int>> l = new List<KeyValuePair<int,int>>();
            foreach (Dictionary<int,int> m in maps.Values) l.AddRange(m);
            return l;
        }

        // ---------------- 载入 ----------------
        PdfDoc Load(string path)
        {
            PdfDoc d = new PdfDoc();
            d.Path = path;
            d.Data = File.ReadAllBytes(path);

            string head = Encoding.ASCII.GetString(d.Data, 0, Math.Min(1024, d.Data.Length));
            Match mv = Regex.Match(head, @"%PDF-(\d+\.\d+)");
            if (mv.Success) d.Version = mv.Groups[1].Value;

            int sx = LastIndexOf(d.Data, Encoding.ASCII.GetBytes("startxref"));
            if (sx < 0) throw new Exception("不是有效的 PDF（缺少 startxref）: " + path);
            Lexer lx = new Lexer(d.Data, sx + 9);
            string numTok = lx.ReadWord();
            int xrefOff = int.Parse(numTok, CultureInfo.InvariantCulture);

            ReadXrefChain(d, xrefOff, 0);
            if (d.RootNum <= 0) throw new Exception("PDF 缺少 /Root: " + path);
            return d;
        }

        void ReadXrefChain(PdfDoc d, int off, int depth)
        {
            if (off <= 0 || off >= d.Data.Length || depth > 32) return;
            Lexer lx = new Lexer(d.Data, off);
            lx.SkipWs();
            if (!lx.Eof && lx.B[off] == 0x78 && off + 4 <= d.Data.Length
                && Encoding.ASCII.GetString(d.Data, off, 4) == "xref")
            {
                ReadXrefTable(d, lx, depth);
            }
            else
            {
                ReadXrefStream(d, off, depth);
            }
        }

        void ReadXrefTable(PdfDoc d, Lexer lx, int depth)
        {
            lx.ReadWord(); // xref
            while (true)
            {
                lx.SkipWs();
                if (lx.Eof) return;
                if (Encoding.ASCII.GetString(d.Data, lx.P, Math.Min(7, d.Data.Length - lx.P)) == "trailer")
                {
                    lx.P += 7;
                    object t = lx.ParseValue(0);
                    Dictionary<string, object> tr = t as Dictionary<string, object>;
                    if (tr != null)
                    {
                        object r;
                        if (tr.TryGetValue("Root", out r) && r is PdfRef && d.RootNum <= 0) d.RootNum = ((PdfRef)r).Num;
                        object sz;
                        if (tr.TryGetValue("Size", out sz) && sz is double) d.Size = (int)(double)sz;
                        object pv;
                        if (tr.TryGetValue("Prev", out pv) && pv is double) ReadXrefChain(d, (int)(double)pv, depth + 1);
                    }
                    return;
                }
                string startTok = lx.ReadWord();
                string countTok = lx.ReadWord();
                int start, count;
                if (!int.TryParse(startTok, out start) || !int.TryParse(countTok, out count)) return;
                for (int i = 0; i < count; i++)
                {
                    lx.SkipWs();
                    string o = lx.ReadWord();
                    string g = lx.ReadWord();
                    string ty = lx.ReadWord();
                    int objNum = start + i;
                    int offset;
                    if (o.Length >= 10 && int.TryParse(o, out offset) && ty == "n")
                    {
                        if (!d.Offsets.ContainsKey(objNum)) d.Offsets[objNum] = offset;
                    }
                }
            }
        }

        void ReadXrefStream(PdfDoc d, int off, int depth)
        {
            Lexer lx = new Lexer(d.Data, off);
            lx.ReadWord(); // num
            lx.ReadWord(); // gen
            lx.ReadWord(); // obj
            object defObj = lx.ParseValue(0);
            Dictionary<string, object> dict = defObj as Dictionary<string, object>;
            if (dict == null) return;

            byte[] raw = GetStreamData(d, lx, dict);
            if (raw == null) return;

            object wObj;
            if (!dict.TryGetValue("W", out wObj)) return;
            List<object> W = wObj as List<object>;
            if (W == null || W.Count < 3) return;
            int[] w = new int[3];
            for (int i = 0; i < 3; i++) w[i] = (int)(double)W[i];

            object idxObj;
            List<object> Index = null;
            if (dict.TryGetValue("Index", out idxObj)) Index = idxObj as List<object>;

            int size = 0;
            object szObj;
            if (dict.TryGetValue("Size", out szObj) && szObj is double) size = (int)(double)szObj;

            List<int[]> ranges = new List<int[]>();
            if (Index != null)
            {
                for (int i = 0; i + 1 < Index.Count; i += 2)
                    ranges.Add(new int[] { (int)(double)Index[i], (int)(double)Index[i + 1] });
            }
            else ranges.Add(new int[] { 0, size });

            int entry = w[0] + w[1] + w[2];
            if (entry <= 0) return;
            int pos = 0;

            foreach (int[] rg in ranges)
            {
                for (int i = 0; i < rg[1]; i++)
                {
                    if (pos + entry > raw.Length) break;
                    long type = w[0] == 0 ? 1 : ReadBE(raw, pos, w[0]);
                    long f2 = ReadBE(raw, pos + w[0], w[1]);
                    long f3 = ReadBE(raw, pos + w[0] + w[1], w[2]);
                    pos += entry;

                    int objNum = rg[0] + i;
                    if (type == 1)
                    {
                        if (!d.Offsets.ContainsKey(objNum)) d.Offsets[objNum] = (int)f2;
                    }
                    else if (type == 2)
                    {
                        CompEntry ce = new CompEntry();
                        ce.Stream = (int)f2;
                        ce.Index = (int)f3;
                        if (!d.Compressed.ContainsKey(objNum)) d.Compressed[objNum] = ce;
                    }
                }
            }

            object rObj;
            if (dict.TryGetValue("Root", out rObj) && rObj is PdfRef && d.RootNum <= 0) d.RootNum = ((PdfRef)rObj).Num;
            object pObj;
            if (dict.TryGetValue("Prev", out pObj) && pObj is double) ReadXrefChain(d, (int)(double)pObj, depth + 1);

            if (size > d.Size) d.Size = size;
        }

        long ReadBE(byte[] b, int p, int n)
        {
            long v = 0;
            for (int i = 0; i < n; i++) { if (p + i >= b.Length) break; v = (v << 8) | b[p + i]; }
            return v;
        }

        // ---------------- 流解压 ----------------
        byte[] GetStreamData(PdfDoc d, Lexer lx, Dictionary<string, object> dict)
        {
            lx.SkipWs();
            if (Encoding.ASCII.GetString(d.Data, lx.P, Math.Min(6, d.Data.Length - lx.P)) != "stream") return null;
            int p = lx.P + 6;
            if (p < d.Data.Length && d.Data[p] == 0x0D) p++;
            if (p < d.Data.Length && d.Data[p] == 0x0A) p++;

            int len = ResolveLength(d, dict);
            int startData = p;
            int endData;
            if (len >= 0 && startData + len <= d.Data.Length) endData = startData + len;
            else
            {
                int es = IndexOf(d.Data, Encoding.ASCII.GetBytes("endstream"), startData);
                endData = es < 0 ? d.Data.Length : es;
            }

            byte[] body = new byte[endData - startData];
            Array.Copy(d.Data, startData, body, 0, body.Length);

            string filter = GetFilterName(dict);
            if (filter == "FlateDecode")
            {
                body = Inflate(body);
                body = Unpredict(dict, body);
            }
            return body;
        }

        int ResolveLength(PdfDoc d, Dictionary<string, object> dict)
        {
            object L;
            if (!dict.TryGetValue("Length", out L)) return -1;
            if (L is double) return (int)(double)L;
            if (L is PdfRef)
            {
                PdfRef r = (PdfRef)L;
                int off;
                if (d.Offsets.TryGetValue(r.Num, out off))
                {
                    Lexer lx = new Lexer(d.Data, off);
                    lx.ReadWord(); lx.ReadWord(); lx.ReadWord();
                    object v = lx.ParseValue(0);
                    if (v is double) return (int)(double)v;
                }
            }
            return -1;
        }

        string GetFilterName(Dictionary<string, object> dict)
        {
            object f;
            if (!dict.TryGetValue("Filter", out f)) return null;
            PdfName n = f as PdfName;
            if (n != null) return n.Value;
            List<object> a = f as List<object>;
            if (a != null && a.Count > 0)
            {
                PdfName n2 = a[0] as PdfName;
                if (n2 != null) return n2.Value;
            }
            return null;
        }

        byte[] Inflate(byte[] src)
        {
            if (src.Length == 0) return src;
            // 跳过 zlib 头
            int skip = 0;
            if (src.Length > 2 && (src[0] & 0x0F) == 8 && ((src[0] << 8) + src[1]) % 31 == 0) skip = 2;
            try
            {
                using (MemoryStream ms = new MemoryStream(src, skip, src.Length - skip))
                using (DeflateStream ds = new DeflateStream(ms, CompressionMode.Decompress))
                using (MemoryStream outMs = new MemoryStream())
                {
                    byte[] buf = new byte[32768];
                    int r;
                    while ((r = ds.Read(buf, 0, buf.Length)) > 0) outMs.Write(buf, 0, r);
                    return outMs.ToArray();
                }
            }
            catch
            {
                try
                {
                    using (MemoryStream ms = new MemoryStream(src))
                    using (DeflateStream ds = new DeflateStream(ms, CompressionMode.Decompress))
                    using (MemoryStream outMs = new MemoryStream())
                    {
                        byte[] buf = new byte[32768];
                        int r;
                        while ((r = ds.Read(buf, 0, buf.Length)) > 0) outMs.Write(buf, 0, r);
                        return outMs.ToArray();
                    }
                }
                catch { return src; }
            }
        }

        byte[] Unpredict(Dictionary<string, object> dict, byte[] data)
        {
            object dp;
            if (!dict.TryGetValue("DecodeParms", out dp) || dp == null) return data;
            Dictionary<string, object> parms = dp as Dictionary<string, object>;
            if (parms == null)
            {
                List<object> pl = dp as List<object>;
                if (pl != null && pl.Count > 0) parms = pl[0] as Dictionary<string, object>;
            }
            if (parms == null) return data;

            int predictor = 1, colors = 1, bpc = 8, columns = 1;
            object v;
            if (parms.TryGetValue("Predictor", out v) && v is double) predictor = (int)(double)v;
            if (parms.TryGetValue("Colors", out v) && v is double) colors = (int)(double)v;
            if (parms.TryGetValue("BitsPerComponent", out v) && v is double) bpc = (int)(double)v;
            if (parms.TryGetValue("Columns", out v) && v is double) columns = (int)(double)v;

            if (predictor < 10) return data;

            int bpp = Math.Max(1, (colors * bpc + 7) / 8);
            int rowLen = (columns * colors * bpc + 7) / 8;
            int rows = data.Length / (rowLen + 1);
            byte[] outB = new byte[rows * rowLen];
            byte[] prev = new byte[rowLen];
            int src = 0;
            for (int r = 0; r < rows; r++)
            {
                int ft = data[src++];
                int dst = r * rowLen;
                for (int i = 0; i < rowLen; i++)
                {
                    int raw = data[src + i];
                    int left = i >= bpp ? outB[dst + i - bpp] : 0;
                    int up = prev[i];
                    int ul = i >= bpp ? prev[i - bpp] : 0;
                    int val;
                    switch (ft)
                    {
                        case 0: val = raw; break;
                        case 1: val = raw + left; break;
                        case 2: val = raw + up; break;
                        case 3: val = raw + ((left + up) >> 1); break;
                        case 4: val = raw + Paeth(left, up, ul); break;
                        default: val = raw; break;
                    }
                    outB[dst + i] = (byte)(val & 0xFF);
                }
                Array.Copy(outB, dst, prev, 0, rowLen);
                src += rowLen;
            }
            return outB;
        }

        static int Paeth(int a, int b, int c)
        {
            int p = a + b - c;
            int pa = Math.Abs(p - a), pb = Math.Abs(p - b), pc = Math.Abs(p - c);
            if (pa <= pb && pa <= pc) return a;
            if (pb <= pc) return b;
            return c;
        }

        // ---------------- 对象读取 ----------------
        byte[] GetRawObjectBytes(PdfDoc d, int num)
        {
            int off;
            if (d.Offsets.TryGetValue(num, out off))
            {
                Lexer lx = new Lexer(d.Data, off);
                string a = lx.ReadWord();
                string b = lx.ReadWord();
                string c = lx.ReadWord();
                if (c != "obj") return null;
                int bodyStart = lx.P;
                lx.SkipWs();
                int valueStart = lx.P;
                object val = lx.ParseValue(0);
                int valueEnd = lx.P;

                // 若是流对象，把 stream 数据整块保留
                int after = lx.P;
                lx.SkipWs();
                bool hasStream = (after + 0 <= d.Data.Length) &&
                    (Encoding.ASCII.GetString(d.Data, lx.P, Math.Min(6, d.Data.Length - lx.P)) == "stream");

                if (hasStream && val is Dictionary<string, object>)
                {
                    Dictionary<string, object> dict = (Dictionary<string, object>)val;
                    int p = lx.P + 6;
                    if (p < d.Data.Length && d.Data[p] == 0x0D) p++;
                    if (p < d.Data.Length && d.Data[p] == 0x0A) p++;
                    int len = ResolveLength(d, dict);
                    int dataEnd;
                    if (len >= 0 && p + len <= d.Data.Length) dataEnd = p + len;
                    else
                    {
                        int es = IndexOf(d.Data, Encoding.ASCII.GetBytes("endstream"), p);
                        dataEnd = es < 0 ? d.Data.Length : es;
                    }
                    int endstreamPos = IndexOf(d.Data, Encoding.ASCII.GetBytes("endstream"), dataEnd);
                    int objEnd = endstreamPos < 0 ? d.Data.Length : endstreamPos + 9;

                    // 从 valueStart 到 objEnd
                    byte[] seg = new byte[objEnd - valueStart];
                    Array.Copy(d.Data, valueStart, seg, 0, seg.Length);
                    return seg;
                }
                else
                {
                    return Slice(d.Data, valueStart, valueEnd);
                }
            }

            CompEntry ce;
            if (d.Compressed.TryGetValue(num, out ce))
            {
                Dictionary<int, byte[]> objs = GetObjStmObjects(d, ce.Stream);
                if (objs != null && objs.ContainsKey(num)) return objs[num];
            }
            return null;
        }

        Dictionary<int, byte[]> GetObjStmObjects(PdfDoc d, int streamNum)
        {
            Dictionary<int, byte[]> cached;
            if (d.ObjStmObjects.TryGetValue(streamNum, out cached)) return cached;

            int off;
            if (!d.Offsets.TryGetValue(streamNum, out off)) return null;
            Lexer lx = new Lexer(d.Data, off);
            lx.ReadWord(); lx.ReadWord(); lx.ReadWord();
            object o = lx.ParseValue(0);
            Dictionary<string, object> dict = o as Dictionary<string, object>;
            if (dict == null) return null;

            byte[] content = GetStreamData(d, lx, dict);
            if (content == null) return null;

            int n = 0, first = 0;
            object v;
            if (dict.TryGetValue("N", out v) && v is double) n = (int)(double)v;
            if (dict.TryGetValue("First", out v) && v is double) first = (int)(double)v;

            // 头部：n 对 (objnum, offset)
            Lexer hl = new Lexer(content, 0);
            int[] nums = new int[n];
            int[] offs = new int[n];
            for (int i = 0; i < n; i++)
            {
                string s1 = hl.ReadWord();
                string s2 = hl.ReadWord();
                int a1, a2;
                if (!int.TryParse(s1, out a1) || !int.TryParse(s2, out a2)) { n = i; break; }
                nums[i] = a1; offs[i] = a2;
            }

            Dictionary<int, byte[]> map = new Dictionary<int, byte[]>();
            for (int i = 0; i < n; i++)
            {
                int s = first + offs[i];
                int e = (i + 1 < n) ? first + offs[i + 1] : content.Length;
                if (s < 0 || s > content.Length) continue;
                if (e > content.Length) e = content.Length;
                if (e < s) e = s;
                map[nums[i]] = Slice(content, s, e);
            }
            d.ObjStmObjects[streamNum] = map;
            return map;
        }

        int FindPagesRoot(PdfDoc d)
        {
            Dictionary<string, object> cat = ResolveDict(d, d.RootNum);
            if (cat == null) return -1;
            object p;
            if (cat.TryGetValue("Pages", out p) && p is PdfRef) return ((PdfRef)p).Num;
            return -1;
        }

        int CountPages(PdfDoc d, int num, int depth)
        {
            if (depth > 32) return 0;
            Dictionary<string, object> dd = ResolveDict(d, num);
            if (dd == null) return 0;
            object t;
            if (dd.TryGetValue("Type", out t) && t is PdfName && ((PdfName)t).Value == "Page") return 1;
            object kids;
            if (!dd.TryGetValue("Kids", out kids)) return 0;
            List<object> kl = kids as List<object>;
            if (kl == null) return 0;
            int c = 0;
            foreach (object k in kl)
            {
                PdfRef r = k as PdfRef;
                if (r != null) c += CountPages(d, r.Num, depth + 1);
            }
            return c;
        }

        Dictionary<string, object> ResolveDict(PdfDoc d, int num)
        {
            Dictionary<string, object> cached;
            if (d.Decoded.TryGetValue(num, out cached)) return cached;

            byte[] raw = GetRawObjectBytes(d, num);
            if (raw == null) return null;
            Lexer lx = new Lexer(raw, 0);
            object o = lx.ParseValue(0);
            Dictionary<string, object> dd = o as Dictionary<string, object>;
            d.Decoded[num] = dd;
            return dd;
        }

        // ---------------- 工具 ----------------
        static byte[] Slice(byte[] src, int start, int end)
        {
            if (start < 0) start = 0;
            if (end > src.Length) end = src.Length;
            if (end <= start) return new byte[0];
            byte[] r = new byte[end - start];
            Array.Copy(src, start, r, 0, r.Length);
            return r;
        }

        static int LastIndexOf(byte[] b, byte[] pat)
        {
            for (int i = b.Length - pat.Length; i >= 0; i--)
            {
                bool ok = true;
                for (int j = 0; j < pat.Length; j++) { if (b[i + j] != pat[j]) { ok = false; break; } }
                if (ok) return i;
            }
            return -1;
        }

        static int IndexOf(byte[] b, byte[] pat, int from)
        {
            for (int i = Math.Max(0, from); i <= b.Length - pat.Length; i++)
            {
                bool ok = true;
                for (int j = 0; j < pat.Length; j++) { if (b[i + j] != pat[j]) { ok = false; break; } }
                if (ok) return i;
            }
            return -1;
        }
    }
}
'@

# 编译（带缓存）
$dll = Join-Path $env:TEMP 'pldy_merge_v3.dll'
$needCompile = $true
if (Test-Path -LiteralPath $dll) {
    $age = (Get-Date) - (Get-Item -LiteralPath $dll).LastWriteTime
    if ($age.TotalHours -lt 240) { $needCompile = $false }
}

if ($needCompile) {
    Write-Info "首次运行，编译合并引擎 ..."
    $src = Join-Path $env:TEMP 'pldy_merge_v3.cs'
    [System.IO.File]::WriteAllText($src, $cs, (New-Object System.Text.UTF8Encoding($false)))
    Add-Type -Path $src -OutputAssembly $dll -OutputType Library -ReferencedAssemblies 'System.dll','mscorlib.dll' -ErrorAction Stop
}

Add-Type -Path $dll -ErrorAction Stop

Write-Info ("合并 " + $files.Count + " 个 PDF ...")
$merger = New-Object PldyPdf.Merger
try {
    $merger.Merge([string[]]$files.ToArray(), $outFull)
} catch {
    throw ("内置合并引擎出错: " + $_.Exception.Message)
}

if (-not (Test-Path -LiteralPath $outFull)) { throw "合并失败，未生成输出文件。" }

$sizeMb = [math]::Round((Get-Item -LiteralPath $outFull).Length / 1MB, 2)
Write-Info ("完成 -> " + $outFull + "  (" + $sizeMb + " MB)")
exit 0
