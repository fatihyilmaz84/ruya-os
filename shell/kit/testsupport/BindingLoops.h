#pragma once

#include <QQmlEngine>
#include <QQmlError>
#include <QtTest/QTest>

// A QML binding loop warning fails the test function that is running, initTestCase() included (RUY-2070). Every Qt Quick
// test runner of the shell, the kit and the apps calls it for its engine, in `qmlEngineAvailable` (WindowGuard does it for a
// runner that has one), so no test file has to ask for it. Header only: tst_ruyakit and tst_ruyaplatform link nothing of the kit.
inline void failOnBindingLoops(QQmlEngine *engine)
{
    QObject::connect(engine, &QQmlEngine::warnings, engine, [](const QList<QQmlError> &warnings) {
        for (const QQmlError &warning : warnings) {
            if (warning.description().contains(QLatin1String("Binding loop detected")))
                QTest::qFail(qPrintable(warning.toString()), __FILE__, __LINE__);
        }
    });
}
