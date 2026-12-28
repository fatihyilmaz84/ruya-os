#pragma once

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QObject>
#include <QString>

#include <functional>

namespace ruya {

// Calls a method of a service: `done` gets its reply, or a message without arguments when the call failed (or answered
// fewer than `arguments` values), after a line in the journal. It does not run once `owner` is gone.
inline void callService(QObject *owner, const QDBusConnection &bus, const QDBusMessage &call,
                        const std::function<void(const QDBusMessage &reply)> &done, int arguments = 1, int timeoutMs = -1)
{
    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(call, timeoutMs), owner);
    // "Store1 ListJobs"
    const QString what = call.interface().section(QLatin1Char('.'), -1) + QLatin1Char(' ') + call.member();
    QObject::connect(watcher, &QDBusPendingCallWatcher::finished, owner, [what, done, arguments](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        const bool ok = reply.type() == QDBusMessage::ReplyMessage && reply.arguments().size() >= arguments;
        if (!ok)
            qWarning("ruya-shell: %s failed: %s", qPrintable(what), qPrintable(w->error().message()));
        done(ok ? reply : QDBusMessage());
    });
}

// The same for a method that reads a record or a list (a{sv}, aa{sv}), as argument `index` of its reply: `deliver` gets
// it, or `failed` runs. A backend numbers its reads (RequestSequence.h) and tells both outcomes: a failure makes an older
// reply stale too.
inline void readArgument(QObject *owner, const QDBusConnection &bus, const QDBusMessage &call, int index,
                         const std::function<void(const QDBusArgument &)> &deliver, const std::function<void()> &failed)
{
    const auto done = [index, deliver, failed](const QDBusMessage &reply) {
        if (reply.arguments().isEmpty())
            failed();
        else
            deliver(reply.arguments().at(index).value<QDBusArgument>());
    };
    callService(owner, bus, call, done, index + 1);
}

} // namespace ruya
