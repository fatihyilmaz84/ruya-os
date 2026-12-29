# Looks lint (RUY-2359): the avatars of the catalogue and their files. image\rootfs\usr\share\ruyaos\looks\looks.toml
# names every picture; this holds, without a browser:
#   - the catalogue, the SVG sources (image\avatars\svg) and the PNGs agree, and nothing else lies beside them;
#   - every [[avatar]] has a name in English and Turkish, the licence CC-BY-SA-4.0 and its SVG as the source;
#   - an SVG holds only what Qt's SVG Tiny draws of what drawings.js uses, on a 200 x 200 square;
#   - a PNG is 512 x 512, 8-bit RGBA, not interlaced and small; outside the disc it is empty and at least a fifth
#     of the disc shows the profile's colour;
#   - contrast, computed from the PNG: the picture's outline (its solid pixels next to open disc) is at least 3:1
#     on each of the catalogue's colours in at least 95 % of its pixels;
#   - the licence's text, the credit line beside the pictures, LICENSE.md and the image's copy of that file.
# What a PNG looks like is not compared with its SVG: that needs a browser (image\avatars\make.js).
#
# Used by dev.ps1 (test, docs) and by the CI workflow. Windows PowerShell 5.1 and pwsh. Exit code 0 = clean.
#   .\scripts\lint-looks.ps1 [-Root <repository root>] [-SelfTest]
# -SelfTest also proves that each rule refuses a copy of the files with that mistake in it.
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [switch]$SelfTest
)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")

$looksDir = "image/rootfs/usr/share/ruyaos/looks"
$catalogue = "$looksDir/looks.toml"
$pngDir = "$looksDir/avatars"
$svgDir = "image/avatars/svg"
$notice = "$pngDir/LICENSE-Avatars.txt"
$licenceText = "LICENSES/CC-BY-SA-4.0.txt"
$licenceTable = "LICENSE.md"
$containerfile = "image/Containerfile"
$licence = "CC-BY-SA-4.0"
$credit = "Avatars by the RuyaOS project, ruyaos.org, CC BY-SA 4.0"
$side = 512
$maxPng = 64KB
$maxSvg = 8KB
$elements = @("svg", "g", "path", "circle", "ellipse")
$attributes = @("xmlns", "viewBox", "width", "height", "d", "fill", "fill-rule", "cx", "cy", "r", "rx", "ry", "transform",
    "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin")

# The pixels, in C#: 17 million of them are too many for a PowerShell loop. Encode is for the self-test's pictures.
$pictureSource = @'
using System;
using System.IO;
using System.IO.Compression;

public static class Picture {
    static int Big(byte[] b, int at) { return (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3]; }

    // {width, height, bit depth, colour type, interlace}, null when it is no PNG.
    public static int[] Header(byte[] png) {
        byte[] signature = { 137, 80, 78, 71, 13, 10, 26, 10 };
        if (png.Length < 33) return null;
        for (int i = 0; i < 8; i++) if (png[i] != signature[i]) return null;
        if (Big(png, 12) != 0x49484452) return null;
        return new int[] { Big(png, 16), Big(png, 20), png[24], png[25], png[28] };
    }

    // The RGBA bytes of an 8-bit RGBA PNG that is not interlaced.
    public static byte[] Pixels(byte[] png) {
        int[] head = Header(png);
        int width = head[0], height = head[1], stride = width * 4;
        MemoryStream data = new MemoryStream();
        int at = 8;
        while (at + 12 <= png.Length) {
            int length = Big(png, at);
            if (Big(png, at + 4) == 0x49444154) data.Write(png, at + 8, length);
            at += 12 + length;
        }
        data.Position = 2; // the zlib header
        byte[] rows = new byte[height * (stride + 1)];
        using (DeflateStream inflate = new DeflateStream(data, CompressionMode.Decompress)) {
            int have = 0;
            while (have < rows.Length) {
                int read = inflate.Read(rows, have, rows.Length - have);
                if (read == 0) throw new InvalidDataException("the picture's data ends early");
                have += read;
            }
        }
        byte[] pixels = new byte[height * stride];
        for (int y = 0; y < height; y++) {
            int filter = rows[y * (stride + 1)];
            for (int x = 0; x < stride; x++) {
                int here = y * stride + x;
                int a = x >= 4 ? pixels[here - 4] : 0;
                int b = y > 0 ? pixels[here - stride] : 0;
                int c = x >= 4 && y > 0 ? pixels[here - stride - 4] : 0;
                int add = 0;
                if (filter == 1) add = a;
                else if (filter == 2) add = b;
                else if (filter == 3) add = (a + b) / 2;
                else if (filter == 4) {
                    int p = a + b - c, pa = Math.Abs(p - a), pb = Math.Abs(p - b), pc = Math.Abs(p - c);
                    add = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
                } else if (filter != 0) throw new InvalidDataException("unknown row filter");
                pixels[here] = (byte)(rows[y * (stride + 1) + 1 + x] + add);
            }
        }
        return pixels;
    }

