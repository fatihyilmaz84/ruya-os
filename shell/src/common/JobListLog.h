#pragma once

#include "RequestSequence.h"

#include <QHash>
#include <QList>
#include <QString>
#include <QtGlobal>

#include <algorithm>
#include <functional>
#include <type_traits>
#include <utility>

// The job of that id in a book's list, or nullptr. A job's `id` is a member or a method.
template<typename Jobs>
auto findJob(Jobs &jobs, const QString &id) -> decltype(&*jobs.begin())
{
    using Job = std::remove_cv_t<std::remove_reference_t<decltype(*jobs.begin())>>;
    const auto it = std::find_if(jobs.begin(), jobs.end(), [&id](const Job &job) { return std::invoke(&Job::id, job) == id; });
    return it == jobs.end() ? nullptr : &*it;
}

// A job's newer record takes the place of the one the list has; a job the list lacks is new and comes last.
template<typename Job>
void putJob(QList<Job> &jobs, const Job &job)
{
    if (Job *known = findJob(jobs, std::invoke(&Job::id, job)))
        *known = job;
    else
        jobs.append(job);
}

// The ListJobs half of a job book (store/JobBook.h, gamedata/GameDataJobBook.h): a ListJobs reply is
// a snapshot from before the signals that reached the shell after its request was sent, and replies
// can arrive out of order or fail. The book tells this log every request it sends (listSent), every
// job signal it receives (signalled) and every outcome (listFailed, listAnswered); listAnswered says
// whether the reply is the newest outcome so far and hands back the signals that came after its
// request, oldest first, which the book applies over the snapshot (putJob). Signals are kept only while a list
// is pending. Header-only; `Signal` is whatever the book needs to replay.
template<typename Signal>
class JobListLog
{
public:
    // A ListJobs request was sent: its number.
    quint64 listSent()
    {
        const quint64 request = m_seq.begin();
        ++m_lists;
        m_since.insert(request, m_signals);
        return request;
    }

    // A job signal arrived (in the order the shell received them).
    void signalled(const Signal &signal)
    {
        ++m_signals;
        if (m_lists > 0)
            m_log.append({m_signals, signal});
    }

    // The request failed. A failure is an outcome too: a reply to an older request after it is stale.
    void listFailed(quint64 request)
    {
        m_seq.fail(request);
        end(request);
    }

    // The request was answered. False: a newer outcome was applied already (drop the reply). True:
    // apply the reply, then `newer`, the signals that arrived after the request was sent.
    bool listAnswered(quint64 request, QList<Signal> *newer)
    {
        const quint64 since = m_since.value(request);
        const bool fresh = m_seq.accept(request);
        if (fresh) {
            for (const Logged &logged : std::as_const(m_log)) {
                if (logged.n > since)
                    newer->append(logged.signal);
            }
        }
        end(request);
        return fresh;
    }

    // The service went away with its table: an answer still on its way is stale.
    void lose() { m_seq.lose(); }

    // Whether the newest request was answered (RequestSequence::known), and whether that changed since last asked.
    bool known() const { return m_seq.known(); }
    bool takeKnownChange() { return m_seq.takeKnownChange(); }

private:
    struct Logged
    {
        quint64 n = 0; // the order in which signals arrived
        Signal signal;
    };

    void end(quint64 request)
    {
        m_since.remove(request);
        if (--m_lists <= 0) {
            m_lists = 0;
            m_log.clear();
        }
    }

    RequestSequence m_seq;           // ListJobs outcomes
    int m_lists = 0;                 // requests without an outcome yet
    QHash<quint64, quint64> m_since; // request -> number of the last signal before it was sent
    QList<Logged> m_log;             // signals that arrived while a list was pending
    quint64 m_signals = 0;
};
