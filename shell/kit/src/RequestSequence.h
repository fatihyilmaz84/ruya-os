#pragma once

#include <QtGlobal>

// Replies from the D-Bus service can arrive out of order. A backend numbers each request when it
// sends it (begin) and reports a reply only if accept() says no newer one was reported already, so
// a slow answer to an old question never replaces what a newer one delivered. One sequence per
// kind of reply that replaces a model (a state and a list are two sequences). Header-only, no
// Qt object: keep one as a member of the backend base class and call it from both the D-Bus and
// the mock backend, so a test with the mock exercises the same guard.
class RequestSequence
{
public:
    // Call when the request is sent; pass the result to accept() when its reply arrives.
    quint64 begin() { return ++m_issued; }

    // True when this reply is the newest so far and should be reported; false when it is stale.
    bool accept(quint64 request)
    {
        if (request <= m_applied)
            return false;
        m_applied = request;
        return true;
    }

    // As accept(), for a reply that counts only when nothing was asked after it: what it says may be from before the event
    // the newer request was sent for.
    bool acceptLatest(quint64 request) { return request == m_issued && accept(request); }

    // As accept(), for a request that failed: an outcome too, so an answer to an older request is stale after it.
    bool fail(quint64 request)
    {
        if (!accept(request))
            return false;
        m_failed = request;
        return true;
    }

    // The service went away: an answer to anything asked before is stale.
    void lose() { fail(begin()); }

    // Whether what was reported is what the service says now: the newest request was answered. False before the first
    // answer, while a newer request is open, after a failure and after lose().
    bool known() const { return m_applied > 0 && !open() && !failed(); }
    // The newest outcome so far is a failure (or a lose()), whatever was asked since.
    bool failed() const { return m_applied > 0 && m_failed == m_applied; }
    // The newest request has no outcome yet.
    bool open() const { return m_applied != m_issued; }

    // True once after each change of known(), for whoever announces it.
    bool takeKnownChange()
    {
        if (known() == m_knownTaken)
            return false;
        m_knownTaken = !m_knownTaken;
        return true;
    }

private:
    quint64 m_issued = 0;
    quint64 m_applied = 0;
    quint64 m_failed = 0;
    bool m_knownTaken = false;
};