    static double Linear(int v) { double s = v / 255.0; return s <= 0.04045 ? s / 12.92 : Math.Pow((s + 0.055) / 1.055, 2.4); }
    static double Light(int r, int g, int b) { return 0.2126 * Linear(r) + 0.7152 * Linear(g) + 0.0722 * Linear(b); }

    // {painted pixels outside the disc, open share of the disc, outline pixels, then per colour (0xRRGGBB) the share
    // of the outline that is at least 3:1 on it}. The disc is the whole square's circle. The outline: solid pixels
    // within 4 of an open one; where a picture ends on the disc's edge there is no open disc to stand against.
    public static double[] Measure(byte[] pixels, int size, int[] colours) {
        double middle = size / 2.0;
        int[] dx = new int[16], dy = new int[16];
        for (int i = 0; i < 16; i++) { dx[i] = (int)Math.Round(4 * Math.Cos(i * Math.PI / 8)); dy[i] = (int)Math.Round(4 * Math.Sin(i * Math.PI / 8)); }
        double[] ground = new double[colours.Length];
        for (int i = 0; i < colours.Length; i++) ground[i] = Light(colours[i] >> 16, (colours[i] >> 8) & 255, colours[i] & 255);
        double[] result = new double[3 + colours.Length];
        int disc = 0, open = 0;
        for (int y = 0; y < size; y++) {
            for (int x = 0; x < size; x++) {
                int k = (y * size + x) * 4;
                double ox = x + 0.5 - middle, oy = y + 0.5 - middle, far = Math.Sqrt(ox * ox + oy * oy);
                if (far > middle + 2) { if (pixels[k + 3] > 20) result[0]++; continue; }
                if (far <= middle) { disc++; if (pixels[k + 3] < 26) open++; }
                if (far > middle - 6.4 || pixels[k + 3] < 250) continue;
                bool edge = false;
                for (int i = 0; i < 16 && !edge; i++) {
                    int u = x + dx[i], v = y + dy[i];
                    edge = u >= 0 && v >= 0 && u < size && v < size && pixels[(v * size + u) * 4 + 3] < 5;
                }
                if (!edge) continue;
                result[2]++;
                double light = Light(pixels[k], pixels[k + 1], pixels[k + 2]);
                for (int i = 0; i < ground.Length; i++)
                    if ((Math.Max(light, ground[i]) + 0.05) / (Math.Min(light, ground[i]) + 0.05) >= 3.0) result[3 + i]++;
            }
        }
        result[1] = disc == 0 ? 0 : (double)open / disc;
        for (int i = 0; i < ground.Length; i++) result[3 + i] = result[2] == 0 ? 0 : result[3 + i] / result[2];
        return result;
    }

    static void Chunk(Stream to, string kind, byte[] body) {
        byte[] all = new byte[4 + body.Length];
        for (int i = 0; i < 4; i++) all[i] = (byte)kind[i];
        body.CopyTo(all, 4);
        uint crc = 0xffffffff;
        foreach (byte b in all) {
            crc ^= b;
            for (int i = 0; i < 8; i++) crc = (crc & 1) != 0 ? 0xedb88320 ^ (crc >> 1) : crc >> 1;
        }
        Number(to, (uint)body.Length);
        to.Write(all, 0, all.Length);
        Number(to, ~crc);
    }
    static void Number(Stream to, uint n) { to.WriteByte((byte)(n >> 24)); to.WriteByte((byte)(n >> 16)); to.WriteByte((byte)(n >> 8)); to.WriteByte((byte)n); }

