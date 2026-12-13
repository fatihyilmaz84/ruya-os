#pragma once

#include "GameDataBackend.h"

#include <QMap>
#include <QVariantList>

// In-memory GameData1 as the service answers Delete and CountEntries: a small collection of
// entries (id and size in bytes), an id no entry has left out of `removed`, 1 to 500 ids, an
// answer on the next event loop turn like D-Bus. The filter of CountEntries takes the key `ids`
// only (the service's `system` and `sha1s` join when something needs them); an empty filter is the
// whole collection.
class MockGameDataBackend final : public GameDataBackend
{
    Q_OBJECT

public:
    explicit MockGameDataBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void deleteEntries(quint64 call, const QStringList &ids) override;
    void countEntries(quint64 call, const QVariantMap &filter) override;

    // Tests only. Every call after this answers `status` and changes nothing ("busy", "failed",
    // "invalid-argument"); "" is the service answering normally again.
    void setFault(const QString &status) { m_fault = status; }
    // Replies arrive after `ms` (0: next turn); the number still on their way.
    void setReplyDelay(int ms) { m_delay = ms; }
    int pendingReplies() const { return m_pending; }
    // The collection: entry id -> bytes.
    void setEntries(const QMap<QString, quint64> &entries) { m_entries = entries; }
    QMap<QString, quint64> entries() const { return m_entries; }
    // The calls that reached the service, in order: {op: "delete", ids} or {op: "count", filter}.
    QVariantList calls() const { return m_calls; }
    void reset();

private:
    template<typename F> void later(F &&reply);

    QMap<QString, quint64> m_entries;
    QVariantList m_calls;
    QString m_fault;
    int m_delay = 0;
    int m_pending = 0;
};
