// RuyaPlatform as an app's offscreen tests use it (ADR-015 A1.3, RUY-1407): the module comes from the
// shared build's import folder, as from the runtime extension, with neither the module nor its plugin
// linked into this executable, and RUYA_SERVICES=mock selects the mock backends. Every tst_*.qml of this
// folder runs in a fresh engine, so each starts with fresh singletons and an unregistered connection.

#include "BindingLoops.h"

#include <QQmlEngine>
#include <QtQuickTest>

class Setup : public QObject
{
    Q_OBJECT

public:
    Setup() { qputenv("RUYA_SERVICES", "mock"); }

public slots:
    void qmlEngineAvailable(QQmlEngine *engine)
    {
        // As an app in the runtime extension: QML_IMPORT_PATH=/app/ruyaos/qml (ADR-015 A2.2).
        engine->addImportPath(QStringLiteral(RUYAKIT_IMPORT_DIR));
        failOnBindingLoops(engine);
    }
};

QUICK_TEST_MAIN_WITH_SETUP(ruyaplatform, Setup)

#include "tst_ruyaplatform.moc"