    // A square: clear, with a filled circle of the colour around the middle (radius as a share of the half side).
    public static byte[] Encode(int size, int rgb, double radius) {
        byte[] rows = new byte[size * (size * 4 + 1)];
        for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) {
            double ox = x + 0.5 - size / 2.0, oy = y + 0.5 - size / 2.0;
            if (Math.Sqrt(ox * ox + oy * oy) > radius * size / 2.0) continue;
            int k = y * (size * 4 + 1) + 1 + x * 4;
            rows[k] = (byte)(rgb >> 16); rows[k + 1] = (byte)(rgb >> 8); rows[k + 2] = (byte)rgb; rows[k + 3] = 255;
        }
        MemoryStream zlib = new MemoryStream();
        zlib.WriteByte(0x78); zlib.WriteByte(0x9c);
        using (DeflateStream deflate = new DeflateStream(zlib, CompressionMode.Compress, true)) deflate.Write(rows, 0, rows.Length);
        uint low = 1, high = 0;
        foreach (byte b in rows) { low = (low + b) % 65521; high = (high + low) % 65521; }
        Number(zlib, (high << 16) | low);
        MemoryStream png = new MemoryStream();
        png.Write(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 }, 0, 8);
        MemoryStream head = new MemoryStream();
        Number(head, (uint)size); Number(head, (uint)size);
        head.Write(new byte[] { 8, 6, 0, 0, 0 }, 0, 5);
        Chunk(png, "IHDR", head.ToArray());
        Chunk(png, "IDAT", zlib.ToArray());
        Chunk(png, "IEND", new byte[0]);
        return png.ToArray();
    }
}
'@
$picture = Get-CSharpType "Picture" $pictureSource

$findings = New-Object System.Collections.Generic.List[string]
function Fail([string]$msg) { $findings.Add($msg) }
function ReadText([string]$rel) {
    $path = Join-Path $Root $rel
    if (-not (Test-Path -LiteralPath $path)) { Fail "missing: $rel"; return "" }
    return [IO.File]::ReadAllText($path)
}

# The catalogue's tables, as far as it is written: [[color]] and [[avatar]] with key = "value" lines. ruya-looks
# reads it as TOML (its image test); anything else here is a finding, so the two cannot read it differently.
function Read-Catalogue([string]$text) {
    $tables = @{ color = @(); avatar = @() }
    $current = $null
    $number = 0
    foreach ($line in ($text -split "`r?`n")) {
        $number++
        if ($line -match '^\s*(#|$)') { continue }
        if ($line -cmatch '^\[\[(color|avatar)\]\]$') { $current = @{}; $tables[$Matches[1]] += $current; continue }
        if ($null -ne $current -and $line -cmatch '^([a-z_]+) = "([^"\\]*)"$' -and -not $current.ContainsKey($Matches[1])) { $current[$Matches[1]] = $Matches[2]; continue }
        Fail "${catalogue}:${number}: not a [[color]], an [[avatar]] or a key = `"value`" line of one (or the key twice)"
    }
    return $tables
}

function Test-Svg([string]$rel) {
    $path = Join-Path $Root $rel
    if ((Get-Item -LiteralPath $path).Length -gt $maxSvg) { Fail "${rel}: more than $maxSvg bytes"; return }
    $text = [IO.File]::ReadAllText($path)
    # A document type, an entity or a processing instruction is no element, so the walk below would not see it.
    if ($text -match '<[!?]') { Fail "${rel}: holds a comment, a document type or an instruction"; return }
    try { $xml = [xml]$text } catch { Fail "${rel}: not XML: $_"; return }
    $top = $xml.DocumentElement
    if ($top.LocalName -cne "svg" -or $top.GetAttribute("viewBox") -cne "0 0 200 200" -or $top.GetAttribute("width") -cne "200" -or $top.GetAttribute("height") -cne "200") {
        Fail "${rel}: not an svg of 200 x 200 with viewBox `"0 0 200 200`""
    }
    foreach ($node in $xml.SelectNodes("//*")) {
        if ($elements -cnotcontains $node.Name) { Fail "${rel}: element <$($node.Name)> is not one of $($elements -join ', ')" }
        foreach ($a in $node.Attributes) {
            if ($attributes -cnotcontains $a.Name) { Fail "${rel}: attribute $($a.Name) is not allowed" }
            elseif ($a.Value -match 'url\(') { Fail "${rel}: attribute $($a.Name) refers to something" }
        }
        foreach ($child in $node.ChildNodes) {
            if ($child.NodeType -ne [Xml.XmlNodeType]::Element) { Fail "${rel}: <$($node.Name)> holds text" }
        }
    }
}

