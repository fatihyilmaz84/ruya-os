#pragma once

#include <QList>
#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

#include <cstring>

// The ONE table of what RuyaPlatform binds of api/dbus/org.ruyaos.Platform1.xml (RUY-1407, ADR-015 A3.1):
// every member and signal of Lifecycle and RomsManage that ruya-platform serves, each argument with its
// D-Bus name and signature, the QML name the facade gives it, and the records' key tables. The D-Bus
// backend marshals and unmarshals by it (DBusDoorBackend), the mocks reply through it (DoorBackend::reply)
// and tst_platform_contract compares it with the XML (QXmlStreamReader) and with the facades'
// meta-objects, so the binding cannot drift from the contract without a red test.
namespace ruya::platform1 {

inline constexpr char Service[] = "org.ruyaos.Platform1";
inline constexpr char ObjectPath[] = "/org/ruyaos/Platform1";
inline constexpr char LifecycleInterface[] = "org.ruyaos.Platform1.Lifecycle";
inline constexpr char RomsManageInterface[] = "org.ruyaos.Platform1.RomsManage";

enum class Kind { Method, Signal };

// One member. Arguments are "name:signature" separated by spaces, in the XML's order: `in` holds a
// method's in-arguments or a signal's arguments, `out` a method's out-arguments (status first). `qml` is
// the facade's name for it: a method is a Q_INVOKABLE that returns its call id and answers with the
// signal `<qml>Finished(call, status, <out-arguments after status>)`; a D-Bus signal is the QML signal
// `<qml>(<arguments>)`. "" when the facade has no member of the name: the binding calls it itself (OpenArt, whose
// answer RomsManage.artUrl()'s pictures are made of). Argument names become lowerCamel (frozen_ms: frozenMs). `record` names the
// Records entry each a{sv} value of the member is rebuilt from ("" when it carries none).
struct Member
{
    const char *interface;
    const char *name;
    Kind kind;
    const char *in;
    const char *out;
    const char *qml;
    const char *record;
};

inline constexpr Member Members[] = {
    // org.ruyaos.Platform1.Lifecycle (public, experimental). `register` is a reserved word in C++, so
    // Register's QML name says what it does.
    {LifecycleInterface, "Register", Kind::Method, "", "status:s", "registerInstance", ""},
    {LifecycleInterface, "SaveDone", Kind::Method, "", "status:s", "saveDone", ""},
    {LifecycleInterface, "Background", Kind::Signal, "", "", "background", ""},
    {LifecycleInterface, "Resume", Kind::Signal, "frozen_ms:t", "", "resume", ""},
    {LifecycleInterface, "Stopping", Kind::Signal, "deadline_ms:u", "", "stopping", ""},

    // org.ruyaos.Platform1.RomsManage (public, first-party only, experimental: RUY-1390). `delete` is reserved too.
    // Declared in the XML, not served, so not bound: Move, AddLocation, RemoveLocation (tst_platform_contract's
    // NotBuilt list).
    {RomsManageInterface, "ListEntries", Kind::Method, "filter:a{sv} offset:u limit:u", "status:s entries:aa{sv}", "listEntries", "ManageEntry"},
    {RomsManageInterface, "ListSystems", Kind::Method, "", "status:s systems:a(ssut)", "listSystems", ""},
    {RomsManageInterface, "Candidates", Kind::Method, "id:s query:s", "status:s candidates:aa{sv}", "candidates", "Candidate"},
    {RomsManageInterface, "FixMatch", Kind::Method, "id:s fix:a{sv}", "status:s", "fixMatch", ""},
    {RomsManageInterface, "SetSystem", Kind::Method, "ids:as system:s", "status:s kept:aa{sv}", "setSystem", "KeptEntry"},
    {RomsManageInterface, "Delete", Kind::Method, "ids:as", "status:s request:s", "deleteEntries", ""},
    {RomsManageInterface, "StartImport", Kind::Method, "args:a{sv}", "status:s request:s", "startImport", ""},
    {RomsManageInterface, "Play", Kind::Method, "id:s", "status:s request:s", "play", ""},
    {RomsManageInterface, "HasApp", Kind::Method, "id:s", "status:s has_app:b", "hasApp", ""},
    {RomsManageInterface, "DefaultApp", Kind::Method, "system:s", "status:s name:s chosen:b installed:b", "defaultApp", ""},
    {RomsManageInterface, "ChooseDefaultApp", Kind::Method, "system:s", "status:s request:s", "chooseDefaultApp", ""},
    {RomsManageInterface, "ListLocations", Kind::Method, "", "status:s locations:aa{sv}", "listLocations", "Location"},
    {RomsManageInterface, "GetSettings", Kind::Method, "", "status:s settings:a{sv}", "getSettings", "Settings"},
    {RomsManageInterface, "SetSetting", Kind::Method, "key:s value:v", "status:s", "setSetting", ""},
    {RomsManageInterface, "ListJobs", Kind::Method, "", "status:s jobs:aa{sv}", "listJobs", "ManageJob"},
    {RomsManageInterface, "CancelJob", Kind::Method, "job:s", "status:s", "cancelJob", ""},
    {RomsManageInterface, "ImportAvailable", Kind::Method, "", "status:s available:b", "importAvailable", ""},
    {RomsManageInterface, "OpenArt", Kind::Method, "ids:as", "status:s art:a(ssh)", "", ""},
    {RomsManageInterface, "DeleteArtwork", Kind::Method, "", "status:s", "deleteArtwork", ""},
    {RomsManageInterface, "ManageResponse", Kind::Signal, "request:s status:s job:s", "", "manageResponse", ""},
    {RomsManageInterface, "EntriesChanged", Kind::Signal, "added:as removed:as changed:as", "", "entriesChanged", ""},
    {RomsManageInterface, "JobChanged", Kind::Signal, "job:a{sv}", "", "jobChanged", "ManageJob"},
    {RomsManageInterface, "LocationsChanged", Kind::Signal, "", "", "locationsChanged", ""},
    {RomsManageInterface, "ImportAvailableChanged", Kind::Signal, "available:b", "", "importAvailableChanged", ""},
};

// A record (a{sv}) of the XML's comment blocks ("<name> record (a{sv}), keys:"): its keys with their
// signatures. Every record either backend delivers keeps only these keys (servedRecord), as the service
// rebuilds every record from its own table.
struct Record
{
    const char *name;
    const char *keys;
};

inline constexpr Record Records[] = {
    {"ManageEntry", "id:s title:s system:s region:s hashes:a{ss} header:u members:a(sta{ss}) discs:u available:b identified:b art:s location:s match:s added:t missing:as"},
    {"Candidate", "match:s title:s system:s region:s"},
    {"KeptEntry", "id:s reason:s twin:s twin_title:s"},
    {"Location", "id:s name:s kind:s present:b read_only:b entries:u needs_system:u bytes:t free:t"},
    {"Settings", "artwork:b"},
    {"ManageJob", "id:s kind:s title:s state:s status:s reason:s phase:s percent:u bytes_done:t bytes_total:t rate_bps:t eta_s:u started:x finished:x added:u bytes_added:t duplicates:u not_games:u problems:u mine:b"},
};

// A struct the XML names its fields of in prose: the binding hands it to QML as a map with these keys,
// in the struct's order (ListSystems' "(id, name, entries, bytes)", a ManageEntry member's "(its file
// name, its size, its hashes)", OpenArt's "(the entry's id, its art token, one fd of a WebP image)").
struct Struct
{
    const char *signature;
    const char *fields;
};

inline constexpr Struct Structs[] = {
    {"(ssut)", "id name entries bytes"},
    {"(sta{ss})", "name size hashes"},
    {"(ssh)", "id token file"},   // file: a DoorFilePtr (DoorFile.h)
};

struct Arg
{
    QString name;
    QString signature;
};

// "name:sig name:sig" as a list.
inline QList<Arg> args(const char *spec)
{
    QList<Arg> out;
    const QStringList parts = QString::fromLatin1(spec).split(QLatin1Char(' '), Qt::SkipEmptyParts);
    for (const QString &part : parts) {
        const qsizetype colon = part.indexOf(QLatin1Char(':'));
        out.append({part.left(colon), part.mid(colon + 1)});
    }
    return out;
}

inline const Member *member(const char *interface, const char *name)
{
    for (const Member &m : Members) {
        if (std::strcmp(m.interface, interface) == 0 && std::strcmp(m.name, name) == 0)
            return &m;
    }
    return nullptr;
}

inline const Record *record(const char *name)
{
    for (const Record &r : Records) {
        if (name && std::strcmp(r.name, name) == 0)
            return &r;
    }
    return nullptr;
}

inline const Struct *structOf(const QString &signature)
{
    for (const Struct &s : Structs) {
        if (signature == QLatin1String(s.signature))
            return &s;
    }
    return nullptr;
}

// frozen_ms: frozenMs (the facades' parameter names).
inline QString lowerCamel(const QString &name)
{
    QString out;
    bool upper = false;
    for (const QChar c : name) {
        if (c == QLatin1Char('_')) {
            upper = true;
            continue;
        }
        out.append(upper ? c.toUpper() : c);
        upper = false;
    }
    return out;
}

// The value QML sees for an argument of `signature` that has none (a failed call's out-arguments).
inline QVariant emptyValue(const QString &signature)
{
    if (signature == QLatin1String("s"))
        return QString();
    if (signature == QLatin1String("b"))
        return false;
    if (signature == QLatin1String("u"))
        return 0u;
    if (signature == QLatin1String("t") || signature == QLatin1String("x"))
        return 0.0;
    if (signature == QLatin1String("as"))
        return QStringList();
    if (signature.startsWith(QLatin1String("a{")))
        return QVariantMap();
    if (signature.startsWith(QLatin1Char('a')))
        return QVariantList();
    return QVariant();
}

// `value` with only the keys of `rec` (a record from either backend: a key the table does not name
// never reaches QML).
inline QVariantMap servedRecord(const Record &rec, const QVariantMap &value)
{
    QVariantMap out;
    for (const Arg &key : args(rec.keys)) {
        const auto it = value.constFind(key.name);
        if (it != value.constEnd())
            out.insert(key.name, it.value());
    }
    return out;
}

// A value QML passed in, as the contract carries it: a JS array of strings is a QStringList (`as`), in
// a map too (a filter's `ids`), so both backends see `as` and never `av`.
inline QVariant contractValue(const QVariant &value)
{
    if (value.metaType().id() == QMetaType::QVariantList) {
        const QVariantList list = value.toList();
        QStringList strings;
        for (const QVariant &v : list) {
            if (v.metaType().id() != QMetaType::QString)
                return value;
            strings.append(v.toString());
        }
        return strings;
    }
    if (value.metaType().id() == QMetaType::QVariantMap) {
        QVariantMap map = value.toMap();
        for (auto it = map.begin(); it != map.end(); ++it)
            it.value() = contractValue(it.value());
        return map;
    }
    return value;
}

} // namespace ruya::platform1
