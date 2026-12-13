#pragma once

#include "GameDataBackend.h"

#include <QObject>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

// QML face of org.ruyaos.GameData1's shell-only calls (ADR-048 A10-A12): the shell deletes and
// counts the ROM collection's entries; Import and the job list join with RUY-1492. Backend:
// RUYA_SERVICES picks it (ServicesChoice.h).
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
    // The calls that reached the service, in order: { op: "delete", ids } or { op: "count", filter }.
    Q_INVOKABLE QVariantList mockCalls() const;

signals:
    void deleteFinished(quint64 call, const QString &status, const QStringList &removed);
    void countFinished(quint64 call, const QString &status, quint64 entries, quint64 bytes);

private:
    std::unique_ptr<GameDataBackend> m_backend;
    quint64 m_calls = 0;
};