function Test-Png([string]$rel, [object[]]$colours) {
    $path = Join-Path $Root $rel
    if ((Get-Item -LiteralPath $path).Length -gt $maxPng) { Fail "${rel}: more than $maxPng bytes"; return }
    $bytes = [IO.File]::ReadAllBytes($path)
    $head = $picture::Header($bytes)
    if ($null -eq $head) { Fail "${rel}: not a PNG"; return }
    if ($head[0] -ne $side -or $head[1] -ne $side) { Fail "${rel}: $($head[0]) x $($head[1]), not $side x $side"; return }
    if ($head[2] -ne 8 -or $head[3] -ne 6 -or $head[4] -ne 0) { Fail "${rel}: not 8-bit RGBA without interlace"; return }
    $values = [int[]]@($colours | ForEach-Object { [Convert]::ToInt32($_.value.Substring(1), 16) })
    try { $pixels = $picture::Pixels($bytes) } catch { Fail "${rel}: damaged: $($_.Exception.InnerException.Message)"; return }
    $m = $picture::Measure($pixels, $side, $values)
    if ($m[0] -gt 0) { Fail "${rel}: $($m[0]) painted pixels outside the disc (transparent ground)" }
    if ($m[1] -lt 0.2) { Fail ("${rel}: only {0:P0} of the disc is open (transparent ground: at least 20 %)" -f $m[1]) }
    if ($m[2] -lt 200) { Fail "${rel}: no outline to measure ($($m[2]) pixels): an empty or all-over picture" ; return }
    for ($i = 0; $i -lt $colours.Count; $i++) {
        if ($m[3 + $i] -lt 0.95) { Fail ("${rel}: contrast on $($colours[$i].id): only {0:P0} of the outline is 3:1 or better (at least 95 %)" -f $m[3 + $i]) }
    }
}

$tables = Read-Catalogue (ReadText $catalogue)
$colours = @($tables.color)
$avatars = @($tables.avatar)
Assert-Read $colours.Count "[[color]] in $catalogue"
Assert-Read $avatars.Count "[[avatar]] in $catalogue"
foreach ($c in $colours) { if ("$($c.value)" -cnotmatch '^#[0-9a-f]{6}$') { throw "$catalogue has a color without a #rrggbb value" } }

