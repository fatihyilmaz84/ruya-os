#pragma once

#include <QAccessible>
#include <QObject>
#include <QStringList>

// What a screen reader is told by itself (Accessible.announce), for the tests (`announcements`): start() listens, stop()
// ends it. While it listens every accessibility event ends here, as with a platform that has a reader running.
class Announcements : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;
    ~Announcements() override { stop(); }

    Q_INVOKABLE void start()
    {
        said().clear();
        QAccessible::setActive(true);
        QAccessible::installUpdateHandler([](QAccessibleEvent *event) {
            if (event->type() == QAccessible::Announcement)
                said().append(static_cast<QAccessibleAnnouncementEvent *>(event)->message());
        });
    }
    Q_INVOKABLE void stop()
    {
        QAccessible::installUpdateHandler(nullptr);
        QAccessible::setActive(false);
    }
    Q_INVOKABLE QStringList heard() const { return said(); }

private:
    static QStringList &said()
    {
        static QStringList list;
        return list;
    }
};
