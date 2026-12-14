#include "MockGameDataBackend.h"

#include <QTimer>

namespace {
constexpr qsizetype MaxIds = 500; // GameData1: 1 to 500 ids
}

MockGameDataBackend::MockGameDataBackend(QObject *parent)
    : GameDataBackend(parent)
{
    reset();
}

void MockGameDataBackend::reset()
{
    constexpr quint64 MiB = 1024 * 1024;
    m_entries = {{QStringLiteral("00000000000000000000000000000001"), 4 * MiB},
                 {QStringLiteral("00000000000000000000000000000002"), 700 * MiB},
                 {QStringLiteral("00000000000000000000000000000003"), 32 * MiB}};
    m_calls.clear();
    m_fault.clear();
    m_delay = 0;
}

template<typename F> void MockGameDataBackend::later(F &&reply)
{
    ++m_pending;
    QTimer::singleShot(qMax(0, m_delay), this, [this, reply = std::forward<F>(reply)] {
        --m_pending;
        reply();
    });
}

void MockGameDataBackend::deleteEntries(quint64 call, const QStringList &ids)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("delete")}, {QStringLiteral("ids"), ids}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    if (m_fault.isEmpty() && (ids.isEmpty() || ids.size() > MaxIds))
        status = QStringLiteral("invalid-argument");
    QStringList removed;
    if (status == QLatin1String("ok")) {
        for (const QString &id : ids) {
            if (m_entries.remove(id) > 0)
                removed.append(id);
        }
    }
    later([this, call, status, removed] { emit deleteFinished(call, status, removed); });
}

void MockGameDataBackend::countEntries(quint64 call, const QVariantMap &filter)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("count")}, {QStringLiteral("filter"), filter}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    const bool known = filter.isEmpty() || (filter.size() == 1 && filter.contains(QStringLiteral("ids")));
    if (m_fault.isEmpty() && !known)
        status = QStringLiteral("invalid-argument");
    quint64 entries = 0;
    quint64 bytes = 0;
    if (status == QLatin1String("ok")) {
        const bool all = filter.isEmpty();
        const QStringList wanted = filter.value(QStringLiteral("ids")).toStringList();
        if (!all && (wanted.isEmpty() || wanted.size() > MaxIds))
            status = QStringLiteral("invalid-argument");
        for (auto it = m_entries.cbegin(); status == QLatin1String("ok") && it != m_entries.cend(); ++it) {
            if (all || wanted.contains(it.key())) {
                ++entries;
                bytes += it.value();
            }
        }
    }
    later([this, call, status, entries, bytes] { emit countFinished(call, status, entries, bytes); });
}
