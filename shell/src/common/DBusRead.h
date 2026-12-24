#pragma once

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QObject>
#include <QString>

#include <functional>

namespace ruya {

// Calls a method that reads a record or a list (a{sv}, aa{sv}) from a service, as argument `index` of its reply: `deliver`
// gets it, or `failed` runs, after a line in the journal. A backend numbers its reads (RequestSequence.h) and tells both
// outcomes: a failure makes an older reply stale too. Neither runs once `owner` is gone.
inline void readArgument(QObject *owner, const QDBusConnection &bus, const QDBusMessage &call, int index,
                         const std::function<void(const QDBusArgument &)> &deliver, const std::function<void()> &failed)
{
    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(call), owner);
    // "Store1 ListJobs"
    const QString what = call.interface().section(QLatin1Char('.'), -1) + QLatin1Char(' ') + call.member();
    QObject::connect(watcher, &QDBusPendingCallWatcher::finished, owner,
                     [what, index, deliver, failed](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().size() <= index) {
            qWarning("ruya-shell: %s failed: %s", qPrintable(what), qPrintable(w->error().message()));
            failed();
            return;
        }
        deliver(reply.arguments().at(index).value<QDBusArgument>());
    });
}

} // namespace ruya
