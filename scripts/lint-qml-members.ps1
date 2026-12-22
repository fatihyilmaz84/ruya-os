# QML lint: no `property <type> <name>` that redeclares a member of QQuickItem.
#
# Fedora's qmllint (CI, --max-warnings 0) reports `Property "state" already exists in base type
# "QQuickItem" [property-override]`; the Windows Qt 6.10 qmllint did not (BatteryChip.qml, 2026-11-07,
# red CI after T-223). This cheap text check catches the common names locally.
#
# The same for a member of the project's own base types (RUY-2080: HomeRow's delegate declared `itemId` over
# CardBase.itemId): every object, inline component and delegate is looked up through the QML files of its folder and of
# the kit, as many levels as there are. `required itemId` makes an inherited property required and is fine. The build
# has no list of these members to read: its .qmltypes hold the C++ types only, and CI runs this lint without Qt.
# Not seen: members of the project's C++ types, and a type written as `Alias.Type` after `import ... as Alias`.
#
# A declaration in a file whose root is not an Item (a QtObject singleton) is legal in QML: add
# `// lint-ok: not an Item` on that line.
#
# Also (T-297): `anchors.verticalCenterOffset: (cond ? a : b) * u` (a ternary inside a product, in
# parentheses) did not update offscreen in T-260; write `cond ? a * u : b * u` (shell/PATTERNS.md).
#
#   .\scripts\lint-qml-members.ps1 [-QmlDir <dir>] [-Root <repo>] [-SelfTest]
# -QmlDir: one folder whose qml, tests, compositor, kit/qml, kit/tests and kit/platform are read; default:
# -Root's (this repo's) shell and every app's apps/<app> (its qml and tests, RUY-1408). -SelfTest: the base type rule on small stand-in files.
param([string]$QmlDir, [string]$Root = (Split-Path -Parent $PSScriptRoot), [switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-qml-text.ps1")

if ($SelfTest) {
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-members-" + [guid]::NewGuid().ToString("N"))
    # The kit's card, one level above the type the row uses, as in RUY-1954.
    $given = @{
        "kit\qml\CardBase.qml" = "FocusScope {`n    property string itemId: `"`"`n    readonly property list<Item> rows: []`n    component Badge: Rectangle { property int count: 0 }`n}"
        # Its base has the name of a type of the shell; in the kit it is the kit's.
        "kit\qml\Plate.qml" = "Ground { }"
        "kit\qml\Ground.qml" = "Item { property int depth: 0 }"
        "qml\Ground.qml" = "Item { property int gap: 0 }"
        "kit\qml\CoverCard.qml" = "CardBase {`n    id: card`n    property bool cover: true`n}"
    }
    $row = "Item {`n    ListView {`n        delegate: CoverCard {`n            required property int index`n            {0}`n        }`n    }`n}"
    # Name -> the text of qml\Row.qml and what is said ("" = nothing).
    $cases = [ordered]@{
        "HomeRow's delegate, two levels up" = @($row.Replace("{0}", "required property string itemId"), "Row\.qml:5: property 'itemId' already exists in the base type of this CoverCard \(kit.qml.CardBase\.qml:2\)")
        "required without property" = @($row.Replace("{0}", "required itemId"), "")
        "an own name" = @($row.Replace("{0}", "property string otherId"), "")
        "override said on purpose" = @($row.Replace("{0}", "override property string itemId"), "")
        "the root object, one line, a list" = @("CoverCard { readonly property list<Item> rows: [] }", "Row\.qml:1: property 'rows' ")
        "an alias over it" = @("CoverCard {`n    property alias cover: box.visible`n    Item { id: box }`n}", "Row\.qml:2: property 'cover' ")
        "an inline component as the object" = @("Item {`n    component Part: CoverCard {`n        property bool cover: false`n    }`n}", "Row\.qml:3: property 'cover' .* of this CoverCard")
        "an inline component as the base" = @("Item {`n    component Part: Item { property int gap: 1 }`n    Part {`n        property int gap: 2`n    }`n}", "Row\.qml:4: property 'gap' .* of this Part")
        "another file's inline component" = @("CardBase.Badge {`n    property int count: 1`n}", "Row\.qml:2: property 'count' .* of this CardBase\.Badge")
        "a base looked up from the kit's file, not from this one" = @("Plate {`n    property int gap: 1`n    property int depth: 1`n}", "Row\.qml:3: property 'depth' .* of this Plate \(kit.qml.Ground\.qml:1\)")
        "a regular expression with a quote after a bracket" = @("CoverCard {`n    function f(s) { if (s.has(1)) /[`"{]/.test(s) }`n    property bool cover`n}", "Row\.qml:3: property 'cover' ")
        "a division after ++, then a string with a brace" = @("CoverCard {`n    function f(i) { return i++ / 2 + `"}/`" + (i) / 2 + `"{`" }`n    property bool cover`n}", "Row\.qml:3: property 'cover' ")
        "a brace that is never closed" = @("CoverCard {`n    Item {`n        property int own`n}", "Row\.qml:1: this brace has no other half")
        "a brace too many" = @("Item {`n}`n}", "Row\.qml:3: this brace has no other half")
        "an object inside, and its neighbour" = @("CoverCard {`n    Item { property string itemId }`n    QtObject { property bool cover }`n}", "")
        "code, comments, strings and expressions with braces" = @(("CoverCard {`n    // property bool cover`n    /* } property bool cover */`n    property var made: ({ a: `"}`", b: '{' })`n" +
            "    property string text: ``}`${ [1].map(n => { return `"}`" }) }{```n    function f(s): Item { const property = { cover: 1 }; return s.replace(/[`"\/}]/g, `"`") / 2 / 1 }`n" +
            "    onCoverChanged: { let cover = 1 }`n    Behavior on x { NumberAnimation { property: `"cover`" } }`n    Item { property bool cover }`n}"), "")
        "after all of that" = @("CoverCard {`n    property string text: ``}`${ `"}`" }```n    function f(s): Item { return s.replace(/[`"\/}]/g, `"{`") }`n    property bool cover`n}", "Row\.qml:4: property 'cover' ")
    }
    $bad = @()
    try {
        foreach ($k in $given.Keys) { New-Item -ItemType Directory -Force (Split-Path -Parent (Join-Path $fx $k)), (Join-Path $fx "qml") | Out-Null; [IO.File]::WriteAllText((Join-Path $fx $k), $given[$k]) }
        foreach ($k in $cases.Keys) {
            [IO.File]::WriteAllText((Join-Path $fx "qml\Row.qml"), $cases[$k][0])
            $said = @(& $PSCommandPath -QmlDir $fx 6>&1 | ForEach-Object { "$_" }) -join " "
            $want = $cases[$k][1]
            if (($LASTEXITCODE -ne 0) -ne [bool]$want -or $said -notmatch $want -or ([regex]::Matches($said, "already exists|no other half").Count -ne [int][bool]$want)) { $bad += "${k}: exit $LASTEXITCODE, $said" }
        }
    } finally { Remove-Item -LiteralPath $fx -Recurse -Force -ErrorAction SilentlyContinue }
    if ($bad) { $bad | ForEach-Object { Write-Host "    self-test: $_" -ForegroundColor Yellow }; exit 1 }
    Write-Host "    QML member lint self-test: ok ($($cases.Count) cases: base types several levels up, delegates, inline components, braces that do not balance)"
    exit 0
}

