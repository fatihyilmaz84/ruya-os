# Lints the D-Bus system bus policies in image/rootfs/usr/share/dbus-1/system.d (T-423).
#   .\scripts\lint-bus-policies.ps1              check the tree
#   .\scripts\lint-bus-policies.ps1 -SelfTest    also prove each rule refuses its fixture
# Rules (every file):
#   1. A `<policy context="default">` has a `deny own="<name>"` and a `deny send_destination="<name>"` for
#      every bus name the file allows, and no `allow` but a public door's. dbus-broker's own system.conf already
#      denies `own` by default; the policy says so in writing (RUY-18), so it holds whatever another file
#      or a changed distribution default says.
#      Public doors (ADR-022, RUY-157): image/security-baseline.json "public_bus_doors" names the bus names
#      (today only org.ruyaos.Platform1) and the interfaces each may open to every user, and every element of
#      a listed interface must be tagged org.ruyaos.Stability in api/dbus/<name>.xml. Their default-context
#      allows have exactly one of two shapes, after the name's default deny: `send_destination` +
#      `send_interface` + `send_type="method_call"`, or `receive_sender` + `receive_interface` +
#      `receive_type="signal"`. vm-security-check.sh busrecv reads the same list.
#   2. `allow` appears only in `user="root"` and `user="ruya-shell"` policies, plus:
#      - a per-method caller, a user of image/security-baseline.json "method_callers" (ruya-link: ADR-029;
#        ruya-platform: ADR-047, RUY-1137): every send allow is exactly send_destination, send_type="method_call",
#        send_path, send_interface and send_member, all exact, equal to a method the table declares for that user
#        (never a whole destination, interface or path); it owns no name unless it is a service user as well;
#      - a service user or a caller may receive exactly the signals its unit follows (rule 6's "signal_followers",
#        its follower unit running as that user): receive_sender, receive_type="signal", receive_path,
#        receive_interface and receive_member, all exact, nothing else (ruya-platform follows Profiles1, RUY-1137);
#      - a service user (ruya-library, ruya-input, ruya-profiles: ADR-049, ruya-platform: ADR-047, ruya-gamedata: ADR-048, ruya-saves: ADR-067) may `allow own`, plus one declared signal allow per entry of
#        image/security-baseline.json "service_signals" (ADR-045 amendment, owner 2026-11-25, RUY-1196): exactly the
#        attributes send_destination, send_type="signal", send_path, send_interface, send_member, all exact (no
#        wildcard, none empty), equal to an entry of that user, and the member is a <signal> of that interface in
#        api/dbus/<interface>.xml or the standard org.freedesktop.DBus.Properties.PropertiesChanged (RUY-1275).
#        Nothing else, never a method_call.
#   3. No other policy kind (group, at_console, mandatory, other users).
#   4. Signals (RUY-594): a service's signals are broadcasts, so for every bus name the file allows, the default
#      context has `deny receive_sender="<name>" receive_type="signal"` and BOTH `user="root"` and `user="ruya-shell"`
#      have `allow receive_sender="<name>" receive_type="signal"` (the receive rules always name receive_type=signal:
#      a rule without it would also drop a method reply, which ADR-029's ruya-link calls need).
#      The default deny is only that when it carries no other receive_* attribute and no eavesdrop (receive_member,
#      receive_interface, receive_path, receive_error, receive_requested_reply narrow it: `receive_member="Nothing"`
#      would close nothing), and root and ruya-shell have no receive deny at all (RUY-616).
#   5. Root-only members (RUY-1056): a method that api/dbus/<name>.xml marks
#      `<annotation name="org.ruyaos.Caller" value="root"/>` is denied to ruya-shell in writing: the
#      `user="ruya-shell"` policy has `deny send_destination="<name>" send_member="<method>"` AFTER its
#      last `allow send_destination="<name>"` (in dbus policy the last matching rule wins).
#      The annotation value is exactly "root" or "shell" (root and ruya-shell only, ADR-048 A12.2 point 4: no deny,
#      rule 7 keeps it off every allow-list), or an error naming the interface and member (RUY-1206): `Root`,
#      `admin` or an empty value would otherwise drop the required deny silently.
#   6. Signal followers (RUY-1275, ADR-045 amendment 2026-11-28): image/security-baseline.json "signal_followers"
#      lists every service that follows an org.ruyaos.* service's broadcasts, one entry per signal (sender unit and
#      bus name, path, interface, member, follower crate and the bus name it owns). For each entry: the sender's
#      user (its unit's User=, drop-ins included, root without one; a user unit's ConditionUser=; DynamicUser is
#      refused) owns the sender's name and may send that signal to the follower's name (the last matching rule
#      of its policies is an allow naming that destination; a service user also needs the service_signals entry,
#      root and ruya-shell send under their own whole-service allows; the member is a <signal> of the interface
#      in api/dbus/<sender's bus name>.xml, RUY-1384),
#      and the follower's user owns its name and may receive the signal from the sender's name. A scan of
#      services/*/src (every zbus `MatchRule::builder()` chain, its `.sender(...)` a literal or a const, carried
#      to every crate that has the follower as a path dependency, as ruya-profiles-follow is; ruya-profiles-client
#      only reads and has no MatchRule, so depending on it makes no follower, RUY-1437) fails when a service
#      crate follows an org.ruyaos.* name the table does not list for it, when an entry has no such MatchRule
#      (stale), when the follower's source never names the member, or when a sender cannot be read. The
#      "not_followers" paths (each with a reason) are skipped and must still skip something.
#   7. Per-method callers (RUY-1137, ADR-047): the "method_callers" table itself. Each caller has a reason and is
#      neither root nor ruya-shell; each method is exact (destination, path, interface, member) with a reason, is a
#      <method> of that interface in api/dbus/<destination>.xml that is not marked org.ruyaos.Caller (either value:
#      "root", root only, or "shell", root and ruya-shell only; ADR-048 A12.2 point 4; the lint holds no member names), or
#      a property read org.freedesktop.DBus.Properties Get/GetAll (a policy cannot narrow which property: the
#      destination's properties are audited when it is added, never Set); and some policy allows it (no stale entry).
#   8. udisks2 through polkit (RUY-56, ADR-070): what 50-ruyaos-storage.rules allows ruya-shell is exactly the list
#      image/security-baseline.json "polkit_udisks2", and the rest of that file is exactly the shape below (that user only, the
#      list is YES, every other udisks2 action NO). No other file in polkit-1/rules.d names a udisks2 action or a
#      prefix of one. Not seen: a rule elsewhere that says YES without looking at the action (vm-storage-check.sh baseline asks
#      polkit itself).
#   Every compare of a policy value (user, context, names, interface, member, send_type, receive_type) is
#   case-sensitive (-c*), as dbus-broker's: `user="Root"` is not root. A rule element is exactly `allow` or `deny`
#   (RUY-1199). The table of public doors is ordinal too: two doors differing only in case are two doors (RUY-1206).
param([string]$Root, [switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
$Repo = Split-Path -Parent $PSScriptRoot
if (-not $Root) { $Root = $Repo }
$ownerOnlyUsers = @("ruya-library", "ruya-input", "ruya-profiles", "ruya-platform", "ruya-gamedata", "ruya-saves")

# The attributes that narrow a receive rule in dbus-daemon(1): with one of them the rule matches only some signals.
# Attribute names are matched case-insensitively here and in the receive-deny check on purpose: a rule that
# spells receive_* or eavesdrop in another case is still flagged (the strict direction); every VALUE compare
# in this file is case-sensitive (-c*), because dbus-broker matches values exactly (RUY-1199).
function Get-RecvNarrowing($Rule) {
    foreach ($a in $Rule.Attributes) {
        if (($a.Name -like "receive_*" -and $a.Name -notin @("receive_sender", "receive_type")) -or $a.Name -eq "eavesdrop") { $a.Name }
    }
}

# The methods api/dbus/<name>.xml marks root only (org.ruyaos.Caller = root), and the annotations it cannot read
# (a value that is neither exactly "root" nor exactly "shell"; a "shell" method needs no ruya-shell deny):
# { Members; Problems }, both empty without that file.
function Get-RootOnlyMembers([string]$ApiDir, [string]$Name) {
    $members = @(); $problems = @()
    if ($Name -cnotmatch '^[A-Za-z0-9_.]+$') { return @{ Members = $members; Problems = $problems } }   # a wildcard or empty name (refused by rule 2)
    $xml = Join-Path $ApiDir "$Name.xml"
    if (-not (Test-Path $xml)) { return @{ Members = $members; Problems = $problems } }
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
    $settings.XmlResolver = $null
    $doc = New-Object System.Xml.XmlDocument
    $reader = [System.Xml.XmlReader]::Create($xml, $settings)
    try { $doc.Load($reader) } finally { $reader.Dispose() }
    foreach ($m in $doc.SelectNodes("//interface/method")) {
        foreach ($an in $m.SelectNodes("annotation")) {
            # The annotation NAME is matched case-insensitively (the strict direction: a marker spelled in another case is
            # still read, never skipped). Its VALUE is exactly "root" or an error: a value this lint cannot read exactly
            # (`Root`, `admin`, empty) would otherwise drop the required ruya-shell deny without a word (RUY-1206).
            if ($an.GetAttribute("name") -ne "org.ruyaos.Caller") { continue }
            $value = $an.GetAttribute("value")
            if ($value -ceq "root") { $members += $m.GetAttribute("name") }
            elseif ($value -cne "shell") { $problems += "${xml}: $($m.ParentNode.GetAttribute('name')).$($m.GetAttribute('name')) has org.ruyaos.Caller value `"$value`", which is neither exactly `"root`" nor exactly `"shell`"" }
        }
    }
    return @{ Members = $members; Problems = $problems }
}

# The table of public doors, keyed by bus name. Ordinal: a PowerShell `@{}` ignores case, so two doors that differ
# only in case would merge into one key (the later list replacing the first) and one would answer for the other;
# dbus-broker matches names exactly (RUY-1206).
function New-DoorTable { return (New-Object System.Collections.Hashtable ([StringComparer]::Ordinal)) }

# Reads the security baseline once for both readers below: @{ Json = <parsed object>; Problem = $null }, or
# @{ Json = $null; Problem = <why> } for a missing file, malformed JSON or keys that differ only in case (both
# PowerShell editions throw on those), or a root that is not a JSON object: an empty or whitespace-only file and
# `null` parse to $null, an array to object[], a scalar to a string or number, none of them with an error.
# The caller fails closed on a Problem (RUY-1207, RUY-1208).
function Read-Baseline([string]$Path) {
    if (-not (Test-Path $Path)) { return @{ Json = $null; Problem = "no $Path" } }
    $leaf = Split-Path -Leaf $Path
    # The text test makes the answer the same in Windows PowerShell 5.1 and pwsh 7: 7 enumerates a root array, so
    # `[{...}]` would parse to its one inner object. A text that starts with `{` and is malformed is still "not valid JSON".
    $text = Get-Content -Raw $Path
    if ($null -eq $text -or -not $text.Trim().StartsWith("{")) { return @{ Json = $null; Problem = "$leaf is not a JSON object" } }
    try {
        $json = $text | ConvertFrom-Json -ErrorAction Stop
    } catch {
        $why = ($_.Exception.Message -replace '\s+', ' ').Trim()
        return @{ Json = $null; Problem = "$leaf is not valid JSON: $why" }
    }
    if ($json -isnot [System.Management.Automation.PSCustomObject]) { return @{ Json = $null; Problem = "$leaf is not a JSON object" } }
    return @{ Json = $json; Problem = $null }
}

# The public doors (image/security-baseline.json "public_bus_doors"): bus name -> the interfaces a
# default-context allow may open. Each listed interface must exist in api/dbus/<name>.xml with every
# method, signal and property tagged org.ruyaos.Stability (a public element, ADR-022).
# A baseline that cannot be read is this function's one Problem (Get-ServiceSignals stays silent about it).
function Get-PublicDoors([string]$BaselinePath, [string]$ApiDir) {
    $doors = New-DoorTable; $problems = @()
    $baseline = Read-Baseline $BaselinePath
    if ($null -ne $baseline.Problem) { return @{ Doors = $doors; Problems = @($baseline.Problem) } }
    $json = $baseline.Json
    if ($null -eq $json.public_bus_doors) { return @{ Doors = $doors; Problems = $problems } }
    foreach ($p in $json.public_bus_doors.PSObject.Properties) {
        if ($p.Name -clike "_*") { continue }
        $doors[$p.Name] = @($p.Value)
        $xml = Join-Path $ApiDir "$($p.Name).xml"
        if (-not (Test-Path $xml)) { $problems += "public door $($p.Name) has no $xml"; continue }
        $settings = New-Object System.Xml.XmlReaderSettings
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
        $settings.XmlResolver = $null
        $doc = New-Object System.Xml.XmlDocument
        $reader = [System.Xml.XmlReader]::Create($xml, $settings)
        try { $doc.Load($reader) } finally { $reader.Dispose() }
        foreach ($i in $doors[$p.Name]) {
            $iface = $doc.SelectSingleNode("//interface[@name='$i']")
            if ($null -eq $iface) { $problems += "public door $($p.Name): interface $i is not in $xml"; continue }
            foreach ($el in $iface.SelectNodes("method|signal|property")) {
                if ($null -eq $el.SelectSingleNode("annotation[@name='org.ruyaos.Stability']")) {
                    $problems += "public door $($p.Name): $i.$($el.GetAttribute('name')) is not tagged org.ruyaos.Stability"
                }
            }
        }
    }
    return @{ Doors = $doors; Problems = $problems }
}

# The declared service signals (image/security-baseline.json "service_signals", RUY-1196): a list of
# {user, destination, path, interface, member}: the one signal a service user may send to another service.
function Get-ServiceSignals([string]$BaselinePath) {
    $list = @()
    $json = (Read-Baseline $BaselinePath).Json   # an unreadable baseline is already Get-PublicDoors's FAIL line
    if ($null -eq $json -or $null -eq $json.service_signals) { return $list }
    foreach ($s in @($json.service_signals)) {
        $list += @{ user = [string]$s.user; destination = [string]$s.destination; path = [string]$s.path; interface = [string]$s.interface; member = [string]$s.member; reason = [string]$s.reason }
    }
    return $list
}

# The per-method callers (image/security-baseline.json "method_callers", ADR-029, ADR-047, RUY-1137): @{ Callers =
# user -> list of {destination, path, interface, member, reason}; Problems }. Ordinal keys: dbus-broker matches a
# user name exactly. Each caller needs a reason; a caller with no method yet (ruya-link) has an empty list.
function Get-MethodCallers([string]$BaselinePath) {
    $callers = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal); $problems = @()
    $json = (Read-Baseline $BaselinePath).Json   # an unreadable baseline is already Get-PublicDoors's FAIL line
    if ($null -eq $json) { return @{ Callers = $callers; Problems = $problems } }
    if ($null -eq $json.method_callers) { return @{ Callers = $callers; Problems = @("security-baseline.json has no method_callers table") } }
    foreach ($p in $json.method_callers.PSObject.Properties) {
        if ($p.Name -clike "_*") { continue }
        if ([string]::IsNullOrWhiteSpace([string]$p.Value.reason)) { $problems += "method_callers $($p.Name): no reason" }
        $list = @()
        foreach ($m in @($p.Value.methods)) {
            if ($null -eq $m) { continue }
            $list += @{ destination = [string]$m.destination; path = [string]$m.path; interface = [string]$m.interface; member = [string]$m.member; reason = [string]$m.reason }
        }
        $callers[$p.Name] = $list
    }
    return @{ Callers = $callers; Problems = $problems }
}

# The standard D-Bus methods a caller may be allowed (the D-Bus specification): reading properties. A bus policy
# cannot narrow which property is read, so an entry of them is a read of every property of the destination's
# object (RUY-1137: the lead audits them); Set is never one.
$standardMethods = @{ "org.freedesktop.DBus.Properties" = @("Get", "GetAll") }

# Why a "method_callers" entry is refused (rule 7), or nothing: exact fields and a reason, a method of that interface
# in api/dbus/<destination>.xml (or a standard read of $standardMethods), and never one marked org.ruyaos.Caller
# ("root" or "shell").
function Test-MethodCallerList($Callers, [string]$ApiDir) {
    foreach ($user in @($Callers.Keys | Sort-Object)) {
        if ($user -cin @("root", "ruya-shell")) { "method_callers ${user}: root and ruya-shell call whole services, never under a per-method allow-list" }
        foreach ($m in @($Callers[$user])) {
            $who = "method_callers $user -> $($m.destination) $($m.interface).$($m.member)"
            $exact = $true
            foreach ($k in "destination", "path", "interface", "member") {
                if ([string]::IsNullOrWhiteSpace($m[$k]) -or $m[$k].Contains("*")) { "${who}: $k must be exact, not empty or a wildcard"; $exact = $false }
            }
            if ([string]::IsNullOrWhiteSpace($m.reason)) { "${who}: no reason" }
            if (-not $exact) { continue }
            if ($standardMethods.Keys -ccontains $m.interface) {
                if (@($standardMethods[$m.interface]) -cnotcontains $m.member) { "${who}: $($m.member) is not a read of that standard interface (only $(@($standardMethods[$m.interface]) -join ', '))" }
                continue
            }
            if ($m.destination -cnotmatch '^[A-Za-z0-9_.]+$' -or $m.interface -cnotmatch '^[A-Za-z0-9_.]+$' -or $m.member -cnotmatch '^[A-Za-z0-9_]+$') { "${who}: not an exact bus name, interface and member"; continue }
            $xml = Join-Path $ApiDir "$($m.destination).xml"
            if (-not (Test-Path $xml)) { "${who}: there is no $xml"; continue }
            $settings = New-Object System.Xml.XmlReaderSettings
            $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
            $settings.XmlResolver = $null
            $doc = New-Object System.Xml.XmlDocument
            $reader = [System.Xml.XmlReader]::Create($xml, $settings)
            try { $doc.Load($reader) } finally { $reader.Dispose() }
            $node = $doc.SelectSingleNode("//interface[@name='$($m.interface)']/method[@name='$($m.member)']")
            if ($null -eq $node) { "${who}: $($m.member) is not a <method> of $($m.interface) in $xml"; continue }
            foreach ($an in $node.SelectNodes("annotation")) {
                if ($an.GetAttribute("name") -eq "org.ruyaos.Caller") { "${who}: $($m.member) is marked org.ruyaos.Caller `"$($an.GetAttribute('value'))`" (root, or root and ruya-shell, only), never on an allow-list" }
            }
        }
    }
}

# Why a per-method caller's send allow is refused (rule 2), or nothing when it is a declared method: exactly
# send_destination, send_type="method_call", send_path, send_interface and send_member, all exact, equal to an entry
# of that user. A matched entry is recorded in $Seen ("user|destination|path|interface|member") for rule 7's stale check.
function Test-MethodCallAllow($Rule, [string]$User, $Callers, $Seen) {
    $r = Read-ExactRule $Rule "send" "method_call" "may only call a declared method" "call a method"
    if ($r.Problem) { return $r.Problem }
    $declared = @(@($Callers[$User]) | Where-Object { $null -ne $_ -and $_.destination -ceq $r.Name -and $_.path -ceq $r.Path -and $_.interface -ceq $r.Interface -and $_.member -ceq $r.Member })
    if ($declared.Count -eq 0) { return "calls $($r.Name) $($r.Interface).$($r.Member), which security-baseline.json method_callers does not declare for $User" }
    [void]$Seen.Add("$User|$($r.Name)|$($r.Path)|$($r.Interface)|$($r.Member)")
    return $null
}

# One send or receive rule of exactly five attributes, the way rule 2 allows a service user's signal, a caller's
# method and a follower's receive: the bus name (send_destination or receive_sender), <kind>_type equal to $Type,
# <kind>_path, <kind>_interface and <kind>_member, every value exact (no wildcard, none empty), nothing else.
# @{ Problem = why not ($Shape and $Verb word it); Name; Path; Interface; Member }. Compares are case-sensitive (-c*):
# dbus-broker matches names and types exactly.
function Read-ExactRule($Rule, [string]$Kind, [string]$Type, [string]$Shape, [string]$Verb) {
    $nameAttr = if ($Kind -ceq "send") { "send_destination" } else { "receive_sender" }
    $want = @($nameAttr, "${Kind}_type", "${Kind}_path", "${Kind}_interface", "${Kind}_member")
    $attrs = (@($Rule.Attributes | ForEach-Object { $_.Name } | Sort-Object)) -join ","
    if ($attrs -cne ((@($want | Sort-Object)) -join ",")) { return @{ Problem = "$Shape ($($want -join ', ') and nothing else)" } }
    if ($Rule.GetAttribute("${Kind}_type") -cne $Type) { return @{ Problem = "may only ${Verb}: ${Kind}_type must be `"$Type`"" } }
    foreach ($a in $want) {
        if ($a -ceq "${Kind}_type") { continue }
        $v = $Rule.GetAttribute($a)
        if ([string]::IsNullOrWhiteSpace($v) -or $v.Contains("*")) { return @{ Problem = "needs an exact $a, not empty or a wildcard" } }
    }
    return @{ Problem = $null; Name = $Rule.GetAttribute($nameAttr); Path = $Rule.GetAttribute("${Kind}_path"); Interface = $Rule.GetAttribute("${Kind}_interface"); Member = $Rule.GetAttribute("${Kind}_member") }
}

# The signals each non-root follower's user receives (rule 6's table, its follower units' users): a list of
# {user, sender, path, interface, member}. Rule 2 lets a service user or a caller receive exactly these and nothing
# else; a follower whose unit cannot be read is rule 6's FAIL and gives nothing here.
function Get-FollowerReceives([string]$Root, $Table) {
    $list = @()
    $rootfs = Join-Path $Root "image/rootfs"
    foreach ($e in @($Table.Followers)) {
        if ($null -eq $e -or [string]::IsNullOrWhiteSpace($e.follower)) { continue }
        $u = Get-UnitUser $rootfs "$($e.follower).service"
        if ($u.Problem -or $u.User -cin @("root", "ruya-shell")) { continue }
        $list += @{ user = $u.User; sender = $e.name; path = $e.path; interface = $e.interface; member = $e.member }
    }
    return $list
}

# Why a service user's or caller's receive allow is refused (rule 2), or nothing when it is a signal its unit follows
# (signal_followers): exactly receive_sender, receive_type="signal", receive_path, receive_interface and
# receive_member, all exact, equal to a follower receive of that user.
function Test-FollowerReceiveAllow($Rule, [string]$User, $Receives) {
    $r = Read-ExactRule $Rule "receive" "signal" "may only receive a followed signal" "receive a signal"
    if ($r.Problem) { return $r.Problem }
    $listed = @(@($Receives) | Where-Object { $null -ne $_ -and $_.user -ceq $User -and $_.sender -ceq $r.Name -and $_.path -ceq $r.Path -and $_.interface -ceq $r.Interface -and $_.member -ceq $r.Member })
    if ($listed.Count -eq 0) { return "receives $($r.Name) $($r.Interface).$($r.Member), which security-baseline.json signal_followers does not list for a unit of $User" }
    return $null
}

# Why a "service_signals" entry itself is refused: an empty field or a wildcard, or no reason (every baseline entry has one).
function Test-ServiceSignalList($Signals) {
    foreach ($s in $Signals) {
        $who = "service_signals $($s.user) -> $($s.destination) $($s.interface).$($s.member)"
        foreach ($k in "user", "destination", "path", "interface", "member") {
            if ([string]::IsNullOrWhiteSpace($s[$k]) -or $s[$k].Contains("*")) { "${who}: $k must be exact, not empty or a wildcard" }
        }
        if ([string]::IsNullOrWhiteSpace($s.reason)) { "${who}: no reason" }
    }
}

# Why a service user's allow is refused, or nothing when it is a declared service signal (rule 2).
function Test-ServiceSignalAllow($Rule, [string]$User, $Signals, [string]$ApiDir) {
    $r = Read-ExactRule $Rule "send" "signal" "may only allow own or a declared signal" "send a signal"
    if ($r.Problem) { return $r.Problem }
    $declared = @($Signals | Where-Object { $_.user -ceq $User -and $_.destination -ceq $r.Name -and $_.path -ceq $r.Path -and $_.interface -ceq $r.Interface -and $_.member -ceq $r.Member })
    if ($declared.Count -eq 0) { return "is not declared in security-baseline.json service_signals" }
    return (Test-ContractSignal $ApiDir $r.Interface $r.Member)
}

# The signals of the D-Bus standard interfaces a service emits without a contract of ours (the D-Bus
# specification): a property change. Nothing else of org.freedesktop.DBus.* is a signal a service sends.
$standardSignals = @{ "org.freedesktop.DBus.Properties" = @("PropertiesChanged") }

# Why `<interface>.<member>` is not a signal a service may be allowed to send or followed by, or nothing:
# a <signal> of that interface in api/dbus/<File>.xml (the interface's own name unless the caller knows the
# sender's bus name, whose contract file also holds its other interfaces, as Devices1's holds Devices1.Storage),
# or a standard signal ($standardSignals).
function Test-ContractSignal([string]$ApiDir, [string]$Interface, [string]$Member, [string]$File = $Interface) {
    if ($standardSignals.Keys -ccontains $Interface) {
        if (@($standardSignals[$Interface]) -cnotcontains $Member) { return "sends $Interface.$Member, which is not a signal of that standard interface (only $(@($standardSignals[$Interface]) -join ', '))" }
        return $null
    }
    if ($Interface -cnotmatch '^[A-Za-z0-9_.]+$' -or $Member -cnotmatch '^[A-Za-z0-9_]+$') { return "sends `"$Interface.$Member`", which is not an exact interface and member name" }
    $xml = Join-Path $ApiDir "$File.xml"
    if (-not (Test-Path $xml)) { return "sends $Interface.$Member, but there is no $xml" }
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
    $settings.XmlResolver = $null
    $doc = New-Object System.Xml.XmlDocument
    $reader = [System.Xml.XmlReader]::Create($xml, $settings)
    try { $doc.Load($reader) } finally { $reader.Dispose() }
    if ($null -eq $doc.SelectSingleNode("//interface[@name='$Interface']/signal[@name='$Member']")) { return "sends $Member, which is not a <signal> of $Interface in $xml" }
    return $null
}

# Why a default-context allow is refused, or nothing when it is a public door's allow: exactly
# send_destination + send_interface (+ send_type="method_call"), or receive_sender + receive_interface +
# receive_type="signal", for a listed name and interface, after that name's deny in the same policy.
function Test-DoorAllow($Rule, $Doors, $DeniedNames, $DeniedRecv) {
    $attrs = @($Rule.Attributes | ForEach-Object { $_.Name } | Sort-Object)
    if ($Rule.HasAttribute("send_destination")) {
        $name = $Rule.GetAttribute("send_destination"); $iface = $Rule.GetAttribute("send_interface")
        $shape = (($attrs -join ",") -ceq "send_destination,send_interface,send_type" -and $Rule.GetAttribute("send_type") -ceq "method_call")
        $denied = $DeniedNames.Contains($name)
    } elseif ($Rule.HasAttribute("receive_sender")) {
        $name = $Rule.GetAttribute("receive_sender"); $iface = $Rule.GetAttribute("receive_interface")
        $shape = (($attrs -join ",") -ceq "receive_interface,receive_sender,receive_type" -and $Rule.GetAttribute("receive_type") -ceq "signal")
        $denied = $DeniedRecv.Contains($name)
    } else { return "is not a public door's send or receive" }
    # Compare the door names (the keys) with -ccontains whatever table the caller built (New-DoorTable is ordinal).
    if (@($Doors.Keys) -cnotcontains $name) { return "is for $name, which is not a public door (security-baseline.json public_bus_doors)" }
    if (-not $shape) { return "is not exactly a door's shape (send_destination + send_interface + send_type=method_call, or receive_sender + receive_interface + receive_type=signal)" }
    if (@($Doors[$name]) -cnotcontains $iface) { return "opens $iface, which is not a public interface of $name" }
    if (-not $denied) { return "comes before the default deny of $name (the last matching rule wins: the allow must follow it)" }
    return $null
}

function Test-BusPolicyFile([string]$Path, [string]$ApiDir, $Doors, $Signals, $Callers, $Receives, $Seen) {
    $errs = New-Object System.Collections.Generic.List[string]
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
    $settings.XmlResolver = $null
    $doc = New-Object System.Xml.XmlDocument
    try {
        $reader = [System.Xml.XmlReader]::Create($Path, $settings)
        try { $doc.Load($reader) } finally { $reader.Dispose() }
    } catch { return @("not valid XML: $($_.Exception.Message)") }

    $allowedNames = New-Object System.Collections.Generic.HashSet[string]
    $deniedNames = New-Object System.Collections.Generic.HashSet[string]
    $deniedOwn = New-Object System.Collections.Generic.HashSet[string]
    $deniedRecv = New-Object System.Collections.Generic.HashSet[string]
    $allowedRecv = New-Object System.Collections.Generic.HashSet[string]   # "<user>|<name>"
    foreach ($p in $doc.SelectNodes("//policy")) {
        $ctx = $p.GetAttribute("context"); $user = $p.GetAttribute("user")
        $rules = @($p.ChildNodes | Where-Object { $_.NodeType -eq "Element" })
        # A rule element is exactly allow or deny: the compares below are case-sensitive, so `<Allow .../>` would
        # otherwise be neither and slip past every check (dbus-broker does not know it either).
        foreach ($r in $rules) {
            if ($r.LocalName -cnotin @("allow", "deny")) { $errs.Add("a policy rule must be exactly allow or deny ($($r.OuterXml))") }
        }
        if ($ctx -ceq "default") {
            foreach ($r in $rules) {
                if ($r.LocalName -ceq "allow") {
                    $why = Test-DoorAllow $r $Doors $deniedNames $deniedRecv
                    if ($why) { $errs.Add("default context has an allow that $why ($($r.OuterXml))") }
                }
                elseif ($r.LocalName -ceq "deny" -and $r.HasAttribute("send_destination")) { [void]$deniedNames.Add($r.GetAttribute("send_destination")) }
                elseif ($r.LocalName -ceq "deny" -and $r.HasAttribute("own")) { [void]$deniedOwn.Add($r.GetAttribute("own")) }
                elseif ($r.LocalName -ceq "deny" -and $r.HasAttribute("receive_sender")) {
                    $narrow = @(Get-RecvNarrowing $r)
                    if ($narrow.Count -gt 0) { $errs.Add("a narrowed receive deny does not close the default: it also names $($narrow -join ', ') ($($r.OuterXml))") }
                    elseif ($r.GetAttribute("receive_type") -ceq "signal") { [void]$deniedRecv.Add($r.GetAttribute("receive_sender")) }
                    else { $errs.Add("a receive deny must name receive_type=signal ($($r.OuterXml))") }
                }
            }
            continue
        }
        $isCaller = @($Callers.Keys) -ccontains $user
        if ($ctx -or ($user -cnotin @("root", "ruya-shell") -and $user -cnotin $ownerOnlyUsers -and -not $isCaller)) {
            $errs.Add("policy kind not allowed: $($p.OuterXml.Substring(0, [Math]::Min(60, $p.OuterXml.Length)))")
            continue
        }
        foreach ($r in $rules) {
            if ($r.LocalName -ceq "deny" -and $user -cin @("root", "ruya-shell") -and (@($r.Attributes | Where-Object { $_.Name -like "receive_*" }).Count -gt 0)) {
                $errs.Add("a receive deny in the $user policy would cut it off from the service's signals ($($r.OuterXml))")
            }
            if ($r.LocalName -cne "allow") { continue }
            foreach ($a in "own", "send_destination") { if ($r.HasAttribute($a)) { [void]$allowedNames.Add($r.GetAttribute($a)) } }
            if ($r.HasAttribute("receive_sender") -and $user -cin @("root", "ruya-shell")) {
                if ($r.GetAttribute("receive_type") -ceq "signal") { [void]$allowedRecv.Add("$user|$($r.GetAttribute('receive_sender'))") }
                else { $errs.Add("a receive allow must name receive_type=signal ($($r.OuterXml))") }
            }
            if ($user -cin @("root", "ruya-shell")) { continue }
            # A service user (owns its name, sends declared signals) or a per-method caller (calls declared methods),
            # or both (ruya-platform, ADR-047); either receives only the signals its unit follows (rule 6's table).
            $owner = $user -cin $ownerOnlyUsers
            $why = $null
            if ($r.HasAttribute("own")) {
                if (-not $owner) { $why = "may not own a name (not a service user)" }
                elseif ($r.Attributes.Count -ne 1) { $why = "may only allow own" }
            } elseif (@($r.Attributes | Where-Object { $_.Name -like "receive_*" -or $_.Name -eq "eavesdrop" }).Count -gt 0) {
                $why = Test-FollowerReceiveAllow $r $user $Receives
            } elseif ($owner -and -not ($isCaller -and $r.GetAttribute("send_type") -ceq "method_call")) {
                $why = Test-ServiceSignalAllow $r $user $Signals $ApiDir
            } elseif ($isCaller) {
                $why = Test-MethodCallAllow $r $user $Callers $Seen
            }
            if ($why) { $errs.Add("$user $why ($($r.OuterXml))") }
        }
    }
    foreach ($n in $allowedNames) {
        if (-not $deniedNames.Contains($n)) { $errs.Add("no default-context deny send_destination for $n") }
        if (-not $deniedOwn.Contains($n)) { $errs.Add("no default-context deny own for $n") }
        if (-not $deniedRecv.Contains($n)) { $errs.Add("no default-context deny receive_sender (receive_type signal) for $n") }
        foreach ($u in "root", "ruya-shell") {
            if (-not $allowedRecv.Contains("$u|$n")) { $errs.Add("$u has no allow receive_sender (receive_type signal) for $n") }
        }
    }
    # Rule 5: every root-only member of a name the file allows is denied to ruya-shell after its allow.
    $shellRules = @()
    foreach ($p in $doc.SelectNodes("//policy")) {
        if ($p.GetAttribute("user") -ceq "ruya-shell") { $shellRules += @($p.ChildNodes | Where-Object { $_.NodeType -eq "Element" }) }
    }
    foreach ($n in $allowedNames) {
        $callers = Get-RootOnlyMembers $ApiDir $n
        foreach ($why in $callers.Problems) { $errs.Add($why) }
        foreach ($member in $callers.Members) {
            $lastAllow = -1; $deny = -1
            for ($i = 0; $i -lt $shellRules.Count; $i++) {
                $r = $shellRules[$i]
                if ($r.GetAttribute("send_destination") -cne $n) { continue }
                if ($r.LocalName -ceq "allow") { $lastAllow = $i }
                elseif ($r.LocalName -ceq "deny" -and $r.GetAttribute("send_member") -ceq $member) { $deny = $i }
            }
            if ($deny -lt 0) { $errs.Add("$n.$member is root only (org.ruyaos.Caller) but ruya-shell has no deny send_member=`"$member`"") }
            elseif ($deny -lt $lastAllow) { $errs.Add("the ruya-shell deny of $n.$member comes before an allow of $n, which wins") }
        }
    }
    if ($allowedNames.Count -eq 0 -and $deniedNames.Count -eq 0) { $errs.Add("no policy rules found") }
    return $errs
}

function Test-BusPolicies([string]$Dir, [string]$ApiDir, $Doors, $Signals, $Callers, $Receives) {
    $files = @(Get-ChildItem -Path $Dir -Filter "*.conf" -File -ErrorAction SilentlyContinue)
    if ($files.Count -eq 0) { Write-Host "FAIL: no policy files in $Dir"; return 1 }
    $bad = 0
    $seen = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::Ordinal)
    foreach ($f in $files) {
        $e = @(Test-BusPolicyFile $f.FullName $ApiDir $Doors $Signals $Callers $Receives $seen)
        foreach ($m in $e) { Write-Host "FAIL: $($f.Name): $m"; $bad++ }
    }
    # Rule 7: the table says what the policies allow, no more (above) and no less: a declared method no policy allows is stale.
    foreach ($user in @($Callers.Keys | Sort-Object)) {
        foreach ($m in @($Callers[$user])) {
            if ($null -eq $m) { continue }
            if (-not $seen.Contains("$user|$($m.destination)|$($m.path)|$($m.interface)|$($m.member)")) {
                Write-Host "FAIL: method_callers $user -> $($m.destination) $($m.interface).$($m.member) has no allow in any policy (a stale entry)"; $bad++
            }
        }
    }
    return $bad
}

# ---- Rule 6: signal followers (RUY-1275, ADR-045 amendment 2026-11-28) ----

# Rule 8. $Listed: the baseline's actions, or $null without the table.
function Test-UdisksRules([string]$Dir, $Listed) {
    $name = "50-ruyaos-storage.rules"; $udisks = "org.freedesktop.udisks2."
    if ($null -eq $Listed) { return "security-baseline.json has no polkit_udisks2 list" }
    if (-not (Test-Path (Join-Path $Dir $name))) { return "no $name" }
    foreach ($file in Get-ChildItem $Dir -File) {
        $code = [IO.File]::ReadAllText($file.FullName) -replace '(?m)//.*$', ''
        $strings = @([regex]::Matches($code, '"([^"]*)"|''([^'']*)''') | ForEach-Object { $_.Groups[1].Value + $_.Groups[2].Value })
        if ($file.Name -cne $name) {
            foreach ($s in $strings) {
                if ($s -clike "$udisks*" -or ($s -clike "org.*" -and $udisks.StartsWith($s, [StringComparison]::Ordinal))) { "$($file.Name): '$s' covers a udisks2 action; those are only in $name" }
            }
            continue
        }
        $shape = 'polkit.addRule(function(action,subject){if(subject.user!=="ruya-shell")returnpolkit.Result.NOT_HANDLED;varallowed=[LIST];' +
            'if(allowed.indexOf(action.id)>=0)returnpolkit.Result.YES;if(action.id.indexOf("org.freedesktop.udisks2.")===0)returnpolkit.Result.NO;returnpolkit.Result.NOT_HANDLED;});'
        $flat = $code -creplace '\s', ''
        $list = [regex]::Match($flat, '\[([^\]]*)\]').Groups[1].Value
        if ($flat -cne $shape.Replace("LIST", $list)) { "${name}: not the one shape this lint can read (rule 8)"; continue }
        $allowed = @([regex]::Matches($list, '"([^"]*)"') | ForEach-Object { $_.Groups[1].Value })
        if ((($allowed | ForEach-Object { "`"$_`"" }) -join ",") -cne $list) { "${name}: the list is not plain strings" }
        foreach ($a in $allowed) { if ($Listed -cnotcontains $a) { "${name}: allows ruya-shell $a, which security-baseline.json polkit_udisks2 does not list" } }
        foreach ($a in $Listed) { if ($allowed -cnotcontains $a) { "${name}: does not allow $a, which security-baseline.json polkit_udisks2 lists" } }
    }
}

# The followers table (image/security-baseline.json "signal_followers"): { Followers; NotFollowers; Problem }.
# A baseline without the table is a Problem: the scan below would then refuse every follower anyway, but says why once.
function Get-SignalFollowers([string]$BaselinePath) {
    $out = @{ Followers = @(); NotFollowers = @(); Problem = $null }
    $json = (Read-Baseline $BaselinePath).Json   # an unreadable baseline is already Get-PublicDoors's FAIL line
    if ($null -eq $json) { return $out }
    if ($null -eq $json.signal_followers) { $out.Problem = "security-baseline.json has no signal_followers table"; return $out }
    foreach ($f in @($json.signal_followers.followers)) {
        if ($null -eq $f) { continue }
        $e = @{}
        foreach ($k in "sender", "name", "path", "interface", "member", "follower", "follower_name", "reason") { $e[$k] = [string]$f.$k }
        $out.Followers += $e
    }
    foreach ($n in @($json.signal_followers.not_followers)) {
        if ($null -ne $n) { $out.NotFollowers += @{ path = [string]$n.path; reason = [string]$n.reason } }
    }
    return $out
}

# The user a unit runs as: @{ User; Problem }. A system unit: the last User= of its [Service] (the unit, then its
# <unit>.d/*.conf drop-ins in name order), root without one; DynamicUser= is refused (no fixed name a policy could
# list). A user unit runs as the user of its manager: its [Unit] ConditionUser=, which must name one user.
function Get-UnitUser([string]$Rootfs, [string]$Unit) {
    $sys = Join-Path $Rootfs "usr/lib/systemd/system/$Unit"; $usr = Join-Path $Rootfs "usr/lib/systemd/user/$Unit"
    $hasSys = Test-Path -LiteralPath $sys -PathType Leaf; $hasUsr = Test-Path -LiteralPath $usr -PathType Leaf
    if ($hasSys -and $hasUsr) { return @{ User = $null; Problem = "$Unit is both a system and a user unit" } }
    if (-not ($hasSys -or $hasUsr)) { return @{ User = $null; Problem = "there is no unit $Unit (usr/lib/systemd/system or user)" } }
    $file = if ($hasSys) { $sys } else { $usr }
    $files = @($file) + @(Get-ChildItem -LiteralPath "$file.d" -Filter "*.conf" -File -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { $_.FullName })
    $user = ""; $cond = ""; $dynamic = $false
    foreach ($f in $files) {
        $section = ""
        foreach ($line in [IO.File]::ReadAllLines($f)) {
            $t = $line.Trim()
            if ($t -cmatch '^\[(.+)\]$') { $section = $Matches[1]; continue }
            if ($section -ceq "Service" -and $t -cmatch '^User=(.*)$') { $user = $Matches[1].Trim() }
            elseif ($section -ceq "Service" -and $t -cmatch '^DynamicUser=(.*)$') { $dynamic = ($Matches[1].Trim() -in @("yes", "true", "on", "1")) }
            elseif ($section -ceq "Unit" -and $t -cmatch '^ConditionUser=(.*)$') { $cond = $Matches[1].Trim() }
        }
    }
    if ($hasUsr) {
        if ($cond -cnotmatch '^[a-z_][a-z0-9_-]*$') { return @{ User = $null; Problem = "the user unit $Unit names no one user in ConditionUser= (`"$cond`")" } }
        return @{ User = $cond; Problem = $null }
    }
    if ($dynamic) { return @{ User = $null; Problem = "$Unit has DynamicUser=: no fixed user a bus policy could name" } }
    if ($user -ceq "") { return @{ User = "root"; Problem = $null } }
    return @{ User = $user; Problem = $null }
}

# The bus policy files of a directory, parsed, in the order dbus-broker reads them (by name).
function Read-PolicyDocs([string]$Dir) {
    $docs = @()
    foreach ($f in @(Get-ChildItem -Path $Dir -Filter "*.conf" -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $settings = New-Object System.Xml.XmlReaderSettings
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
        $settings.XmlResolver = $null
        $doc = New-Object System.Xml.XmlDocument
        try {
            $reader = [System.Xml.XmlReader]::Create($f.FullName, $settings)
            try { $doc.Load($reader) } finally { $reader.Dispose() }
        } catch { continue }   # rules 1-5 already report an unreadable file
        $docs += @{ Name = $f.Name; Doc = $doc }
    }
    return $docs
}

# Every rule of the `user="<User>"` policies of all files, in order (dbus-broker merges them; the last match wins).
# A list, returned whole (`,`): assign it and loop over it.
function Get-UserRules($Docs, [string]$User) {
    $list = New-Object System.Collections.Generic.List[System.Xml.XmlElement]
    foreach ($d in $Docs) {
        foreach ($p in $d.Doc.SelectNodes("//policy")) {
            if ($p.HasAttribute("context") -or $p.GetAttribute("user") -cne $User) { continue }
            foreach ($r in $p.ChildNodes) { if ($r.NodeType -eq "Element") { $list.Add($r) } }
        }
    }
    return , $list
}

# Whether one policy rule matches a message with the given attribute values ($Want: name -> value) of one kind
# (send_ or receive_). An allow matches only with attributes of that kind it fully knows, each equal to the
# message's (an unknown one narrows it in a way this lint cannot vouch for); a deny matches whenever none of
# its attributes of that kind differs (an unknown one counts as matching: the strict direction). A rule of the
# other kind, or an own rule, never matches.
function Test-RuleMatches($Rule, [string]$Kind, $Want) {
    $mine = @($Rule.Attributes | Where-Object { $_.Name -clike "$Kind*" })
    if ($mine.Count -eq 0 -or $mine.Count -ne @($Rule.Attributes).Count) { return $false }
    foreach ($a in $mine) {
        if ($Want.Contains($a.Name)) { if ($a.Value -cne $Want[$a.Name]) { return $false } }
        elseif ($Rule.LocalName -ceq "allow") { return $false }
    }
    return $true
}

# Why `<User>` may not do what $Want describes (the last matching rule of its policies is not an allow), or nothing.
# An allow must name the bus name ($Key: send_destination or receive_sender), never stand for every name.
function Test-UserMay($Docs, [string]$User, [string]$Kind, [string]$Key, $Want) {
    $last = $null
    $rules = Get-UserRules $Docs $User
    foreach ($r in $rules) {
        if (-not (Test-RuleMatches $r $Kind $Want)) { continue }
        if ($r.LocalName -ceq "allow" -and -not $r.HasAttribute($Key)) { continue }
        $last = $r
    }
    if ($null -eq $last) { return "has no allow" }
    if ($last.LocalName -cne "allow") { return "is denied by $($last.OuterXml)" }
    return $null
}

# The org.ruyaos.* bus names each crate of services/ follows by a zbus MatchRule (`.sender(...)` of a
# `MatchRule::builder()` chain): @{ Crates = name -> @{ Own; Deps; Text; HasUnit }; Problems }. A sender is a
# string literal or a `const NAME: &str = "...";` of the crate or a path dependency; anything else is a Problem
# (the scan fails closed), and so is a chain without a sender. Source under a not_followers path is skipped.
function Get-FollowedSenders([string]$Root, $NotFollowers) {
    $services = Join-Path $Root "services"; $rootfs = Join-Path $Root "image/rootfs"
    $crates = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal); $problems = @()
    $skip = @($NotFollowers | Where-Object { $null -ne $_ -and $_.path } | ForEach-Object { $_.path.TrimEnd('/') + "/" })
    $used = @{}
    foreach ($dir in @(Get-ChildItem -Path $services -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $toml = Join-Path $dir.FullName "Cargo.toml"
        if (-not (Test-Path -LiteralPath $toml)) { continue }
        $deps = @(); $section = ""
        foreach ($line in [IO.File]::ReadAllLines($toml)) {
            $t = $line.Trim()
            if ($t -cmatch '^\[(.+)\]$') { $section = $Matches[1]; continue }
            if ($section -cmatch '^(target\..+\.)?dependencies$' -and $t -cmatch '^[A-Za-z0-9_-]+\s*=\s*\{.*\bpath\s*=\s*"([^"]+)"') {
                $deps += (Split-Path -Leaf ($Matches[1].TrimEnd('/')))
            }
        }
        $text = New-Object System.Text.StringBuilder
        $chains = @()
        $src = Join-Path $dir.FullName "src"
        foreach ($f in @(Get-ChildItem -Path $src -Recurse -Filter "*.rs" -File -ErrorAction SilentlyContinue | Sort-Object FullName)) {
            $rel = "services/" + $dir.Name + "/" + $f.FullName.Substring($dir.FullName.Length + 1).Replace('\', '/')
            $hit = @($skip | Where-Object { $rel.StartsWith($_, [StringComparison]::Ordinal) })
            if ($hit.Count -gt 0) { foreach ($h in $hit) { $used[$h] = $true }; continue }
            $body = [IO.File]::ReadAllText($f.FullName)
            [void]$text.Append($body).Append("`n")
            foreach ($m in [regex]::Matches($body, 'MatchRule::builder\(\)(.*?)\.build\(\)', [Text.RegularExpressions.RegexOptions]::Singleline)) {
                $s = [regex]::Match($m.Groups[1].Value, '\.sender\(\s*(.*?)\s*\)(?=\s*(?:[?.;)]|$))', [Text.RegularExpressions.RegexOptions]::Singleline)
                if (-not $s.Success) { $problems += "${rel}: a MatchRule without a .sender(...): the scan cannot tell whom it follows"; continue }
                $chains += @{ File = $rel; Arg = $s.Groups[1].Value }
            }
        }
        $unit = "$($dir.Name).service"
        $hasUnit = (Test-Path -LiteralPath (Join-Path $rootfs "usr/lib/systemd/system/$unit")) -or (Test-Path -LiteralPath (Join-Path $rootfs "usr/lib/systemd/user/$unit"))
        $crates[$dir.Name] = @{ Own = @(); Deps = $deps; Text = $text.ToString(); Chains = $chains; HasUnit = $hasUnit }
    }
    foreach ($s in $skip) { if (-not $used.Contains($s)) { $problems += "signal_followers not_followers $($s.TrimEnd('/')) skips no source: remove it" } }
    # The crates a crate reaches through its path dependencies, itself first.
    $reach = {
        param($name)
        $seen = New-Object System.Collections.Generic.List[string]; $todo = @($name)
        while ($todo.Count -gt 0) {
            $c = $todo[0]; $todo = @($todo | Select-Object -Skip 1)
            if ($seen.Contains($c) -or -not $crates.Contains($c)) { continue }
            $seen.Add($c); $todo += @($crates[$c].Deps)
        }
        return , $seen
    }.GetNewClosure()
    foreach ($name in @($crates.Keys)) {
        $consts = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal)
        foreach ($c in (& $reach $name)) {
            foreach ($m in [regex]::Matches($crates[$c].Text, '\bconst\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*&(?:''static\s+)?str\s*=\s*"([^"]*)"\s*;')) {
                $k = $m.Groups[1].Value
                if (-not $consts.Contains($k)) { $consts[$k] = @() }
                if ($consts[$k] -cnotcontains $m.Groups[2].Value) { $consts[$k] += $m.Groups[2].Value }
            }
        }
        foreach ($ch in $crates[$name].Chains) {
            $arg = $ch.Arg
            if ($arg -cmatch '^"([^"]*)"$') { $sender = $Matches[1] }
            elseif ($arg -cmatch '^(?:[A-Za-z_][A-Za-z0-9_]*::)*([A-Za-z_][A-Za-z0-9_]*)$') {
                $ident = $Matches[1]
                $values = @(if ($consts.Contains($ident)) { $consts[$ident] })
                if ($values.Count -ne 1) { $problems += "$($ch.File): MatchRule sender $arg is not one const &str of the crate or its path dependencies ($($values.Count) found)"; continue }
                $sender = $values[0]
            } else { $problems += "$($ch.File): MatchRule sender $arg is neither a string literal nor a const name"; continue }
            if ($sender -clike "org.ruyaos.*" -and $crates[$name].Own -cnotcontains $sender) { $crates[$name].Own += $sender }
        }
    }
    return @{ Crates = $crates; Problems = $problems; Reach = $reach }
}

# Rule 6: every follower in the table may receive its signal, and the table holds every follower the scan finds.
function Test-SignalFollowers([string]$Root, $Table, $Signals, [string]$ApiDir) {
    $errs = New-Object System.Collections.Generic.List[string]
    if ($Table.Problem) { $errs.Add($Table.Problem); return $errs }
    $rootfs = Join-Path $Root "image/rootfs"
    $docs = @(Read-PolicyDocs (Join-Path $rootfs "usr/share/dbus-1/system.d"))
    foreach ($n in $Table.NotFollowers) {
        if ([string]::IsNullOrWhiteSpace($n.path) -or $n.path.Contains("*") -or [string]::IsNullOrWhiteSpace($n.reason)) { $errs.Add("signal_followers not_followers `"$($n.path)`" needs an exact path and a reason") }
    }
    $scan = Get-FollowedSenders $Root $Table.NotFollowers
    foreach ($p in $scan.Problems) { $errs.Add($p) }
    $crates = $scan.Crates
    # What each crate follows, its own and its path dependencies', and the source text that does it.
    $follows = @{}; $texts = @{}
    foreach ($name in @($crates.Keys)) {
        $set = @(); $text = ""
        foreach ($c in (& $scan.Reach $name)) {
            foreach ($s in $crates[$c].Own) { if ($set -cnotcontains $s) { $set += $s } }
            $text += $crates[$c].Text
        }
        $follows[$name] = $set; $texts[$name] = $text
    }
    foreach ($e in $Table.Followers) {
        $who = "signal_followers $($e.follower) <- $($e.name) $($e.interface).$($e.member)"
        $exact = $true
        foreach ($k in "sender", "name", "path", "interface", "member", "follower", "follower_name") {
            if ([string]::IsNullOrWhiteSpace($e[$k]) -or $e[$k].Contains("*")) { $errs.Add("${who}: $k must be exact, not empty or a wildcard"); $exact = $false }
        }
        if ([string]::IsNullOrWhiteSpace($e.reason)) { $errs.Add("${who}: no reason") }
        if (-not $exact) { continue }
        $why = Test-ContractSignal $ApiDir $e.interface $e.member $e.name
        if ($why) { $errs.Add("${who}: $why") }
        $su = Get-UnitUser $rootfs $e.sender
        $fu = Get-UnitUser $rootfs "$($e.follower).service"
        if ($su.Problem) { $errs.Add("${who}: $($su.Problem)") }
        if ($fu.Problem) { $errs.Add("${who}: $($fu.Problem)") }
        if (-not $crates.Contains($e.follower)) { $errs.Add("${who}: there is no crate services/$($e.follower)") }
        elseif ($follows[$e.follower] -cnotcontains $e.name) { $errs.Add("${who}: services/$($e.follower) has no MatchRule on $($e.name) (nor a path dependency with one): a stale entry") }
        elseif (-not $texts[$e.follower].Contains("`"$($e.member)`"")) { $errs.Add("${who}: the source of services/$($e.follower) and its path dependencies never names `"$($e.member)`"") }
        if ($su.Problem -or $fu.Problem) { continue }
        foreach ($own in @(@{ User = $su.User; Name = $e.name; Role = "sender" }, @{ User = $fu.User; Name = $e.follower_name; Role = "follower" })) {
            $owns = 0
            $rules = Get-UserRules $docs $own.User
            foreach ($r in $rules) { if ($r.LocalName -ceq "allow" -and @($r.Attributes).Count -eq 1 -and $r.GetAttribute("own") -ceq $own.Name) { $owns++ } }
            if ($owns -eq 0) { $errs.Add("${who}: the $($own.Role)'s user $($own.User) is not allowed to own $($own.Name)") }
        }
        $send = @{ send_destination = $e.follower_name; send_type = "signal"; send_path = $e.path; send_interface = $e.interface; send_member = $e.member }
        $why = Test-UserMay $docs $su.User "send_" "send_destination" $send
        if ($why) { $errs.Add("${who}: the sender's user $($su.User) $why to send it to $($e.follower_name) (dbus-broker checks a broadcast's send rules against each receiver's names)") }
        if ($su.User -cnotin @("root", "ruya-shell")) {
            $listed = @($Signals | Where-Object { $_.user -ceq $su.User -and $_.destination -ceq $e.follower_name -and $_.path -ceq $e.path -and $_.interface -ceq $e.interface -and $_.member -ceq $e.member })
            if ($listed.Count -eq 0) { $errs.Add("${who}: the sender's user $($su.User) is not root and service_signals has no entry for it") }
        }
        $recv = @{ receive_sender = $e.name; receive_type = "signal"; receive_path = $e.path; receive_interface = $e.interface; receive_member = $e.member }
        $why = Test-UserMay $docs $fu.User "receive_" "receive_sender" $recv
        if ($why) { $errs.Add("${who}: the follower's user $($fu.User) $why to receive it from $($e.name)") }
    }
    # Every follower the scan finds is in the table; a crate that follows without a unit is a library a service uses.
    foreach ($name in @($crates.Keys | Sort-Object)) {
        foreach ($s in $follows[$name]) {
            if ($crates[$name].HasUnit) {
                if (@($Table.Followers | Where-Object { $_.follower -ceq $name -and $_.name -ceq $s }).Count -eq 0) {
                    $errs.Add("services/$name follows $s (a MatchRule, its own or a path dependency's) but signal_followers lists no signal of it")
                }
            } elseif ($crates[$name].Own -ccontains $s) {
                $users = @($crates.Keys | Where-Object { $_ -cne $name -and $crates[$_].HasUnit -and (& $scan.Reach $_).Contains($name) })
                if ($users.Count -eq 0) { $errs.Add("services/$name follows $s but has no unit and no service depends on it: the scan cannot tell who follows") }
            }
        }
    }
    return $errs
}

$policyDir = Join-Path $Root "image/rootfs/usr/share/dbus-1/system.d"
$apiDir = Join-Path $Root "api/dbus"
$publicDoors = Get-PublicDoors (Join-Path $Root "image/security-baseline.json") $apiDir
$serviceSignals = @(Get-ServiceSignals (Join-Path $Root "image/security-baseline.json"))
$methodCallers = Get-MethodCallers (Join-Path $Root "image/security-baseline.json")
$followers = Get-SignalFollowers (Join-Path $Root "image/security-baseline.json")
$followerReceives = @(Get-FollowerReceives $Root $followers)
$bad = 0
foreach ($m in $publicDoors.Problems) { Write-Host "FAIL: $m"; $bad++ }
foreach ($m in @(Test-ServiceSignalList $serviceSignals)) { Write-Host "FAIL: $m"; $bad++ }
foreach ($m in @($methodCallers.Problems) + @(Test-MethodCallerList $methodCallers.Callers $apiDir)) { Write-Host "FAIL: $m"; $bad++ }
$bad += Test-BusPolicies $policyDir $apiDir $publicDoors.Doors $serviceSignals $methodCallers.Callers $followerReceives
foreach ($m in @(Test-SignalFollowers $Root $followers $serviceSignals $apiDir)) { Write-Host "FAIL: $m"; $bad++ }
$rulesDir = Join-Path $Root "image/rootfs/usr/share/polkit-1/rules.d"
$udisksJson = (Read-Baseline (Join-Path $Root "image/security-baseline.json")).Json
$udisksListed = if ($null -ne $udisksJson -and $null -ne $udisksJson.polkit_udisks2) { @($udisksJson.polkit_udisks2.actions) } else { $null }
foreach ($m in @(Test-UdisksRules $rulesDir $udisksListed)) { Write-Host "FAIL: $m"; $bad++ }
$callerCount = (@($methodCallers.Callers.Keys | ForEach-Object { "$_ ($(@($methodCallers.Callers[$_]).Count))" }) | Sort-Object) -join ', '
if ($bad -eq 0) { Write-Host "ok: bus policies are deny-by-default (public doors: $(@($publicDoors.Doors.Keys) -join ', '); service signals: $($serviceSignals.Count); signal followers: $(@($followers.Followers).Count); method callers: $callerCount)" }

if ($SelfTest) {
    # Rule 8 on copies of the real rules: { file; from; to; what the one problem says, "" for none }.
    $storage = "50-ruyaos-storage.rules"; $mount = '"org.freedesktop.udisks2.filesystem-mount",'
    $udisksCases = @(
        @($storage, "", "", ""),
        @($storage, $mount, "$mount`n        `"org.freedesktop.udisks2.modify-device`",", "allows ruya-shell org.freedesktop.udisks2.modify-device,"),
        @($storage, $mount, "", "does not allow org.freedesktop.udisks2.filesystem-mount,"),
        @($storage, $mount, "// $mount", "does not allow org.freedesktop.udisks2.filesystem-mount,"),
        @($storage, "return polkit.Result.NO;", "return polkit.Result.YES;", "not the one shape"),
        @($storage, 'subject.user !== "ruya-shell"', 'subject.user === "nobody"', "not the one shape"),
        @($storage, ">= 0", ">= -1", "not the one shape"),
        @("50-ruyaos-time.rules", '"org.freedesktop.timedate1.set-timezone"', '"org.freedesktop.udisks2.modify-device"', "covers a udisks2 action"),
        @("50-ruyaos-time.rules", '"org.freedesktop.timedate1.set-timezone"', '"org.freedesktop."', "covers a udisks2 action")
    )
    foreach ($case in $udisksCases) {
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ("polkit-lint-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force $tmp | Out-Null
        try {
            Copy-Item (Join-Path $rulesDir "*.rules") $tmp
            $file = Join-Path $tmp $case[0]; $text = [IO.File]::ReadAllText($file)
            if ($case[1]) {
                if (-not $text.Contains($case[1])) { Write-Host "FAIL: self-test, $($case[0]) has no '$($case[1])'"; $bad++; continue }
                [IO.File]::WriteAllText($file, $text.Replace($case[1], $case[2]))
            }
            $said = @(Test-UdisksRules $tmp $udisksListed)
            $right = if ($case[3]) { $said.Count -eq 1 -and $said[0].Contains($case[3]) } else { $said.Count -eq 0 }
            if ($right) { Write-Host "ok: self-test, udisks2 rules: '$($case[1])' -> '$($case[2])'" } else { Write-Host "FAIL: self-test, udisks2 rules: '$($case[1])' -> '$($case[2])': $($said -join '; ')"; $bad++ }
        } finally { Remove-Item -Recurse -Force $tmp }
    }
    if (@(Test-UdisksRules $rulesDir $null).Count -ne 1) { Write-Host "FAIL: self-test, a baseline without polkit_udisks2 passes"; $bad++ }
    $good = @'
<busconfig>
  <policy user="root"><allow own="org.x.A1"/><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="signal"/></policy>
  <policy user="ruya-shell"><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="signal"/><deny send_destination="org.x.A1" send_member="Put"/></policy>
  <policy user="ruya-link"><allow send_destination="org.x.A1" send_type="method_call" send_path="/org/x/A1" send_interface="org.x.A1" send_member="Get"/></policy>
  <policy user="ruya-platform"><allow own="org.x.A1"/><allow send_destination="org.x.A1" send_type="method_call" send_path="/org/x/A1" send_interface="org.freedesktop.DBus.Properties" send_member="GetAll"/><allow receive_sender="org.x.A1" receive_type="signal" receive_path="/org/x/A1" receive_interface="org.x.A1" receive_member="Changed"/></policy>
  <policy user="ruya-library"><allow send_destination="org.x.A1" send_type="signal" send_path="/org/x/B1" send_interface="org.x.B1" send_member="Wanted"/><allow send_destination="org.x.A1" send_type="signal" send_path="/org/x/B1" send_interface="org.freedesktop.DBus.Properties" send_member="PropertiesChanged"/></policy>
  <policy context="default"><deny own="org.x.A1"/><deny send_destination="org.x.A1"/><deny receive_sender="org.x.A1" receive_type="signal"/><allow send_destination="org.x.A1" send_interface="org.x.A1.Pub" send_type="method_call"/><allow receive_sender="org.x.A1" receive_interface="org.x.A1.Pub" receive_type="signal"/></policy>
</busconfig>
'@
    # The contract of org.x.A1: Put is root only, Get is not; org.x.A1.Pub is public (tagged), the door the
    # fixture opens to every user (security-baseline.json public_bus_doors, ADR-022).
    $api = '<node><interface name="org.x.A1"><method name="Put"><annotation name="org.ruyaos.Caller" value="root"/></method><method name="Get"/></interface><interface name="org.x.A1.Pub"><method name="Hi"><annotation name="org.ruyaos.Stability" value="experimental"/></method></interface></node>'
    # The signal a service user (ruya-library) may send to org.x.A1 (security-baseline.json service_signals, RUY-1196):
    # org.x.B1.Wanted is a <signal> of the contract api/dbus/org.x.B1.xml, org.x.B1.Call is a method.
    # org.x.B1 also declares a second signal (Other) and org.x.B2 declares the same Wanted, so a fixture can differ
    # from the baseline entry in exactly one of member or interface.
    $apiB = '<node><interface name="org.x.B1"><signal name="Wanted"/><signal name="Other"/><method name="Call"/></interface></node>'
    $apiB2 = '<node><interface name="org.x.B2"><signal name="Wanted"/></interface></node>'
    $sigAllow = '<allow send_destination="org.x.A1" send_type="signal" send_path="/org/x/B1" send_interface="org.x.B1" send_member="Wanted"/>'
    # A service user's PropertiesChanged (RUY-1275): the standard signal of a property change, which no api/dbus XML declares.
    $propAllow = '<allow send_destination="org.x.A1" send_type="signal" send_path="/org/x/B1" send_interface="org.freedesktop.DBus.Properties" send_member="PropertiesChanged"/>'
    $doorAllow = '<allow send_destination="org.x.A1" send_interface="org.x.A1.Pub" send_type="method_call"/>'
    $doorRecv = '<allow receive_sender="org.x.A1" receive_interface="org.x.A1.Pub" receive_type="signal"/>'
    # The per-method callers (ADR-029, ADR-047, RUY-1137): ruya-link may call org.x.A1.Get, ruya-platform (a service
    # user too) may read org.x.A1's properties and receives the one signal its unit follows (rule 6's table).
    $linkAllow = '<allow send_destination="org.x.A1" send_type="method_call" send_path="/org/x/A1" send_interface="org.x.A1" send_member="Get"/>'
    $platCall = '<allow send_destination="org.x.A1" send_type="method_call" send_path="/org/x/A1" send_interface="org.freedesktop.DBus.Properties" send_member="GetAll"/>'
    $platRecv = '<allow receive_sender="org.x.A1" receive_type="signal" receive_path="/org/x/A1" receive_interface="org.x.A1" receive_member="Changed"/>'
    $cases = @(
        @{ Name = "the good fixture (control)"; From = ""; To = ""; Expect = 0 },
        @{ Name = "a missing default deny"; From = '<deny send_destination="org.x.A1"/>'; To = ""; Expect = 1 },
        @{ Name = "a missing default deny own"; From = '<deny own="org.x.A1"/>'; To = ""; Expect = 1 },
        @{ Name = "a default deny own for another name"; From = '<deny own="org.x.A1"/>'; To = '<deny own="org.x.B1"/>'; Expect = 1 },
        @{ Name = "an allow in the default context"; From = '<deny send_destination="org.x.A1"/>'; To = '<deny send_destination="org.x.A1"/><allow send_destination="org.x.A1"/>'; Expect = 1 },
        @{ Name = "a missing default deny receive_sender"; From = '<deny receive_sender="org.x.A1" receive_type="signal"/>'; To = ""; Expect = 1 },
        @{ Name = "a default deny receive_sender without receive_type"; From = '<deny receive_sender="org.x.A1" receive_type="signal"/>'; To = '<deny receive_sender="org.x.A1"/>'; Expect = 1 },
        @{ Name = "no receive allow for ruya-shell"; From = '<policy user="ruya-shell"><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="signal"/>'; To = '<policy user="ruya-shell"><allow send_destination="org.x.A1"/>'; Expect = 1 },
        @{ Name = "no receive allow for root"; From = '<allow own="org.x.A1"/><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="signal"/>'; To = '<allow own="org.x.A1"/><allow send_destination="org.x.A1"/>'; Expect = 1 },
        @{ Name = "a receive allow without receive_type"; From = '<policy user="ruya-shell"><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="signal"/>'; To = '<policy user="ruya-shell"><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1"/>'; Expect = 1 },
        @{ Name = "ruya-link receiving the service's signals"; From = $linkAllow; To = $linkAllow + '<allow receive_sender="org.x.A1" receive_type="signal"/>'; Expect = 1 },
        @{ Name = "ruya-link receiving exactly the signal ruya-platform follows (no unit of ruya-link follows it)"; From = $linkAllow; To = $linkAllow + $platRecv; Expect = 1 },
        @{ Name = "a default receive deny narrowed by receive_member"; From = '<deny receive_sender="org.x.A1" receive_type="signal"/>'; To = '<deny receive_sender="org.x.A1" receive_type="signal" receive_member="Nothing"/>'; Expect = 1 },
        @{ Name = "a default receive deny narrowed by receive_interface"; From = '<deny receive_sender="org.x.A1" receive_type="signal"/>'; To = '<deny receive_sender="org.x.A1" receive_type="signal" receive_interface="org.x.Nothing"/>'; Expect = 1 },
        @{ Name = "a default receive deny narrowed by receive_path"; From = '<deny receive_sender="org.x.A1" receive_type="signal"/>'; To = '<deny receive_sender="org.x.A1" receive_type="signal" receive_path="/nothing"/>'; Expect = 1 },
        @{ Name = "a default receive deny narrowed by receive_requested_reply"; From = '<deny receive_sender="org.x.A1" receive_type="signal"/>'; To = '<deny receive_sender="org.x.A1" receive_type="signal" receive_requested_reply="true"/>'; Expect = 1 },
        @{ Name = "a default receive deny with eavesdrop"; From = '<deny receive_sender="org.x.A1" receive_type="signal"/>'; To = '<deny receive_sender="org.x.A1" receive_type="signal" eavesdrop="true"/>'; Expect = 1 },
        @{ Name = "a receive deny in the root policy"; From = '<policy user="root"><allow own="org.x.A1"/>'; To = '<policy user="root"><deny receive_sender="org.x.A1" receive_type="signal"/><allow own="org.x.A1"/>'; Expect = 1 },
        @{ Name = "a receive deny in the ruya-shell policy"; From = '<policy user="ruya-shell"><allow send_destination="org.x.A1"/>'; To = '<policy user="ruya-shell"><deny receive_sender="org.x.A1" receive_type="signal"/><allow send_destination="org.x.A1"/>'; Expect = 1 },
        @{ Name = "an allow for another user"; From = '<policy user="ruya-shell">'; To = '<policy user="nobody">'; Expect = 1 },
        @{ Name = "a group policy"; From = '<policy user="ruya-shell">'; To = '<policy group="wheel">'; Expect = 1 },
        @{ Name = "ruya-link allowing a whole destination"; From = $linkAllow; To = '<allow send_destination="org.x.A1"/>'; Expect = 1 },
        @{ Name = "ruya-link with a wildcard send_member (declared the same)"; From = $linkAllow; To = $linkAllow.Replace('send_member="Get"', 'send_member="*"'); LinkMember = "*"; Expect = 1 },
        @{ Name = "ruya-link with a wildcard send_destination"; From = $linkAllow; To = $linkAllow.Replace('send_destination="org.x.A1"', 'send_destination="*"'); Expect = 1 },
        @{ Name = "ruya-link with an empty send_member"; From = $linkAllow; To = $linkAllow.Replace('send_member="Get"', 'send_member=""'); Expect = 1 },
        @{ Name = "ruya-link owning a name"; From = $linkAllow; To = '<allow own="org.x.A1"/>'; Expect = 1 },
        # RUY-1137: a widened allow-list is refused; every allow of a caller is one declared method, exactly.
        @{ Name = "a caller allowed a method the table does not declare (a widened allow-list)"; From = $linkAllow; To = $linkAllow + $linkAllow.Replace('send_member="Get"', 'send_member="Put"'); Expect = 1 },
        # RUY-1313: GameData1's CountEntries is the shell's; the fixture's ruya-platform (the ROM door) is
        # allowed Properties.GetAll only, so an allow of a further method of the service's own interface is refused.
        @{ Name = "ruya-platform allowed a shell-only method of the service (a CountEntries allow)"; From = $platCall; To = $platCall + $platCall.Replace('send_interface="org.freedesktop.DBus.Properties" send_member="GetAll"', 'send_interface="org.x.A1" send_member="CountEntries"'); Expect = 1 },
        @{ Name = "a caller allowed a declared member on every interface (no send_interface)"; From = $linkAllow; To = $linkAllow.Replace(' send_interface="org.x.A1"', ''); Expect = 1 },
        @{ Name = "a caller allowed a declared member on every path (no send_path)"; From = $linkAllow; To = $linkAllow.Replace(' send_path="/org/x/A1"', ''); Expect = 1 },
        @{ Name = "a caller allowed a declared member of any message type (no send_type)"; From = $linkAllow; To = $linkAllow.Replace(' send_type="method_call"', ''); Expect = 1 },
        @{ Name = "a caller allowed to send a signal"; From = $linkAllow; To = $linkAllow.Replace('method_call', 'signal'); Expect = 1 },
        @{ Name = "a caller's allow with a further attribute"; From = $linkAllow; To = $linkAllow.Replace('/>', ' send_requested_reply="true"/>'); Expect = 1 },
        @{ Name = "a caller's allow in another case than the table's member"; From = $linkAllow; To = $linkAllow.Replace('send_member="Get"', 'send_member="GET"'); Expect = 1 },
        @{ Name = "a caller's allow of the whole Properties interface (no send_member)"; From = $platCall; To = $platCall.Replace(' send_member="GetAll"', ''); Expect = 1 },
        @{ Name = "a caller whose table lists no method (its allow undeclared)"; From = ""; To = ""; NoLinkMethods = $true; Expect = 1 },
        @{ Name = "a caller the table does not name"; From = ""; To = ""; NoPlatformCaller = $true; Expect = 1 },
        @{ Name = "a declared method no policy allows (a stale entry)"; From = $linkAllow; To = ""; Expect = 1 },
        @{ Name = "a caller that is not a service user owning a name"; From = $linkAllow; To = $linkAllow + '<allow own="org.x.A1"/>'; Expect = 1 },
        @{ Name = "a follower's receive allow widened to every member (no receive_member)"; From = $platRecv; To = $platRecv.Replace(' receive_member="Changed"', ''); Expect = 1 },
        @{ Name = "a follower's receive allow widened to every path (no receive_path)"; From = $platRecv; To = $platRecv.Replace(' receive_path="/org/x/A1"', ''); Expect = 1 },
        @{ Name = "a follower's receive allow of a signal its unit does not follow"; From = $platRecv; To = $platRecv.Replace('receive_member="Changed"', 'receive_member="Other"'); Expect = 1 },
        @{ Name = "a follower's receive allow without receive_type"; From = $platRecv; To = $platRecv.Replace(' receive_type="signal"', ''); Expect = 1 },
        @{ Name = "a follower's receive allow with eavesdrop"; From = $platRecv; To = $platRecv.Replace('/>', ' eavesdrop="true"/>'); Expect = 1 },
        @{ Name = "a follower's receive allow when no unit of it follows anything"; From = ""; To = ""; NoReceives = $true; Expect = 1 },
        @{ Name = "a root-only member not denied to ruya-shell"; From = '<deny send_destination="org.x.A1" send_member="Put"/>'; To = ""; Expect = 1 },
        @{ Name = "a root-only member denied for another member"; From = 'send_member="Put"/></policy>'; To = 'send_member="Get"/></policy>'; Expect = 1 },
        @{ Name = "a door's allow before its default deny"; From = '<deny send_destination="org.x.A1"/><deny receive_sender'; To = $doorAllow.Replace('/>', '/><deny send_destination="org.x.A1"/><deny receive_sender'); Expect = 1 },
        @{ Name = "a door's send allow narrowed to a member (another shape)"; From = $doorAllow; To = $doorAllow.Replace('send_type=', 'send_member="Hi" send_type='); Expect = 1 },
        @{ Name = "a door's send allow without send_type"; From = $doorAllow; To = $doorAllow.Replace(' send_type="method_call"', ''); Expect = 1 },
        @{ Name = "a door's allow of a non-public interface"; From = $doorAllow; To = $doorAllow.Replace('org.x.A1.Pub', 'org.x.A1'); Expect = 1 },
        @{ Name = "a door's receive allow of a non-public interface"; From = $doorRecv; To = $doorRecv.Replace('org.x.A1.Pub', 'org.x.A1'); Expect = 1 },
        @{ Name = "a door's receive allow without receive_type"; From = $doorRecv; To = $doorRecv.Replace(' receive_type="signal"', ''); Expect = 1 },
        @{ Name = "a door's allow for a name that is not a door"; From = ""; To = ""; NoDoor = $true; Expect = 1 },
        @{ Name = "a service signal without send_type"; From = $sigAllow; To = $sigAllow.Replace(' send_type="signal"', ''); Expect = 1 },
        @{ Name = "a service allow of a method_call"; From = $sigAllow; To = $sigAllow.Replace('send_type="signal"', 'send_type="method_call"'); Expect = 1 },
        @{ Name = "a service signal with a wildcard member"; From = $sigAllow; To = $sigAllow.Replace('send_member="Wanted"', 'send_member="*"'); SigMember = "*"; Expect = 1 },
        @{ Name = "a service signal with a wildcard path (declared the same in the baseline)"; From = $sigAllow; To = $sigAllow.Replace('/org/x/B1', '/org/x/*'); SigPath = "/org/x/*"; Expect = 1 },
        @{ Name = "a service signal with a further attribute"; From = $sigAllow; To = $sigAllow.Replace('/>', ' send_requested_reply="true"/>'); Expect = 1 },
        @{ Name = "a service signal the contract does not declare"; From = $sigAllow; To = $sigAllow.Replace('Wanted', 'Nope'); SigMember = "Nope"; Expect = 1 },
        @{ Name = "a service signal that is a method in the contract"; From = $sigAllow; To = $sigAllow.Replace('Wanted', 'Call'); SigMember = "Call"; Expect = 1 },
        @{ Name = "a service signal with no baseline entry"; From = ""; To = ""; NoSignals = $true; Expect = 1 },
        @{ Name = "a service signal in another case than the baseline's send_type"; From = $sigAllow; To = $sigAllow.Replace('send_type="signal"', 'send_type="SIGNAL"'); Expect = 1 },
        @{ Name = "a service signal in another case than the baseline's path"; From = $sigAllow; To = $sigAllow.Replace('/org/x/B1', '/ORG/x/B1'); Expect = 1 },
        @{ Name = "a service signal whose baseline entry is another user's"; From = ""; To = ""; SigUser = "ruya-input"; Expect = 1 },
        @{ Name = "a service signal whose baseline entry is for another destination"; From = ""; To = ""; SigDest = "org.x.Other"; Expect = 1 },
        @{ Name = "a service signal of another interface than the baseline entry's"; From = $sigAllow; To = $sigAllow.Replace('send_interface="org.x.B1"', 'send_interface="org.x.B2"'); Expect = 1 },
        @{ Name = "a service signal of another member than the baseline entry's"; From = $sigAllow; To = $sigAllow.Replace('send_member="Wanted"', 'send_member="Other"'); Expect = 1 },
        @{ Name = "a service signal on another path than the baseline's"; From = $sigAllow; To = $sigAllow.Replace('/org/x/B1', '/org/x/Other'); Expect = 1 },
        @{ Name = "a service PropertiesChanged widened to the whole Properties interface (no send_member)"; From = $propAllow; To = $propAllow.Replace(' send_member="PropertiesChanged"', ''); Expect = 1 },
        @{ Name = "a service PropertiesChanged widened to every path (no send_path)"; From = $propAllow; To = $propAllow.Replace(' send_path="/org/x/B1"', ''); Expect = 1 },
        @{ Name = "a service allow of Properties.Set, declared the same in the baseline (not a signal of the interface)"; From = $propAllow; To = $propAllow.Replace('PropertiesChanged', 'Set'); PropMember = "Set"; Expect = 1 },
        @{ Name = "a service PropertiesChanged with a wildcard interface, declared the same in the baseline"; From = $propAllow; To = $propAllow.Replace('org.freedesktop.DBus.Properties', 'org.freedesktop.DBus.*'); PropIface = "org.freedesktop.DBus.*"; Expect = 1 },
        @{ Name = "a service PropertiesChanged the baseline does not declare"; From = ""; To = ""; NoProp = $true; Expect = 1 },
        # RUY-1199: dbus-broker matches every value exactly, so a value in another case is another value. Each fixture
        # below is accepted if its compare ignores case; the others of the same family would still refuse it, so each
        # adds the odd policy beside the good ones.
        @{ Name = "a policy for user Root (another case than root)"; From = '<policy context="default">'; To = '<policy user="Root"><allow send_destination="org.x.A1"/></policy><policy context="default">'; Expect = 1 },
        @{ Name = "a service policy for user Ruya-Library (another case than ruya-library)"; From = '<policy context="default">'; To = '<policy user="Ruya-Library"><allow own="org.x.A1"/></policy><policy context="default">'; Expect = 1 },
        @{ Name = "a default context written Default"; From = '<policy context="default">'; To = '<policy context="Default">'; Expect = 1 },
        @{ Name = "a rule element written Allow (neither allow nor deny)"; From = $doorAllow; To = $doorAllow.Replace('<allow', '<Allow'); Expect = 1 },
        @{ Name = "a default receive deny whose receive_type is SIGNAL"; From = '<deny receive_sender="org.x.A1" receive_type="signal"/>'; To = '<deny receive_sender="org.x.A1" receive_type="SIGNAL"/>'; Expect = 1 },
        @{ Name = "a root receive allow whose receive_type is SIGNAL"; From = '<allow own="org.x.A1"/><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="signal"/>'; To = '<allow own="org.x.A1"/><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="SIGNAL"/>'; Expect = 1 },
        @{ Name = "a door's send allow whose send_type is METHOD_CALL"; From = $doorAllow; To = $doorAllow.Replace('method_call', 'METHOD_CALL'); Expect = 1 },
        @{ Name = "a door's receive allow whose receive_type is SIGNAL"; From = $doorRecv; To = $doorRecv.Replace('"signal"', '"SIGNAL"'); Expect = 1 },
        @{ Name = "a door's allow of an interface in another case than the door list's"; From = $doorAllow; To = $doorAllow.Replace('org.x.A1.Pub', 'org.x.A1.PUB'); Expect = 1 },
        @{ Name = "a door's allow for a name in another case than the door list's"; From = ""; To = ""; DoorName = "ORG.x.A1"; Expect = 1 },
        @{ Name = "a root-only member denied in another case (send_member Put -> PUT)"; From = '<deny send_destination="org.x.A1" send_member="Put"/>'; To = '<deny send_destination="org.x.A1" send_member="PUT"/>'; Expect = 1 },
        @{ Name = "a root-only member denied for a destination in another case"; From = '<deny send_destination="org.x.A1" send_member="Put"/>'; To = '<deny send_destination="ORG.x.A1" send_member="Put"/>'; Expect = 1 },
        # RUY-1206: the annotation value is exactly "root" or an error; each fixture keeps the ruya-shell deny in place, so
        # only the refusal of the unreadable value (not a missing deny) can make the lint fail.
        @{ Name = "a Caller annotation with value Root (another case than root)"; From = ""; To = ""; Api = $api.Replace('value="root"', 'value="Root"'); Expect = 1 },
        @{ Name = "a Caller annotation with value admin"; From = ""; To = ""; Api = $api.Replace('value="root"', 'value="admin"'); Expect = 1 },
        @{ Name = "a Caller annotation with an empty value"; From = ""; To = ""; Api = $api.Replace('value="root"', 'value=""'); Expect = 1 },
        @{ Name = "a Caller annotation without a value"; From = ""; To = ""; Api = $api.Replace(' value="root"', ''); Expect = 1 },
        @{ Name = "a Caller annotation with value admin on a method that is not root only"; From = ""; To = ""; Api = $api.Replace('<method name="Get"/>', '<method name="Get"><annotation name="org.ruyaos.Caller" value="admin"/></method>'); Expect = 1 },
        # ADR-048 A12.2 point 4: "shell" (root and ruya-shell) is the second value; it needs no ruya-shell deny.
        @{ Name = "a Caller annotation with value shell and no ruya-shell deny (control: accepted)"; From = ""; To = ""; Api = $api.Replace('<method name="Get"/>', '<method name="Get"/><method name="Count"><annotation name="org.ruyaos.Caller" value="shell"/></method>'); Expect = 0 },
        @{ Name = "a Caller annotation with value Shell (another case than shell)"; From = ""; To = ""; Api = $api.Replace('<method name="Get"/>', '<method name="Get"/><method name="Count"><annotation name="org.ruyaos.Caller" value="Shell"/></method>'); Expect = 1 },
        # Two doors that differ only in case are two doors: the table keeps the first's interface list (a case-insensitive
        # `@{}` would let the second replace it and refuse the first's own allow).
        @{ Name = "two doors that differ only in case, each with its own interface list (control: accepted)"; From = ""; To = ""; DoorTwin = "org.x.a1"; Expect = 0 },
        @{ Name = "a root-only deny before the allow it should override"; From = '<policy user="ruya-shell"><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="signal"/><deny send_destination="org.x.A1" send_member="Put"/>'; To = '<policy user="ruya-shell"><deny send_destination="org.x.A1" send_member="Put"/><allow send_destination="org.x.A1"/><allow receive_sender="org.x.A1" receive_type="signal"/>'; Expect = 1 }
    )
    foreach ($c in $cases) {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-bus-" + [guid]::NewGuid().ToString("N"))
        $pd = Join-Path $dir "image/rootfs/usr/share/dbus-1/system.d"
        New-Item -ItemType Directory -Force $pd | Out-Null
        $text = if ($c.From) { $good.Replace($c.From, $c.To) } else { $good }
        if ($c.From -and $text -ceq $good) { Write-Host "FAIL: self-test fixture for $($c.Name) did not change"; $bad++ }
        [IO.File]::WriteAllText((Join-Path $pd "org.x.A1.conf"), $text)
        $ad = Join-Path $dir "api/dbus"
        New-Item -ItemType Directory -Force $ad | Out-Null
        [IO.File]::WriteAllText((Join-Path $ad "org.x.A1.xml"), $(if ($c.Api) { $c.Api } else { $api }))
        [IO.File]::WriteAllText((Join-Path $ad "org.x.B1.xml"), $apiB)
        [IO.File]::WriteAllText((Join-Path $ad "org.x.B2.xml"), $apiB2)
        $doors = New-DoorTable
        if (-not $c.NoDoor) { $doors[$(if ($c.DoorName) { $c.DoorName } else { "org.x.A1" })] = @("org.x.A1.Pub") }
        if ($c.DoorTwin) { $doors[$c.DoorTwin] = @("org.x.A1") }   # a second door that differs only in case, listing another interface
        $member = if ($c.SigMember) { $c.SigMember } else { "Wanted" }
        $sigPath = if ($c.SigPath) { $c.SigPath } else { "/org/x/B1" }
        $sigUser = if ($c.SigUser) { $c.SigUser } else { "ruya-library" }
        $sigDest = if ($c.SigDest) { $c.SigDest } else { "org.x.A1" }
        $signals = @(if (-not $c.NoSignals) { @{ user = $sigUser; destination = $sigDest; path = $sigPath; interface = "org.x.B1"; member = $member; reason = "fixture" } })
        if (-not $c.NoSignals -and -not $c.NoProp) {
            $signals += @{ user = "ruya-library"; destination = "org.x.A1"; path = "/org/x/B1"; interface = $(if ($c.PropIface) { $c.PropIface } else { "org.freedesktop.DBus.Properties" }); member = $(if ($c.PropMember) { $c.PropMember } else { "PropertiesChanged" }); reason = "fixture" }
        }
        $callers = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal)
        $callers["ruya-link"] = @(if (-not $c.NoLinkMethods) { @{ destination = "org.x.A1"; path = "/org/x/A1"; interface = "org.x.A1"; member = $(if ($c.LinkMember) { $c.LinkMember } else { "Get" }); reason = "fixture" } })
        if (-not $c.NoPlatformCaller) { $callers["ruya-platform"] = @(@{ destination = "org.x.A1"; path = "/org/x/A1"; interface = "org.freedesktop.DBus.Properties"; member = "GetAll"; reason = "fixture" }) }
        $receives = @(if (-not $c.NoReceives) { @{ user = "ruya-platform"; sender = "org.x.A1"; path = "/org/x/A1"; interface = "org.x.A1"; member = "Changed" } })
        $n = Test-BusPolicies $pd $ad $doors $signals $callers $receives 6>&1 | Where-Object { $_ -is [int] } | Select-Object -Last 1
        $failed = [bool]($n -gt 0)
        $want = ($c.Expect -gt 0)
        if ($failed -ne $want) { Write-Host "FAIL: self-test: lint $(if ($want) {'accepted'} else {'refused'}) $($c.Name)"; $bad++ }
        Remove-Item -Recurse -Force $dir
    }
    # The door list itself: a listed interface with an untagged element, or one the XML lacks, is refused.
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-door-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force $dir | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir "org.x.A1.xml"), $api)
    foreach ($d in @(
        @{ Name = "a door whose interface is all tagged (control)"; Json = '{"public_bus_doors": {"org.x.A1": ["org.x.A1.Pub"]}}'; Expect = 0 },
        @{ Name = "a door listing an untagged interface"; Json = '{"public_bus_doors": {"org.x.A1": ["org.x.A1"]}}'; Expect = 1 },
        @{ Name = "a door listing an interface the XML lacks"; Json = '{"public_bus_doors": {"org.x.A1": ["org.x.A1.Nope"]}}'; Expect = 1 },
        @{ Name = "a door without a contract"; Json = '{"public_bus_doors": {"org.x.B1": ["org.x.B1.Pub"]}}'; Expect = 1 },
        # A baseline that does not parse is one Problem from the shared reader, never a raw exception (RUY-1207).
        @{ Name = "a malformed baseline"; Json = '{"public_bus_doors": {"org.x.A1": ['; Expect = 1 },
        @{ Name = "a baseline with keys that differ only in case"; Json = '{"public_bus_doors": {"org.x.A1": ["org.x.A1.Pub"]}, "Public_Bus_Doors": {}}'; Expect = 1 })) {
        $bp = Join-Path $dir "baseline.json"
        [IO.File]::WriteAllText($bp, $d.Json)
        $got = @((Get-PublicDoors $bp $dir).Problems).Count
        if (($got -gt 0) -ne ($d.Expect -gt 0)) { Write-Host "FAIL: self-test: door list $(if ($d.Expect) {'accepted'} else {'refused'}) $($d.Name)"; $bad++ }
    }
    # A baseline whose root is not a JSON object parses without an error; it is still exactly one Problem of its
    # own from Get-PublicDoors, and Get-ServiceSignals stays silent (RUY-1208).
    foreach ($r in @(
        @{ Name = "an empty baseline file"; Json = '' },
        @{ Name = "a whitespace-only baseline file"; Json = "  `r`n  " },
        @{ Name = "a baseline that is JSON null"; Json = 'null' },
        @{ Name = "a baseline that is an empty array"; Json = '[]' },
        @{ Name = "a baseline that is an array of the good object"; Json = '[{"public_bus_doors": {"org.x.A1": ["org.x.A1.Pub"]}}]' },
        @{ Name = "a baseline that is an array, with whitespace, of the good object"; Json = "[`r`n  {`"public_bus_doors`": {`"org.x.A1`": [`"org.x.A1.Pub`"]}}`r`n]" },
        @{ Name = "a baseline that is a byte-order mark and null"; Json = "$([char]0xFEFF)null" },
        @{ Name = "a baseline that is a number"; Json = '42' },
        @{ Name = "a baseline that is a string"; Json = '"x"' })) {
        $bp = Join-Path $dir "baseline.json"
        [IO.File]::WriteAllText($bp, $r.Json)
        $problems = @((Get-PublicDoors $bp $dir).Problems)
        if ($problems.Count -ne 1 -or $problems[0] -ne "baseline.json is not a JSON object") { Write-Host "FAIL: self-test: $($r.Name) is not refused as one 'not a JSON object' problem (got: $($problems -join ' | '))"; $bad++ }
        if (@(Get-ServiceSignals $bp).Count -ne 0) { Write-Host "FAIL: self-test: $($r.Name) gives service signals"; $bad++ }
    }
    Remove-Item -Recurse -Force $dir
    # The service_signals list itself: every entry is exact and carries a reason.
    foreach ($t in @(
        @{ Name = "a service_signals entry with a reason (control)"; S = @{ user = "u"; destination = "d"; path = "/p"; interface = "i"; member = "m"; reason = "r" }; Expect = 0 },
        @{ Name = "a service_signals entry without a reason"; S = @{ user = "u"; destination = "d"; path = "/p"; interface = "i"; member = "m"; reason = "" }; Expect = 1 },
        @{ Name = "a service_signals entry with a wildcard member"; S = @{ user = "u"; destination = "d"; path = "/p"; interface = "i"; member = "*"; reason = "r" }; Expect = 1 },
        @{ Name = "a service_signals entry with an empty user"; S = @{ user = ""; destination = "d"; path = "/p"; interface = "i"; member = "m"; reason = "r" }; Expect = 1 })) {
        $got = @(Test-ServiceSignalList @($t.S)).Count
        if (($got -gt 0) -ne ($t.Expect -gt 0)) { Write-Host "FAIL: self-test: signal list $(if ($t.Expect) {'accepted'} else {'refused'}) $($t.Name)"; $bad++ }
    }
    # Rule 7 (RUY-1137): the method_callers table itself. org.x.A1's contract ($api): Get, Put marked root only, and
    # Count marked shell (root and ruya-shell only, ADR-048 A12.2 point 4, as GameData1's CountEntries).
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-callers-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force $dir | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir "org.x.A1.xml"), $api.Replace('<method name="Get"/>', '<method name="Get"/><method name="Count"><annotation name="org.ruyaos.Caller" value="shell"/></method>'))
    $entry = { param($iface, $member) @{ destination = "org.x.A1"; path = "/org/x/A1"; interface = $iface; member = $member; reason = "r" } }
    foreach ($t in @(
        @{ Name = "a caller with a method of the contract and a property read (control)"; User = "ruya-platform"; M = @((& $entry "org.x.A1" "Get"), (& $entry "org.freedesktop.DBus.Properties" "Get"), (& $entry "org.freedesktop.DBus.Properties" "GetAll")); Expect = 0 },
        @{ Name = "a caller with no method yet (control)"; User = "ruya-link"; M = @(); Expect = 0 },
        @{ Name = "a declared method the contract marks root only"; User = "ruya-platform"; M = @((& $entry "org.x.A1" "Put")); Expect = 1 },
        @{ Name = "a declared method the contract marks shell (a CountEntries on ruya-platform's list)"; User = "ruya-platform"; M = @((& $entry "org.x.A1" "Count")); Expect = 1 },
        @{ Name = "a declared method the contract lacks"; User = "ruya-platform"; M = @((& $entry "org.x.A1" "Nope")); Expect = 1 },
        @{ Name = "a declared method of another interface than the contract's"; User = "ruya-platform"; M = @((& $entry "org.x.A1.Pub" "Get")); Expect = 1 },
        @{ Name = "a declared Properties.Set (a write, not a read)"; User = "ruya-platform"; M = @((& $entry "org.freedesktop.DBus.Properties" "Set")); Expect = 1 },
        @{ Name = "a declared method with a wildcard member"; User = "ruya-platform"; M = @((& $entry "org.x.A1" "*")); Expect = 1 },
        @{ Name = "a declared method without a reason"; User = "ruya-platform"; M = @(@{ destination = "org.x.A1"; path = "/org/x/A1"; interface = "org.x.A1"; member = "Get"; reason = "" }); Expect = 1 },
        @{ Name = "a declared method with an empty path"; User = "ruya-platform"; M = @(@{ destination = "org.x.A1"; path = ""; interface = "org.x.A1"; member = "Get"; reason = "r" }); Expect = 1 },
        @{ Name = "root listed as a per-method caller"; User = "root"; M = @(); Expect = 1 })) {
        $tbl = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal)
        $tbl[$t.User] = $t.M
        $got = @(Test-MethodCallerList $tbl $dir).Count
        if (($got -gt 0) -ne ($t.Expect -gt 0)) { Write-Host "FAIL: self-test: method_callers $(if ($t.Expect) {'accepted'} else {'refused'}) $($t.Name)"; $bad++ }
    }
    # The table as the baseline gives it: a caller without a reason, and a baseline without the table, are refused.
    foreach ($t in @(
        @{ Name = "a baseline caller with a reason (control)"; Json = '{"method_callers": {"_comment": "c", "ruya-link": {"reason": "r", "methods": []}}}'; Expect = 0 },
        @{ Name = "a baseline caller without a reason"; Json = '{"method_callers": {"ruya-link": {"methods": []}}}'; Expect = 1 },
        @{ Name = "a baseline without method_callers"; Json = '{"public_bus_doors": {}}'; Expect = 1 })) {
        $bp = Join-Path $dir "baseline.json"
        [IO.File]::WriteAllText($bp, $t.Json)
        $got = @((Get-MethodCallers $bp).Problems).Count
        if (($got -gt 0) -ne ($t.Expect -gt 0)) { Write-Host "FAIL: self-test: method_callers baseline $(if ($t.Expect) {'accepted'} else {'refused'}) $($t.Name)"; $bad++ }
    }
    Remove-Item -Recurse -Force $dir
    # Rule 6 (RUY-1275): a small tree. svc-s (a service user, like ruya-profiles) sends org.ruyaos.S1.Changed, which
    # fol-a (root) follows through its path dependency lib-c (like ruya-profiles-follow); root's snd2 sends
    # org.ruyaos.S2.Done, which fol-b (a user unit of ruya-shell, like ruya-devices) follows itself; snd3 (a user unit
    # of ruya-shell, like ruya-devices) sends org.ruyaos.S3.Sub.Moved, an interface of org.ruyaos.S3.xml (like
    # Devices1.Storage), under ruya-shell's whole-service allow, which fol-a follows (like ruya-gamedata, RUY-1384);
    # tool's probe (like the conformance runner) follows S1 too and is a not_followers path; reader has a unit and
    # depends on lib-r, which only reads (like ruya-profiles-client, RUY-1437), so it needs no entry.
    $tree = @{
        "services/lib-c/Cargo.toml" = "[package]`nname = `"lib-c`"`n"
        "services/lib-c/src/lib.rs" = "pub const NAME: &str = `"org.ruyaos.S1`";`nfn rule() { MatchRule::builder().member(`"Changed`").sender(NAME).build(); }`n"
        "services/fol-a/Cargo.toml" = "[package]`nname = `"fol-a`"`n`n[dependencies]`nlib-c = { path = `"../lib-c`" }`n"
        "services/fol-a/src/main.rs" = "fn main() { MatchRule::builder().sender(`"org.ruyaos.S3`").member(`"Moved`").build(); }`n"
        "services/lib-r/Cargo.toml" = "[package]`nname = `"lib-r`"`n"
        "services/lib-r/src/lib.rs" = "pub const NAME: &str = `"org.ruyaos.S1`";`nfn fetch() {}`n"
        "services/reader/Cargo.toml" = "[package]`nname = `"reader`"`n`n[dependencies]`nlib-r = { path = `"../lib-r`" }`n"
        "services/reader/src/main.rs" = "fn main() {}`n"
        "image/rootfs/usr/lib/systemd/system/reader.service" = "[Service]`nExecStart=/x`n"
        "services/fol-b/Cargo.toml" = "[package]`nname = `"fol-b`"`n"
        "services/fol-b/src/main.rs" = "const STORE: &str = `"org.ruyaos.S2`";`nfn main() { MatchRule::builder().member(`"Done`").sender(STORE).build(); }`n"
        "services/fol-b/src/other.rs" = "fn other() {}`n"
        "services/tool/Cargo.toml" = "[package]`nname = `"tool`"`n"
        "services/tool/src/bin/probe/main.rs" = "fn main() { MatchRule::builder().sender(`"org.ruyaos.S1`").build(); }`n"
        "image/rootfs/usr/lib/systemd/system/snd.service" = "[Unit]`nDescription=s`n`n[Service]`nUser=svc-s`nExecStart=/x`n"
        "image/rootfs/usr/lib/systemd/system/snd2.service" = "[Service]`nExecStart=/x`n"
        "image/rootfs/usr/lib/systemd/system/fol-a.service" = "[Service]`nExecStart=/x`n"
        "image/rootfs/usr/lib/systemd/user/fol-b.service" = "[Unit]`nConditionUser=ruya-shell`n`n[Service]`nExecStart=/x`n"
        "image/rootfs/usr/lib/systemd/user/snd3.service" = "[Unit]`nConditionUser=ruya-shell`n`n[Service]`nExecStart=/x`n"
        "image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.S3.conf" = '<busconfig><policy user="ruya-shell"><allow own="org.ruyaos.S3"/></policy><policy user="root"><allow receive_sender="org.ruyaos.S3" receive_type="signal"/></policy><policy context="default"><deny own="org.ruyaos.S3"/></policy></busconfig>'
        "image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.S1.conf" = '<busconfig><policy user="svc-s"><allow own="org.ruyaos.S1"/></policy><policy user="root"><allow send_destination="org.ruyaos.S1"/><allow receive_sender="org.ruyaos.S1" receive_type="signal"/></policy><policy context="default"><deny own="org.ruyaos.S1"/><deny send_destination="org.ruyaos.S1"/><deny receive_sender="org.ruyaos.S1" receive_type="signal"/></policy></busconfig>'
        "image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.F1.conf" = '<busconfig><policy user="root"><allow own="org.ruyaos.F1"/></policy><policy user="svc-s"><allow send_destination="org.ruyaos.F1" send_type="signal" send_path="/org/ruyaos/S1" send_interface="org.ruyaos.S1" send_member="Changed"/></policy><policy user="ruya-shell"><allow send_destination="org.ruyaos.F1"/></policy><policy context="default"><deny own="org.ruyaos.F1"/><deny send_destination="org.ruyaos.F1"/></policy></busconfig>'
        "image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.S2.conf" = '<busconfig><policy user="root"><allow own="org.ruyaos.S2"/></policy><policy user="ruya-shell"><allow receive_sender="org.ruyaos.S2" receive_type="signal"/></policy><policy context="default"><deny own="org.ruyaos.S2"/><deny receive_sender="org.ruyaos.S2" receive_type="signal"/></policy></busconfig>'
        "image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.F2.conf" = '<busconfig><policy user="ruya-shell"><allow own="org.ruyaos.F2"/></policy><policy user="root"><allow send_destination="org.ruyaos.F2"/></policy><policy context="default"><deny own="org.ruyaos.F2"/><deny send_destination="org.ruyaos.F2"/></policy></busconfig>'
        "api/dbus/org.ruyaos.S1.xml" = '<node><interface name="org.ruyaos.S1"><signal name="Changed"/><signal name="Other"/><method name="Get"/></interface></node>'
        "api/dbus/org.ruyaos.S2.xml" = '<node><interface name="org.ruyaos.S2"><signal name="Done"/></interface></node>'
        "api/dbus/org.ruyaos.S3.xml" = '<node><interface name="org.ruyaos.S3"/><interface name="org.ruyaos.S3.Sub"><signal name="Moved"/></interface></node>'
    }
    $f1 = "image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.F1.conf"; $s1 = "image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.S1.conf"
    $s2 = "image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.S2.conf"
    $f1Allow = '<allow send_destination="org.ruyaos.F1" send_type="signal" send_path="/org/ruyaos/S1" send_interface="org.ruyaos.S1" send_member="Changed"/>'
    $s2Recv = '<allow receive_sender="org.ruyaos.S2" receive_type="signal"/>'
    foreach ($c in @(
        @{ Name = "followers: the good tree (control)"; Expect = 0 },
        @{ Name = "followers: a service-user sender without the follower's signal allow"; File = $f1; From = $f1Allow; To = ""; Expect = 1 },
        @{ Name = "followers: a service-user sender whose allow names another member"; File = $f1; From = 'send_member="Changed"'; To = 'send_member="Other"'; Expect = 1 },
        @{ Name = "followers: a service-user sender whose allow names another path"; File = $f1; From = 'send_path="/org/ruyaos/S1"'; To = 'send_path="/org/ruyaos/S9"'; Expect = 1 },
        @{ Name = "followers: a service-user sender's allow undone by a later deny"; File = $f1; From = "$f1Allow</policy>"; To = "$f1Allow<deny send_destination=`"org.ruyaos.F1`"/></policy>"; Expect = 1 },
        @{ Name = "followers: a service-user sender without a service_signals entry"; NoSignals = $true; Expect = 1 },
        @{ Name = "followers: a ruya-shell sender without its allow to the follower"; File = $f1; From = '<policy user="ruya-shell"><allow send_destination="org.ruyaos.F1"/></policy>'; To = ""; Expect = 1 },
        @{ Name = "followers: a signal whose interface is in no contract file of the sender"; File = "api/dbus/org.ruyaos.S3.xml"; From = '<signal name="Moved"/>'; To = ""; Expect = 1 },
        @{ Name = "followers: a sender a drop-in makes a service user, with no allow"; Add = @{ "image/rootfs/usr/lib/systemd/system/snd2.service.d/10-user.conf" = "[Service]`nUser=svc-t`n" }; Expect = 1 },
        @{ Name = "followers: a sender with DynamicUser"; File = "image/rootfs/usr/lib/systemd/system/snd.service"; From = "User=svc-s"; To = "User=svc-s`nDynamicUser=yes"; Expect = 1 },
        @{ Name = "followers: the sender's user does not own its name"; File = $s1; From = '<policy user="svc-s"><allow own="org.ruyaos.S1"/>'; To = '<policy user="svc-x"><allow own="org.ruyaos.S1"/>'; Expect = 1 },
        @{ Name = "followers: a non-root follower without the receive allow"; File = $s2; From = $s2Recv; To = ""; Expect = 1 },
        @{ Name = "followers: a non-root follower whose receive allow is for another member"; File = $s2; From = $s2Recv; To = $s2Recv.Replace('/>', ' receive_member="Other"/>'); Expect = 1 },
        @{ Name = "followers: a non-root follower whose receive allow a later deny undoes"; File = $s2; From = $s2Recv; To = "$s2Recv<deny receive_sender=`"org.ruyaos.S2`" receive_type=`"signal`"/>"; Expect = 1 },
        @{ Name = "followers: a system follower given a User= (no receive allow, no own)"; File = "image/rootfs/usr/lib/systemd/system/fol-a.service"; From = "[Service]"; To = "[Service]`nUser=svc-f"; Expect = 1 },
        @{ Name = "followers: a user-unit follower without ConditionUser"; File = "image/rootfs/usr/lib/systemd/user/fol-b.service"; From = "ConditionUser=ruya-shell"; To = ""; Expect = 1 },
        @{ Name = "followers: a crate that follows through a path dependency, missing from the table"; Drop = 0; Expect = 1 },
        @{ Name = "followers: a crate that follows by its own MatchRule, missing from the table"; Drop = 1; Expect = 1 },
        @{ Name = "followers: a reading library that gains a MatchRule makes its user a follower (RUY-1437)"; File = "services/lib-r/src/lib.rs"; From = "fn fetch() {}"; To = "fn fetch() { MatchRule::builder().sender(NAME).build(); }"; Expect = 1 },
        @{ Name = "followers: a crate that no longer depends on the follower library (its entry stale, the library unused)"; File = "services/fol-a/Cargo.toml"; From = "lib-c = { path = `"../lib-c`" }"; To = ""; Expect = 1 },
        @{ Name = "followers: a stale entry (the crate no longer has the MatchRule, the member still named)"; File = "services/fol-b/src/main.rs"; From = "MatchRule::builder()"; To = "Other::builder()"; Expect = 1 },
        @{ Name = "followers: a MatchRule sender that is a call, not a const"; File = "services/fol-b/src/main.rs"; From = ".sender(STORE)"; To = ".sender(store())"; Expect = 1 },
        @{ Name = "followers: a MatchRule sender const with two values in the crate"; File = "services/fol-b/src/other.rs"; From = "fn other() {}"; To = "const STORE: &str = `"org.ruyaos.S3`";"; Expect = 1 },
        @{ Name = "followers: a MatchRule without a sender"; File = "services/lib-c/src/lib.rs"; From = ".sender(NAME)"; To = ""; Expect = 1 },
        @{ Name = "followers: a not_followers path that skips nothing"; ExemptPath = "services/tool/src/bin/gone"; Expect = 1 },
        @{ Name = "followers: no not_followers (a follower crate without a unit or a service using it)"; NoExempt = $true; Expect = 1 },
        @{ Name = "followers: an entry with a wildcard member"; Set = @{ i = 0; k = "member"; v = "*" }; Expect = 1 },
        @{ Name = "followers: an entry whose member the contract does not declare (allowed alike)"; Set = @{ i = 0; k = "member"; v = "Gone" }; File = $f1; From = 'send_member="Changed"'; To = 'send_member="Gone"'; SigMember = "Gone"; Expect = 1 },
        @{ Name = "followers: an entry whose member the follower's source never names"; Set = @{ i = 0; k = "member"; v = "Other" }; File = $f1; From = 'send_member="Changed"'; To = 'send_member="Other"'; SigMember = "Other"; Expect = 1 },
        @{ Name = "followers: an entry without a reason"; Set = @{ i = 1; k = "reason"; v = "" }; Expect = 1 },
        @{ Name = "followers: no signal_followers table"; NoTable = $true; Expect = 1 })) {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-followers-" + [guid]::NewGuid().ToString("N"))
        $files = @{}; foreach ($k in $tree.Keys) { $files[$k] = $tree[$k] }
        if ($c.Add) { foreach ($k in $c.Add.Keys) { $files[$k] = $c.Add[$k] } }
        if ($c.File) {
            $changed = $files[$c.File].Replace($c.From, $c.To)
            if ($changed -ceq $files[$c.File]) { Write-Host "FAIL: self-test fixture for $($c.Name) did not change"; $bad++ }
            $files[$c.File] = $changed
        }
        foreach ($k in $files.Keys) {
            $p = Join-Path $dir $k
            New-Item -ItemType Directory -Force (Split-Path -Parent $p) | Out-Null
            [IO.File]::WriteAllText($p, $files[$k])
        }
        $entries = @(
            @{ sender = "snd.service"; name = "org.ruyaos.S1"; path = "/org/ruyaos/S1"; interface = "org.ruyaos.S1"; member = "Changed"; follower = "fol-a"; follower_name = "org.ruyaos.F1"; reason = "fixture" },
            @{ sender = "snd2.service"; name = "org.ruyaos.S2"; path = "/org/ruyaos/S2"; interface = "org.ruyaos.S2"; member = "Done"; follower = "fol-b"; follower_name = "org.ruyaos.F2"; reason = "fixture" },
            @{ sender = "snd3.service"; name = "org.ruyaos.S3"; path = "/org/ruyaos/S3"; interface = "org.ruyaos.S3.Sub"; member = "Moved"; follower = "fol-a"; follower_name = "org.ruyaos.F1"; reason = "fixture" })
        if ($c.Set) { $entries[$c.Set.i][$c.Set.k] = $c.Set.v }
        if ($null -ne $c.Drop) { $entries = @($entries | Select-Object -Index @(@(0..($entries.Count - 1)) | Where-Object { $_ -ne $c.Drop })) }
        $exempt = @(if (-not $c.NoExempt) { @{ path = $(if ($c.ExemptPath) { $c.ExemptPath } else { "services/tool/src/bin/probe" }); reason = "fixture" } })
        $table = @{ Followers = $entries; NotFollowers = $exempt; Problem = $(if ($c.NoTable) { "no signal_followers table" } else { $null }) }
        $sigs = @(if (-not $c.NoSignals) { @{ user = "svc-s"; destination = "org.ruyaos.F1"; path = "/org/ruyaos/S1"; interface = "org.ruyaos.S1"; member = $(if ($c.SigMember) { $c.SigMember } else { "Changed" }); reason = "fixture" } })
        $got = @(Test-SignalFollowers $dir $table $sigs (Join-Path $dir "api/dbus"))
        if (($got.Count -gt 0) -ne ($c.Expect -gt 0)) { Write-Host "FAIL: self-test: signal followers $(if ($c.Expect) {'accepted'} else {'refused'}) $($c.Name)$(if ($got.Count) { ': ' + ($got -join ' | ') })"; $bad++ }
        Remove-Item -Recurse -Force $dir
    }
    # Rule 2's follower receives (RUY-1137) come from rule 6's table and the follower units' users: a root follower
    # (fol-a) and a user unit of ruya-shell (fol-b) give none; fol-a as its own user gives exactly its one signal.
    foreach ($t in @(
        @{ Name = "followers of root and ruya-shell receive through their own policies (control)"; User = $null; Want = "" },
        @{ Name = "a follower with its own user"; User = "svc-f"; Want = "svc-f org.ruyaos.S1 /org/ruyaos/S1 org.ruyaos.S1 Changed" })) {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-receives-" + [guid]::NewGuid().ToString("N"))
        foreach ($k in $tree.Keys) {
            $p = Join-Path $dir $k
            New-Item -ItemType Directory -Force (Split-Path -Parent $p) | Out-Null
            $text = $tree[$k]
            if ($t.User -and $k -ceq "image/rootfs/usr/lib/systemd/system/fol-a.service") { $text = $text.Replace("[Service]", "[Service]`nUser=$($t.User)") }
            [IO.File]::WriteAllText($p, $text)
        }
        $table = @{ Followers = @(
            @{ sender = "snd.service"; name = "org.ruyaos.S1"; path = "/org/ruyaos/S1"; interface = "org.ruyaos.S1"; member = "Changed"; follower = "fol-a"; follower_name = "org.ruyaos.F1"; reason = "fixture" },
            @{ sender = "snd2.service"; name = "org.ruyaos.S2"; path = "/org/ruyaos/S2"; interface = "org.ruyaos.S2"; member = "Done"; follower = "fol-b"; follower_name = "org.ruyaos.F2"; reason = "fixture" }); NotFollowers = @(); Problem = $null }
        $got = (@(Get-FollowerReceives $dir $table) | ForEach-Object { "$($_.user) $($_.sender) $($_.path) $($_.interface) $($_.member)" }) -join " | "
        if ($got -cne $t.Want) { Write-Host "FAIL: self-test: follower receives for $($t.Name): got '$got', want '$($t.Want)'"; $bad++ }
        Remove-Item -Recurse -Force $dir
    }
    # The real tree's exact allows of the manager door's GameData1 follower (RUY-1677), each widened by dropping its
    # member: rules 2 and 7 (method_callers, the follower receives) and the service_signals rule must refuse every one
    # with the real baseline and contracts; the tree unchanged is the control.
    $gdConf = "org.ruyaos.GameData1.conf"; $platConf = "org.ruyaos.Platform1.conf"
    $widened = @(@{ File = ""; Exact = "" })
    foreach ($m in @("ListJobs", "CancelJob", "ImportAvailable")) {
        $widened += @{ File = $gdConf; Exact = "<allow send_destination=`"org.ruyaos.GameData1`" send_type=`"method_call`" send_path=`"/org/ruyaos/GameData1`" send_interface=`"org.ruyaos.GameData1`" send_member=`"$m`"/>"; Attr = " send_member=`"$m`"" }
    }
    foreach ($m in @("EntriesChanged", "JobChanged", "ImportAvailableChanged")) {
        $widened += @{ File = $gdConf; Exact = "<allow receive_sender=`"org.ruyaos.GameData1`" receive_type=`"signal`" receive_path=`"/org/ruyaos/GameData1`" receive_interface=`"org.ruyaos.GameData1`" receive_member=`"$m`"/>"; Attr = " receive_member=`"$m`"" }
        $widened += @{ File = $platConf; Exact = "<allow send_destination=`"org.ruyaos.Platform1`" send_type=`"signal`" send_path=`"/org/ruyaos/GameData1`" send_interface=`"org.ruyaos.GameData1`" send_member=`"$m`"/>"; Attr = " send_member=`"$m`"" }
    }
    foreach ($w in $widened) {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-widened-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force $dir | Out-Null
        foreach ($f in Get-ChildItem -File $policyDir) {
            $text = [IO.File]::ReadAllText($f.FullName)
            if ($w.File -and $f.Name -ceq $w.File) {
                # The first one only: ruya-library's EntriesChanged receive below ruya-platform's is the same text.
                $at = $text.IndexOf($w.Exact, [StringComparison]::Ordinal)
                if ($at -lt 0) { Write-Host "FAIL: self-test: the real $($w.File) lacks $($w.Exact)"; $bad++ }
                else { $text = $text.Remove($at, $w.Exact.Length).Insert($at, $w.Exact.Replace($w.Attr, "")) }
            }
            [IO.File]::WriteAllText((Join-Path $dir $f.Name), $text)
        }
        $got = Test-BusPolicies $dir $apiDir $publicDoors.Doors $serviceSignals $methodCallers.Callers $followerReceives 6>$null
        $name = $(if ($w.File) { "$($w.File) widened: $($w.Exact.Replace($w.Attr, ''))" } else { "the real policies (control)" })
        if (($got -gt 0) -ne [bool]$w.File) { Write-Host "FAIL: self-test: $(if ($w.File) {'accepted'} else {'refused'}) $name"; $bad++ }
        Remove-Item -Recurse -Force $dir
    }
    if ($bad -eq 0) { Write-Host "ok: each bus policy rule refuses its fixture" }
}
if ($bad -gt 0) { exit 1 }
exit 0
