// The dynamic-module test (ADR-015 A2): RuyaKit loaded as an app in the runtime extension loads it, from
// the shared build's import folder, with neither the kit nor its plugin linked into this executable.

#include "BindingLoops.h"

#include <QFile>
#include <QObject>
#include <QQmlContext>
#include <QQmlEngine>
#include <QString>
#include <QtQuickTest>

#ifdef Q_OS_WIN
#  include <windows.h>
#else
#  include <dlfcn.h>
#endif

// The file (DLL, .so or this executable) that holds the code at `address`.
static QString moduleFileOf(const void *address)
{
#ifdef Q_OS_WIN
    HMODULE module = nullptr;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            static_cast<LPCWSTR>(address), &module))
        return QString();
    wchar_t path[MAX_PATH];
    const DWORD n = GetModuleFileNameW(module, path, MAX_PATH);
    return QString::fromWCharArray(path, int(n));
#else
    Dl_info info;
    if (!dladdr(address, &info) || !info.dli_fname)
        return QString();
    return QString::fromLocal8Bit(info.dli_fname);
#endif
}

class KitProbe : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString importDir READ importDir CONSTANT)

public:
    using QObject::QObject;
    QString importDir() const { return QStringLiteral(RUYAKIT_IMPORT_DIR); }

    // The generated qmldir of the module this test loaded.
    Q_INVOKABLE QString qmldir() const
    {
        QFile file(importDir() + QStringLiteral("/RuyaKit/qmldir"));
        return file.open(QIODevice::ReadOnly) ? QString::fromUtf8(file.readAll()) : QString();
    }

    // Where the code of an object's class lives: its meta-object is static data of that binary.
    Q_INVOKABLE QString codeFileOf(QObject *object) const
    {
        return object ? moduleFileOf(object->metaObject()) : QString();
    }

    Q_INVOKABLE QString testExecutable() const { return moduleFileOf(&staticMetaObject); }
};

class Setup : public QObject
{
    Q_OBJECT

public:
    Setup()
    {
        // An app's offscreen test: no system services and no stored settings.
        qputenv("RUYA_SERVICES", "mock");
    }

public slots:
    void qmlEngineAvailable(QQmlEngine *engine)
    {
        // As an app in the runtime extension: QML_IMPORT_PATH=/app/ruyaos/qml (ADR-015 A2.2).
        engine->addImportPath(QStringLiteral(RUYAKIT_IMPORT_DIR));
        failOnBindingLoops(engine);
        engine->rootContext()->setContextProperty(QStringLiteral("kitProbe"), new KitProbe(engine));
    }
};

QUICK_TEST_MAIN_WITH_SETUP(ruyakit, Setup)

#include "tst_ruyakit.moc"
