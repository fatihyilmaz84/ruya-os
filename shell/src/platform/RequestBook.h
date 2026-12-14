#pragma once

#include <QHash>
#include <QList>
#include <QString>
#include <QStringList>

// What Platform keeps for one kind of request the player answers (the manager door's and the ROM
// door's are two books, ADR-048 A11.3 and A12.4): the queue, oldest first, whose first request is
// the one shown; the requests dealt with, so each is answered once and a read-back that lists one
// again does not bring it back; and what each answer said while its reply has not come.
//
// `Entry` has `info.request` (its id) and `seq` (its arrival number, from nextSeq()).
template<typename Entry>
class RequestBook
{
public:
    QList<Entry> queue;
    QHash<QString, QString> answered; // request -> the status or choice sent, until the service replies

    int indexOf(const QString &request) const
    {
        for (qsizetype i = 0; i < queue.size(); ++i) {
            if (queue.at(i).info.request == request)
                return int(i);
        }
        return -1;
    }

    // Answered, or ended by the service: nothing more is owed or accepted for it.
    bool handled(const QString &request) const { return m_handled.contains(request); }
    // A request heard before: handled or queued.
    bool known(const QString &request) const { return handled(request) || indexOf(request) >= 0; }

    void rememberHandled(const QString &request)
    {
        m_handled.append(request);
        if (m_handled.size() > MaxRemembered)
            m_handled.removeFirst();
    }
    // The service did not take an answer and keeps the request open: it may be answered again.
    void forget(const QString &request) { m_handled.removeAll(request); }

    quint64 nextSeq() { return ++m_seq; }

    // Drops the queue and what was remembered (tests only). The arrival numbers go on counting.
    void clear()
    {
        queue.clear();
        m_handled.clear();
        answered.clear();
    }

private:
    static constexpr qsizetype MaxRemembered = 256;

    QStringList m_handled; // newest last
    quint64 m_seq = 0;
};
