#pragma once

#include <QHash>
#include <QJsonObject>
#include <QMap>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <functional>
#include <utility>

// The controller profile members of org.ruyaos.Input1 in memory (RUY-42), for MockInputBackend:
// the service's rules in brief (services/ruya-inputd/src/book.rs and profile.rs). The built-ins
// "default" and "nintendo"; per console profile the stored profiles and the assignments, by scope
// ("global", or an item id) and slot (RUY-545: "" all controllers, "family:<f>", "device:<id>"; a pad
// takes the most specific of each scope, the item's over its app's over all games');
// SaveProfile's refusals (a built-in id or scope, a layout that is no built-in, a 257th profile); the
// summary keys of the XML. Validation covers the top level, ids, names, scope, inherits, match, mappings (inputs, targets, button and axis
// codes), settings (ranges, curves, inner + outer < 1), the list limits and the 64 KiB cap; the
// complete rules are the service's (its Rust tests and tests/profile_schema.rs).
class MockInputProfiles
{
public:
    // The family of a connected pad ("" when it has none), or a null string when no pad has that id.
    using FamilyOf = std::function<QString(const QString &deviceId)>;
    using AppIdOk = std::function<bool(const QString &appId)>;

    // For a temporary guest the signed-in profile, whose controls of a game it has; a null string for
    // everybody else.
    using LeadOf = std::function<QString(const QString &console)>;

    MockInputProfiles(FamilyOf familyOf, AppIdOk appIdOk, LeadOf leadOf);

    // One call of the table (InputProfileCalls.h): `args` by in-argument name, the reply by
    // out-argument name. `changed` is set to the console profiles whose profiles changed.
    QVariantMap call(const QString &method, const QVariantMap &args, QStringList *changed);
    // Whether the app `appId` can run `item`: an item id, and for a "flatpak:" one that app's. Both may be "".
    bool runs(const QString &appId, const QString &item) const { return running(appId, item, nullptr); }
    void reset();
    // The console profiles with a directory in the service's store (RUY-468): one is made by the
    // first write (a save, an assignment, a Confirm button) and goes with ForgetConsoleProfile.
    QStringList stored() const;
    void noteStored(const QString &console) { m_stored.insert(console); }

private:
    using Place = std::pair<QString, QString>; // scope ("global" or an item id), slot
    struct Shelf
    {
        QMap<QString, QJsonObject> profiles;
        QMap<Place, QString> assigned; // AssignProfile's scope and scope_id -> profile id
    };

    // The slot a profile's match names: "device:<id>", else "family:<f>", else "".
    static QString slotOf(const QJsonObject &p);
    // Its scope as AssignProfile's: "global" (also of a built-in), or the item.
    static QString scopeOf(const QJsonObject &p);
    // Whether an item can have controls of its own (not the Steam client's games, nor the image's apps).
    bool hasControls(const QString &item) const;
    // Whether ForgetItemControls takes it (ruya_ids parse_item).
    bool isItem(const QString &item) const;
    // Every profile and assignment of `item` leaves the shelf; true when there was something.
    static bool forgetItem(Shelf &shelf, const QString &item);
    // The item and the app above all games, most specific first; false for an item that is none of this app.
    bool running(const QString &appId, const QString &item, QStringList *scopes) const;
    // A scope_id: "", "family:<one of the families>", "device:<a device id>".
    static bool validSlot(const QString &scopeId);

    static QStringList validate(const QString &text, QJsonObject *out);
    const QJsonObject *profile(const QString &console, const QString &id) const;
    // The profiles that apply, most specific first, each with the layout it names, and "default" under them.
    QList<QJsonObject> chain(const QList<QJsonObject> &applying) const;
    QVariantMap summary(const QString &console, const QJsonObject &p) const;
    // The profile in force for `scope` on a pad, or null.
    const QJsonObject *applying(const QString &console, const QString &scope, const QString &family, const QString &device) const;

    FamilyOf m_familyOf;
    AppIdOk m_appIdOk;
    LeadOf m_leadOf;
    QMap<QString, QJsonObject> m_builtins;
    QHash<QString, Shelf> m_shelves;
    QSet<QString> m_stored;
};
