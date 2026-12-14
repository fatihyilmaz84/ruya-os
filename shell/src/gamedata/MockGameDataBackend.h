#pragma once

#include "GameDataBackend.h"

#include <QMap>
#include <QVariantList>

// In-memory GameData1 as the service answers Delete, CountEntries, ListEntries and ManageSystems: a
// collection of entries (the service's Entry records, ordered by system, title, id), an id no entry
// has left out of `removed`, 1 to 500 ids to delete, the filter keys `system`, `sha1s` and `ids`
// checked as the service checks them (a key, a type or a value outside the grammar is
// "invalid-argument"; an empty list takes nothing), an answer on the next event loop turn like D-Bus.
//
// The default collection has 42 entries of five systems: three that older tests name (ids ...01 to
// ...03 with 4, 700 and 32 MiB), a 3-disc set, an incomplete set (one disc missing), an
// unidentified file (no region) and generated ones. The records carry `identified` and `missing`
// too: the service's Entry record does not serve them yet (see gameDataEntry()), the mock does so
// the picker's states can be built and tested.
class MockGameDataBackend final : public GameDataBackend
{
    Q_OBJECT

public:
    explicit MockGameDataBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void deleteEntries(quint64 call, const QStringList &ids) override;
    void countEntries(quint64 call, const QVariantMap &filter) override;
    void listEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit) override;
    void systemCounts(quint64 call) override;

    // Tests only. Every call after this answers `status` and changes nothing ("busy", "failed",
    // "invalid-argument"); "" is the service answering normally again.
    void setFault(const QString &status) { m_fault = status; }
    // Replies arrive after `ms` (0: next turn); the number still on their way.
    void setReplyDelay(int ms) { m_delay = ms; }
    int pendingReplies() const { return m_pending; }
    // The collection as entry id -> bytes (all members); setting it replaces the collection with one
    // single-file entry of the "snes" system per id.
    void setEntries(const QMap<QString, quint64> &entries);
    QMap<QString, quint64> entries() const;
    // The calls that reached the service, in order: {op: "delete", ids}, {op: "count", filter},
    // {op: "list", filter, offset, limit} or {op: "systems"}.
    QVariantList calls() const { return m_calls; }
    void reset();

private:
    template<typename F> void later(F &&reply);
    // Does `filter` hold for every key it gives (false when the service would refuse the filter)?
    // `taken` gets the records it takes.
    bool takes(const QVariantMap &filter, QList<QVariantMap> *taken) const;

    QList<QVariantMap> m_records; // the service's Entry records (plus identified, missing)
    QVariantList m_calls;
    QString m_fault;
    int m_delay = 0;
    int m_pending = 0;
};