$ids = @()
$names = @{}
foreach ($a in $avatars) {
    $id = "$($a.id)"
    if ($id -cnotmatch '^[a-z0-9_]{1,32}\z') { Fail "${catalogue}: avatar id '$id' is not [a-z0-9_]{1,32}"; continue }
    if ($ids -ccontains $id) { Fail "${catalogue}: avatar $id is written twice"; continue }
    $ids += $id
    foreach ($key in $a.Keys) { if (@("id", "name", "name_tr", "licence", "source") -cnotcontains $key) { Fail "${catalogue}: avatar ${id}: unknown key $key" } }
    foreach ($key in "name", "name_tr") {
        $name = "$($a[$key])".Trim()
        if (-not $name) { Fail "${catalogue}: avatar ${id}: no $key (the spoken name, English and Turkish)" }
        elseif ($names.ContainsKey("$key $name")) { Fail "${catalogue}: avatar ${id}: the $key '$name' is also $($names["$key $name"])'s" }
        else { $names["$key $name"] = $id }
    }
    if ("$($a.licence)" -cne $licence) { Fail "${catalogue}: avatar ${id}: licence is not `"$licence`"" }
    if ("$($a.source)" -cne "$svgDir/$id.svg") { Fail "${catalogue}: avatar ${id}: source is not `"$svgDir/$id.svg`"" }
    if (Test-Path -LiteralPath (Join-Path $Root "$svgDir/$id.svg")) { Test-Svg "$svgDir/$id.svg" } else { Fail "missing: $svgDir/$id.svg (the source of avatar $id)" }
    if (Test-Path -LiteralPath (Join-Path $Root "$pngDir/$id.png")) { Test-Png "$pngDir/$id.png" $colours } else { Fail "missing: $pngDir/$id.png (the picture of avatar $id)" }
}
foreach ($folder in @(@{ Dir = $pngDir; Kind = ".png"; Also = "LICENSE-Avatars.txt" }, @{ Dir = $svgDir; Kind = ".svg"; Also = "" })) {
    $path = Join-Path $Root $folder.Dir
    if (-not (Test-Path -LiteralPath $path)) { Fail "missing: $($folder.Dir)"; continue }
    foreach ($item in Get-ChildItem -LiteralPath $path -Force) {
        if ($item.Name -ceq $folder.Also) { continue }
        if ($item.Extension -cne $folder.Kind -or $ids -cnotcontains $item.BaseName) { Fail "$($folder.Dir)/$($item.Name): no avatar of the catalogue" }
    }
}

$text = ReadText $notice
if ($text -and -not $text.Contains($credit)) { Fail "${notice}: the credit line `"$credit`" is not in it" }
if ($text -and -not $text.Contains("https://creativecommons.org/licenses/by-sa/4.0/legalcode")) { Fail "${notice}: no link to the licence's text" }
$text = ReadText $licenceText
if ($text -and -not ($text.Contains("Attribution-ShareAlike 4.0 International Public") -and $text.Contains("Section 8 -- Interpretation."))) {
    Fail "${licenceText}: not the whole legal code of CC BY-SA 4.0"
}
$row = @((ReadText $licenceTable) -split "`n" | Where-Object { $_.Contains("$pngDir/") -and $_.Contains("image/avatars/") -and $_.Contains("CC BY-SA 4.0") })
if (-not $row) { Fail "${licenceTable}: no row that puts $pngDir/ and image/avatars/ under CC BY-SA 4.0" }
if (-not (ReadText $containerfile).Contains("/usr/share/licenses/ruyaos/LICENSE-Avatars.txt")) {
    Fail "${containerfile}: the licence file is not installed to /usr/share/licenses/ruyaos"
}

if ($findings.Count) {
    $findings | ForEach-Object { Write-Host "  $_" }
    Write-Host "lint-looks: $($findings.Count) finding(s)" -ForegroundColor Red
    exit 1
}

if ($SelfTest) {
    # A copy with two of the pictures, then one mistake at a time.
    $utf8 = New-Object Text.UTF8Encoding $false
    $base = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-looks-" + [guid]::NewGuid().ToString("N"))
    $two = @($avatars[0].id, $avatars[1].id)
    $one = $two[0]
    $head = ($colours | ForEach-Object { "[[color]]`nid = `"$($_.id)`"`nvalue = `"$($_.value)`"`n" }) -join ""
    $entries = ($avatars[0..1] | ForEach-Object { $a = $_; "[[avatar]]`n" + (("id", "name", "name_tr", "licence", "source" | ForEach-Object { "$_ = `"$($a[$_])`"`n" }) -join "") }) -join ""
    $files = @($notice, $licenceText, $licenceTable, $containerfile) + @($two | ForEach-Object { "$svgDir/$_.svg"; "$pngDir/$_.png" })
    function New-Fixture {
        Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($rel in $files) {
            New-Item -ItemType Directory -Force (Split-Path -Parent (Join-Path $base $rel)) | Out-Null
            Copy-Item -LiteralPath (Join-Path $Root $rel) (Join-Path $base $rel)
        }
        [IO.File]::WriteAllText((Join-Path $base $catalogue), $head + $entries, $utf8)
    }
    function Edit-Fixture([string]$rel, [string]$old, [string]$new) {
        $path = Join-Path $base $rel
        $was = [IO.File]::ReadAllText($path)
        if (-not $was.Contains($old)) { throw "self-test: '$old' is not in $rel" }
        [IO.File]::WriteAllText($path, $was.Replace($old, $new), $utf8)
    }
    function Set-Picture([byte[]]$bytes) { [IO.File]::WriteAllBytes((Join-Path $base "$pngDir/$one.png"), $bytes) }
    $self = $PSCommandPath
    $cases = @(
        @{ Name = "nothing wrong"; Want = ""; Do = {} },
        @{ Name = "an entry without its PNG"; Want = "missing: $pngDir/$one.png"; Do = { Remove-Item -LiteralPath (Join-Path $base "$pngDir/$one.png") } },
        @{ Name = "an entry without its SVG"; Want = "missing: $svgDir/$one.svg"; Do = { Remove-Item -LiteralPath (Join-Path $base "$svgDir/$one.svg") } },
        @{ Name = "a picture without an entry"; Want = "stray.png: no avatar"; Do = { Set-Picture ($picture::Encode(8, 0xffffff, 0.5)); Copy-Item (Join-Path $base "$pngDir/$one.png") (Join-Path $base "$pngDir/stray.png") } },
        @{ Name = "a source without an entry"; Want = "stray.svg: no avatar"; Do = { Copy-Item (Join-Path $base "$svgDir/$one.svg") (Join-Path $base "$svgDir/stray.svg") } },
        @{ Name = "an entry twice"; Want = "written twice"; Do = { Edit-Fixture $catalogue "id = `"$($two[1])`"" "id = `"$one`"" } },
        @{ Name = "a bad id"; Want = "is not [a-z0-9_]"; Do = { Edit-Fixture $catalogue "id = `"$one`"" "id = `"../$one`"" } },
        @{ Name = "a line that is no key"; Want = "not a [[color]]"; Do = { Edit-Fixture $catalogue "[[avatar]]`n" "[[avatar]]`nhello`n" } },
        @{ Name = "no English name"; Want = "no name ("; Do = { Edit-Fixture $catalogue "name = `"$($avatars[0].name)`"`n" "" } },
        @{ Name = "no Turkish name"; Want = "no name_tr ("; Do = { Edit-Fixture $catalogue "name_tr = `"$($avatars[0].name_tr)`"" "name_tr = `" `"" } },
        @{ Name = "one name twice"; Want = "is also"; Do = { Edit-Fixture $catalogue "name = `"$($avatars[1].name)`"" "name = `"$($avatars[0].name)`"" } },
        @{ Name = "no licence"; Want = "licence is not"; Do = { Edit-Fixture $catalogue "licence = `"$licence`"`nsource = `"$svgDir/$one.svg`"" "source = `"$svgDir/$one.svg`"" } },
        @{ Name = "another licence"; Want = "licence is not"; Do = { Edit-Fixture $catalogue "licence = `"$licence`"`nsource = `"$svgDir/$one.svg`"" "licence = `"CC0-1.0`"`nsource = `"$svgDir/$one.svg`"" } },
        @{ Name = "no source"; Want = "source is not"; Do = { Edit-Fixture $catalogue "source = `"$svgDir/$one.svg`"`n" "" } },
        @{ Name = "an element Qt does not draw"; Want = "element <use>"; Do = { Edit-Fixture "$svgDir/$one.svg" "</svg>" "<use/></svg>" } },
        @{ Name = "a filter"; Want = "attribute filter"; Do = { Edit-Fixture "$svgDir/$one.svg" "<path " "<path filter=`"x`" " } },
        @{ Name = "a reference"; Want = "refers to something"; Do = { Edit-Fixture "$svgDir/$one.svg" "</svg>" "<circle r=`"1`" fill=`"url(#a)`"/></svg>" } },
        @{ Name = "a document type"; Want = "document type"; Do = { Edit-Fixture "$svgDir/$one.svg" "<svg " "<!DOCTYPE svg><svg " } },
        @{ Name = "another square"; Want = "not an svg of 200 x 200"; Do = { Edit-Fixture "$svgDir/$one.svg" "viewBox=`"0 0 200 200`"" "viewBox=`"0 0 100 100`"" } },
        @{ Name = "a large source"; Want = "svg: more than"; Do = { Edit-Fixture "$svgDir/$one.svg" "</svg>" ("<g/>" * 3000 + "</svg>") } },
        @{ Name = "not XML"; Want = "not XML"; Do = { Edit-Fixture "$svgDir/$one.svg" "</svg>" "</g></svg>" } },
        @{ Name = "text in a source"; Want = "holds text"; Do = { Edit-Fixture "$svgDir/$one.svg" "</svg>" "<g>words</g></svg>" } },
        @{ Name = "an unknown key"; Want = "unknown key author"; Do = { Edit-Fixture $catalogue "id = `"$one`"`n" "id = `"$one`"`nauthor = `"x`"`n" } },
        @{ Name = "no folder of sources"; Want = "missing: $svgDir`n"; Do = { Remove-Item -LiteralPath (Join-Path $base $svgDir) -Recurse -Force } },
        @{ Name = "a damaged picture"; Want = "$one.png: damaged"; Do = { $b = $picture::Encode($side, 0xfff4e0, 0.6); Set-Picture ([byte[]]$b[0..99]) } },
        @{ Name = "a large picture"; Want = "png: more than"; Do = { Set-Picture (New-Object byte[] ($maxPng + 1)) } },
        @{ Name = "no PNG"; Want = "not a PNG"; Do = { Set-Picture (New-Object byte[] 100) } },
        @{ Name = "another size"; Want = "256 x 256, not"; Do = { Set-Picture ($picture::Encode(256, 0xffffff, 0.5)) } },
        @{ Name = "no alpha channel"; Want = "not 8-bit RGBA"; Do = { $b = $picture::Encode($side, 0xffffff, 0.5); $b[25] = 2; Set-Picture $b } },
        @{ Name = "paint outside the disc"; Want = "outside the disc"; Do = { Set-Picture ($picture::Encode($side, 0xffffff, 1.2)) } },
        @{ Name = "a ground that is not transparent"; Want = "of the disc is open"; Do = { Set-Picture ($picture::Encode($side, 0xffffff, 0.95)) } },
        @{ Name = "an empty picture"; Want = "no outline"; Do = { Set-Picture ($picture::Encode($side, 0xffffff, 0)) } },
        @{ Name = "a dark picture"; Want = "contrast on $($colours[0].id)"; Do = { Set-Picture ($picture::Encode($side, 0x2a2342, 0.6)) } },
        @{ Name = "a light picture passes"; Want = ""; Do = { Set-Picture ($picture::Encode($side, 0xfff4e0, 0.6)) } },
        @{ Name = "no credit line"; Want = "the credit line"; Do = { Edit-Fixture $notice $credit "Avatars" } },
        @{ Name = "no link to the licence"; Want = "no link"; Do = { Edit-Fixture $notice "by-sa/4.0/legalcode" "by/4.0/legalcode" } },
        @{ Name = "no licence text"; Want = "missing: $licenceText"; Do = { Remove-Item -LiteralPath (Join-Path $base $licenceText) } },
        @{ Name = "half a licence text"; Want = "not the whole legal code"; Do = { Edit-Fixture $licenceText "Section 8 -- Interpretation." "" } },
        @{ Name = "no row in LICENSE.md"; Want = "no row that puts"; Do = { Edit-Fixture $licenceTable "$pngDir/" "elsewhere/" } },
        @{ Name = "the licence file is not installed"; Want = "is not installed"; Do = { Edit-Fixture $containerfile "/usr/share/licenses/ruyaos/LICENSE-Avatars.txt" "/tmp/x" } }
    )
    $ok = $true
    try {
        foreach ($case in $cases) {
            New-Fixture
            . $case.Do
            $said = @(& $self -Root $base 6>&1 | ForEach-Object { "$_" }) -join "`n"
            $code = $LASTEXITCODE
            $want = if ($case.Want) { $code -eq 1 -and $said.Contains($case.Want) } else { $code -eq 0 }
            if (-not $want -or $said.Contains("stopped by an exception")) {
                Write-Host "    lint-looks self-test: $($case.Name): exit $code, $said" -ForegroundColor Yellow
                $ok = $false
            }
        }
    } finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
    if (-not $ok) { Write-Host "lint-looks: the self-test failed" -ForegroundColor Red; exit 1 }
    Write-Host "    lint-looks self-test: ok ($($cases.Count) cases)"
}
Write-Host "    lint-looks: ok ($($avatars.Count) avatars on $($colours.Count) colours)"
exit 0
