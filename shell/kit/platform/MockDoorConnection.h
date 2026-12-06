#pragma once

#include <QObject>

// What the mock service knows of this process's bus connection, shared by the mock backends of one QML
// engine (one engine stands for one app instance's connection): whether it called Lifecycle.Register.
// The service sends RomsManage's signals only to registered connections (Platform1.xml), so
// MockRomsManageBackend asks here, and a test that never registers sees none, as on a console.
class MockDoorConnection final : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    // The connection of `owner` (the QML engine), made on first use and owned by it; a fresh engine (each
    // test file) starts unregistered.
    static MockDoorConnection *of(QObject *owner)
    {
        if (!owner)
            return nullptr;
        if (auto *found = owner->findChild<MockDoorConnection *>(QString(), Qt::FindDirectChildrenOnly))
            return found;
        return new MockDoorConnection(owner);
    }

    bool registered = false;
};
