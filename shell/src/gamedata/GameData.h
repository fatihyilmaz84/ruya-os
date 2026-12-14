#pragma once

#include "GameDataBackend.h"

#include <QObject>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

// QML face of org.ruyaos.GameData1's shell-only calls (ADR-048 A10-A12): the shell deletes, counts
// and lists the ROM collection's entries (what the ROM door's card and picker show, A11.3) and reads
// the systems with their counts; Import and the job list join with RUY-1492. Backend: RUYA_SERVICES
// picks it (ServicesChoice.h).
//
// Every call returns its number and its result signal repeats it, so a caller finds its own answer
// (the manager requests and the import sheet share this singleton). A status is the XML's: "ok",
// "invalid-argument", "busy" or "failed" (a call that fails on the bus is "failed").
class GameData : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit GameData(std::unique_ptr<GameDataBackend> backend, QObject *parent = nullptr);
    ~GameData() override;

    static GameData *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    bool isMock() const { return m_backend->isMock(); }

    // Deletes the entries `ids` (the player confirmed). Answered by deleteFinished.
    Q_INVOKABLE quint64 deleteEntries(const QStringList &ids);
    // How many entries `filter` takes and their bytes (ListEntries' filter: `system`, `sha1s`,
    // `ids`; empty is the whole collection). Answered by countFinished.
    Q_INVOKABLE quint64 countEntries(const QVariantMap &filter);
    // One page of the entries `filter` takes, as gameDataEntry() shapes them: ordered by system,
    // title, id (the service's order; the shell sorts and searches what it holds). `filter` as
    // countEntries; `limit` is capped at 500 by the service. A "hash" request's matches are
    // { system, sha1s } (none, one or several entries: one per distinct primary sha1 it holds).
    // Answered by entriesFinished.
    Q_INVOKABLE quint64 listEntries(const QVariantMap &filter, int offset, int limit);
    // Every system of systems.toml with its entry count and bytes (ManageSystems): the card's systems
    // line for "all" in one call. Answered by systemCountsFinished.
    Q_INVOKABLE quint64 systemCounts();

    // Tests only, and only with the mock backend (otherwise no-ops).
    Q_INVOKABLE void mockReset();
    // Every call after this is answered `status` and changes nothing; "" ends it.
    Q_INVOKABLE void mockFault(const QString &status);
    // Replies arrive after `ms`; mockPendingReplies() counts those still on their way.
    Q_INVOKABLE void mockReplyDelay(int ms);
    Q_INVOKABLE int mockPendingReplies() const;
    // The collection: { id: bytes }.
    Q_INVOKABLE void mockSetEntries(const QVariantMap &entries);
    Q_INVOKABLE QVariantMap mockEntries() const;
    // The calls that reached the service, in order: { op: "delete", ids }, { op: "count", filter },
    // { op: "list", filter, offset, limit } or { op: "systems" }.
    Q_INVOKABLE QVariantList mockCalls() const;

signals:
    void deleteFinished(quint64 call, const QString &status, const QStringList &removed);
    void countFinished(quint64 call, const QString &status, quint64 entries, quint64 bytes);
    // `entries`: gameDataEntry() maps, in the service's order.
    void entriesFinished(quint64 call, const QString &status, const QVariantList &entries);
    // `systems`: { id, name, entries, bytes } each, in systems.toml's order.
    void systemCountsFinished(quint64 call, const QString &status, const QVariantList &systems);

private:
    std::unique_ptr<GameDataBackend> m_backend;
    quint64 m_calls = 0;
};