$bases = if ($QmlDir) { @($QmlDir) } else { @(Join-Path $Root "shell") + @(Get-AppFolders $Root) }
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$names = 'state|states|data|children|resources|parent|enabled|visible|focus|clip|opacity|scale|rotation|x|y|z|width|height|antialiasing|smooth|transform|transformOrigin|layer|baseline|implicitWidth|implicitHeight|activeFocus|containmentMask|anchors|transitions|childrenRect|visibleChildren|objectName|activeFocusOnTab'
$re = [regex]('^\s*(?:readonly\s+|required\s+|default\s+)*property\s+(?:alias\s+)?(?:[A-Za-z0-9_.<>]+\s+)?(' + $names + ')\b')
$offsetRe = [regex]'(?:vertical|horizontal)CenterOffset\s*:\s*\([^()]*\?[^()]*:[^()]*\)\s*[*/]'
$problems = New-Object System.Collections.Generic.List[string]
$files = @(foreach ($base in $bases) {
    foreach ($sub in 'qml', 'tests', 'compositor', 'kit/qml', 'kit/tests', 'kit/platform') {   # kit: RuyaKit (RUY-1404)
        $dir = Join-Path $base $sub
        if (Test-Path $dir) { Get-ChildItem $dir -Recurse -Filter *.qml | ForEach-Object { [pscustomobject]@{ FullName = $_.FullName; Base = $base } } }
    }
})
# file:line under the repo (shell/qml/X.qml, apps/rom-manager/qml/Y.qml), else under -QmlDir.
function Get-RelPath($File) {
    $top = if ($File.FullName.StartsWith($Root)) { $Root } else { $File.Base }
    return $File.FullName.Substring($top.Length).TrimStart('\', '/')
}
foreach ($base in $bases) { Assert-Read @($files | Where-Object { $_.Base -eq $base }).Count "QML files under $base" }
foreach ($f in $files) {
    $n = 0
    $rel = Get-RelPath $f
    foreach ($line in [IO.File]::ReadAllLines($f.FullName, $Utf8)) {
        $n++
        if ($line -match 'lint-ok') { continue }
        if ($offsetRe.IsMatch($line)) {
            $problems.Add("${rel}:${n}: a ternary inside a product in an anchor offset did not update offscreen (T-260); write 'cond ? a * u : b * u', see shell/PATTERNS.md")
        }
        $m = $re.Match($line)
        if ($m.Success) {
            $problems.Add("${rel}:${n}: property '$($m.Groups[1].Value)' already exists in QQuickItem (rename it, or '// lint-ok: not an Item')")
        }
    }
}

$QmlMembers = Get-CSharpType "QmlMembers" @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class QmlMembers
{
    class Tok { public string S; public int Line; }
    // An object of a file: the type before its `{`, and the properties it declares (name -> line).
    class Obj { public string Type; public Doc In; public Dictionary<string, int> Props = new Dictionary<string, int>(); }
    // Scope: "kit" or the shell or app the file belongs to; a type is looked up in the file's folder, there, then in the kit.
    class Doc
    {
        public string Rel, Scope, Name; public Obj Root;
        public int Unbalanced;   // the line of a brace without its other half, 0 = none
        public Dictionary<string, Obj> Inline = new Dictionary<string, Obj>();
        public List<Obj> Objects = new List<Obj>();
    }

    static bool IsWord(char c) { return c == '_' || c == '$' || char.IsLetterOrDigit(c); }
    static string Folder(Doc d) { return "folder " + Path.GetDirectoryName(d.Rel); }
    static bool IsType(string t) { return char.IsUpper(t[t.LastIndexOf('.') + 1]); }

    // From an opening quote to just after the closing one; a template's ${ } may hold strings and templates.
    static int SkipString(string s, int i)
    {
        char q = s[i++];
        while (i < s.Length && s[i] != q)
        {
            if (s[i] == '\\') { i += 2; continue; }
            if (q == '`' && s[i] == '$' && i + 1 < s.Length && s[i + 1] == '{')
            {
                int depth = 1; i += 2;
                while (i < s.Length && depth > 0)
                {
                    if (s[i] == '"' || s[i] == '\'' || s[i] == '`') { i = SkipString(s, i); continue; }
                    if (s[i] == '{') depth++; else if (s[i] == '}') depth--;
                    i++;
                }
                continue;
            }
            i++;
        }
        return Math.Min(s.Length, i + 1);
    }

    // Words (a.b.c is one), strings and regular expressions as one `"`, every other character alone; no comments.
    static List<Tok> Tokenize(string s)
    {
        var toks = new List<Tok>(); int n = s.Length, i = 0, line = 1;
        while (i < n)
        {
            char c = s[i]; int start = i, at = line; string tok = null;
            if (char.IsWhiteSpace(c)) i++;
            else if (c == '/' && i + 1 < n && s[i + 1] == '/') { while (i < n && s[i] != '\n') i++; }
            else if (c == '/' && i + 1 < n && s[i + 1] == '*') { int e = s.IndexOf("*/", i + 2, StringComparison.Ordinal); i = e < 0 ? n : e + 2; }
            else if (c == '"' || c == '\'' || c == '`') { i = SkipString(s, i); tok = "\""; }
            else if (c == '/' && !EndsValue(toks))
            {
                bool set = false; i++;
                while (i < n && s[i] != '\n' && (set || s[i] != '/')) { if (s[i] == '\\') i++; else if (s[i] == '[') set = true; else if (s[i] == ']') set = false; i++; }
                i = Math.Min(n, i + 1); tok = "\"";
            }
            else if (IsWord(c)) { while (i < n && (IsWord(s[i]) || (s[i] == '.' && i + 1 < n && IsWord(s[i + 1])))) i++; tok = s.Substring(start, i - start); }
            else { i++; tok = c.ToString(); }
            for (int k = start; k < i && k < n; k++) if (s[k] == '\n') line++;
            if (tok != null) toks.Add(new Tok { S = tok, Line = at });
        }
        return toks;
    }

    // Whether a `/` after these tokens divides (else it starts a regular expression).
    static bool EndsValue(List<Tok> toks)
    {
        if (toks.Count == 0) return false;
        int last = toks.Count - 1;
        string t = toks[last].S;
        // `i++ / 2` divides. In `if (s) /x/` the bracket belongs to the statement, so a regular expression follows.
        if ((t == "+" || t == "-") && last > 1 && toks[last - 1].S == t) { toks = toks.GetRange(0, last - 1); return EndsValue(toks); }
        if (t == ")")
        {
            int depth = 0, k = last;
            for (; k > 0; k--) { if (toks[k].S == ")") depth++; else if (toks[k].S == "(" && --depth == 0) break; }
            string before = k > 0 ? toks[k - 1].S : "";
            return before != "if" && before != "while" && before != "for";
        }
        if (t == "return" || t == "case" || t == "typeof" || t == "in" || t == "of") return false;
        return IsWord(t[0]) || t == "]" || t == "}" || t == "\"";
    }

    static Doc Parse(string rel, string scope, string text)
    {
        var doc = new Doc { Rel = rel, Scope = scope, Name = Path.GetFileNameWithoutExtension(rel) };
        var t = Tokenize(text);
        t.Insert(0, new Tok { S = ";" }); t.Insert(0, new Tok { S = ";" }); t.Insert(0, new Tok { S = ";" }); t.Add(new Tok { S = ";" });
        var open = new Stack<Obj>();   // null: a block of code, a grouped property, a JavaScript object
        var openAt = new Stack<int>();
        for (int i = 3; i < t.Count; i++)
        {
            string s = t[i].S;
            bool inObject = open.Count == 0 || open.Peek() != null;
            if (s == "}")
            {
                if (open.Count > 0) { open.Pop(); openAt.Pop(); }
                else if (doc.Unbalanced == 0) doc.Unbalanced = t[i].Line;
            }
            else if (s == "{")
            {
                openAt.Push(t[i].Line);
                int k = t[i - 2].S == "on" ? i - 3 : i - 1;   // `Behavior on x {`
                bool isObject = inObject && IsWord(t[k].S[0]) && IsType(t[k].S) && t[k - 1].S != "enum"
                                && !(t[k - 1].S == ":" && t[k - 2].S == ")");   // `function f(): Item {`
                if (!isObject) { open.Push(null); continue; }
                var o = new Obj { Type = t[k].S, In = doc };
                doc.Objects.Add(o);
                if (doc.Root == null) doc.Root = o;
                if (t[k - 1].S == ":" && t[k - 3].S == "component") doc.Inline[t[k - 2].S] = o;
                open.Push(o);
            }
            else if (s == "property" && open.Count > 0 && inObject && IsWord(t[i + 1].S[0]))
            {
                bool over = false;   // `override property` says it on purpose (newer QML)
                for (int k = i - 1; t[k].S == "required" || t[k].S == "readonly" || t[k].S == "default" || t[k].S == "final" || t[k].S == "virtual" || t[k].S == "override"; k--) over |= t[k].S == "override";
                int name = i + 2;
                if (t[name].S == "<") name = i + 5;   // list<Type>
                if (!over && name < t.Count && IsWord(t[name].S[0])) open.Peek().Props[t[name].S] = t[name].Line;
            }
        }
        if (doc.Unbalanced == 0 && openAt.Count > 0) doc.Unbalanced = openAt.Peek();
        return doc;
    }

    static Obj Resolve(Dictionary<string, Doc> types, Doc from, string type)
    {
        int dot = type.IndexOf('.');
        if (dot > 0)   // File.InlineComponent
        {
            Obj file = Resolve(types, from, type.Substring(0, dot)); Obj part;
            return file != null && file.In.Inline.TryGetValue(type.Substring(dot + 1), out part) ? part : null;
        }
        Obj o; Doc doc;
        if (from.Inline.TryGetValue(type, out o)) return o;
        foreach (string scope in new[] { Folder(from), from.Scope, "kit" }) if (types.TryGetValue(scope + ":" + type, out doc)) return doc.Root;
        return null;
    }

    // Declared: how many declarations were read (the caller's proof that something was).
    public static int Declared;

    public static List<string> Run(string[] rel, string[] scope, string[] text)
    {
        var docs = new List<Doc>(); var types = new Dictionary<string, Doc>(); var found = new List<string>();
        Declared = 0;
        for (int i = 0; i < rel.Length; i++)
        {
            Doc d = Parse(rel[i], scope[i], text[i]); docs.Add(d);
            if (d.Unbalanced > 0) found.Add(string.Format("{0}:{1}: this brace has no other half as this lint reads the file, so its properties are not all checked: a missing brace, or a string or regular expression that the lint misreads (then correct its Tokenize)", d.Rel, d.Unbalanced));
            types[Folder(d) + ":" + d.Name] = d;   // the folder first, as in QML, then the rest of the scope
            if (!types.ContainsKey(d.Scope + ":" + d.Name)) types[d.Scope + ":" + d.Name] = d;
        }
        foreach (Doc d in docs) foreach (Obj o in d.Objects)
        {
            Declared += o.Props.Count;
            if (o.Props.Count == 0) continue;
            var seen = new HashSet<Obj> { o };
            for (Obj b = Resolve(types, d, o.Type); b != null && seen.Add(b); b = Resolve(types, b.In, b.Type))
                foreach (var p in o.Props)
                    if (b.Props.ContainsKey(p.Key))
                        found.Add(string.Format("{0}:{1}: property '{2}' already exists in the base type of this {3} ({4}:{5}); set it, write 'required {2}', or take another name", d.Rel, p.Value, p.Key, o.Type, b.In.Rel, b.Props[p.Key]));
        }
        return found;
    }
}
'@
$rels = @(); $scopes = @(); $texts = @()
foreach ($f in $files) {
    $rels += Get-RelPath $f
    $scopes += $(if ($f.FullName.Substring($f.Base.Length) -match '^[\\/]kit[\\/]') { "kit" } else { $f.Base })
    $texts += [IO.File]::ReadAllText($f.FullName, $Utf8)
}
$own = $QmlMembers::Run([string[]]$rels, [string[]]$scopes, [string[]]$texts)
foreach ($p in $own) { $problems.Add($p) }

foreach ($p in $problems) { Write-Host "    $p" -ForegroundColor Yellow }
if ($problems.Count -gt 0) { exit 1 }
Write-Host "    ok: no QML property shadows a member of QQuickItem or of its own base type ($($QmlMembers::Declared) declarations)"
exit 0
