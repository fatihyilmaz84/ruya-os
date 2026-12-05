#include "DeviceSettings.h"
#include "RuyaKit.h"
#include "ServicesChoice.h"
#include "ShellKit.h"

#include <cstdlib>

#include <QBuffer>
#include <QCoreApplication>
#include <QEvent>
#include <QEventLoop>
#include <QFont>
#include <QHash>
#include <QHostAddress>
#include <QImage>
#include <QLinearGradient>
#include <QPainter>
#include <QPolygonF>
#include <QGuiApplication>
#include <QPointer>
#include <QSet>
#include <QSettings>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickWindow>
#include <QTimer>
#include <QtTest/QTest>
#include <QtQml/qqmlextensionplugin.h>
#include <QtQuickTest>

Q_IMPORT_QML_PLUGIN(RuyaShellPlugin)
Q_IMPORT_QML_PLUGIN(RuyaKitPlugin)

// Called from every test's init(): `shots` runs on real windows, and when the desktop takes
// activation away, activeFocus goes false and every later focus assertion fails for a reason
// that has nothing to do with the product. Re-activate, or say plainly that it did not work.
class WindowGuard : public QObject
{
    Q_OBJECT

public:
    explicit WindowGuard(QObject *parent = nullptr)
        : QObject(parent)
    {
        // Name the cause at the moment it happens, so an activeFocus failure that follows is
        // not mistaken for a product bug, and take the activation back right away.
        // A window that is not back within a second and a half fails the test that is running
        // (T-429), in these words, instead of a random activeFocus line later.
        m_lostTimer.setSingleShot(true);
        m_lostTimer.setInterval(1500);
        connect(&m_lostTimer, &QTimer::timeout, this, [this] {
            if (!m_last || !m_last->isVisible())
                return;                 // the window itself went away: not the desktop
            if (!m_simulated && QGuiApplication::focusWindow())
                return;
            QTest::qFail("TEST WINDOW LOST ACTIVATION: the desktop took focus mid-test and the "
                         "window did not get it back (lock screen or another window); this is "
                         "not a product bug, re-run `shots`",
                         __FILE__, __LINE__);
        });
        // Frame watchdog (RUY-474), `shots` only: see requestStalledFrames().
        if (!qEnvironmentVariableIsEmpty("RUYA_SHOTS_DIR")) {
            m_pump.setInterval(250);
            connect(&m_pump, &QTimer::timeout, this, &WindowGuard::requestStalledFrames);
            m_pump.start();
        }
        connect(qGuiApp, &QGuiApplication::focusWindowChanged, this, [this](QWindow *now) {
            if (now) {
                m_last = qobject_cast<QQuickWindow *>(now);
                if (!m_simulated)
                    m_lostTimer.stop();
                return;
            }
            handleLoss(true);
        });
    }

    Q_PROPERTY(bool fixtureEnabled READ fixtureEnabled CONSTANT)
    // The motion factor each test starts with (T-463): 0.1, RUYA_TEST_MOTION when it is a number above 0,
    // 1 under `shots`. tst_test_motion.qml asserts that Theme.motionFactor is this at the start of a test.
    Q_PROPERTY(qreal testMotion READ testMotion CONSTANT)
public:
    qreal testMotion() const
    {
        if (!qEnvironmentVariableIsEmpty("RUYA_SHOTS_DIR"))
            return 1.0;
        bool ok = false;
        const qreal factor = qEnvironmentVariable("RUYA_TEST_MOTION", QStringLiteral("0.1")).toDouble(&ok);
        return (ok && factor > 0) ? factor : 0.1;
    }

    bool fixtureEnabled() const { return qEnvironmentVariableIntValue("RUYA_ACTIVATION_FIXTURE") != 0; }

    // For the fixture (tst_window_lost_fixture.qml): behave as if the desktop took the focus and
    // never gave it back, without needing a real desktop.
    Q_INVOKABLE void simulateLoss()
    {
        if (m_last)
            m_simulated = true;
        handleLoss(false);
    }
    Q_INVOKABLE void endSimulation()
    {
        m_simulated = false;
        m_lostTimer.stop();
    }

    // Returns "" when the test window is active, else the failure message.
    // Every call also sets the test motion scale (T-463): see applyTestMotion().
    Q_INVOKABLE QString ensureActive()
    {
        applyTestMotion();
        QQuickWindow *win = nullptr;
        const auto windows = QGuiApplication::topLevelWindows();
        for (QWindow *w : windows) {
            if (auto *q = qobject_cast<QQuickWindow *>(w); q && q->isVisible()) {
                win = q;
                break;
            }
        }
        if (!win)
            return {};
        if (QGuiApplication::focusWindow() == win)
            return {};
        win->requestActivate();
        if (QTest::qWaitForWindowActive(win, 3000))
            return {};
        return QStringLiteral("test window is not active: the desktop took focus "
                              "(lock screen or another window); re-run `shots`");
    }

private:
    // A GPU test window can stop turning update requests into frames while expose events still draw
    // (RUY-474): QWindow::requestUpdate() delivers nothing, no frame is swapped, no item is polished, a
    // ListView makes no delegates and the sg animation driver stands still, so every wait on a layout
    // or a fade times out for no code reason. Whenever no window has swapped a frame for a quarter of
    // a second, deliver the update request ourselves (an idle scene then draws one frame per 250 ms,
    // which costs nothing; a healthy scene that is changing never reaches the quarter second).
    void requestStalledFrames()
    {
        const auto windows = QGuiApplication::topLevelWindows();
        for (QWindow *w : windows) {
            auto *q = qobject_cast<QQuickWindow *>(w);
            if (!q || !q->isVisible())
                continue;
            if (!m_watched.contains(q)) {
                m_watched.insert(q);
                connect(q, &QQuickWindow::frameSwapped, this, [this] { ++m_frames; });
                connect(q, &QObject::destroyed, this, [this, q] { m_watched.remove(q); });
            }
        }
        if (m_frames == m_framesSeen) {
            for (QWindow *w : m_watched)
                QCoreApplication::postEvent(w, new QEvent(QEvent::UpdateRequest));
        }
        m_framesSeen = m_frames;
    }

    QTimer m_pump;
    QSet<QWindow *> m_watched;
    quint64 m_frames = 0;
    quint64 m_framesSeen = 0;

    // Offscreen tests do not look at the animation, only at its end: they would spend most of their
    // time waiting for fades. Every test starts with a short motion scale (Theme.motionFactor 0.1
    // instead of 1, so all duration tokens are a tenth): init() calls ensureActive(), so a test
    // that changes the factor in its body (or a cleanup() that resets it) is put back for the next.
    // A test whose subject is a duration sets Theme.motionFactor = 1.0 itself in init(), after the
    // windowGuard line, with a comment saying so (tst_glide, tst_motion, tst_sound_ui, ...).
    // `shots` (RUYA_SHOTS_DIR) renders the real thing and keeps motion at 1; RUYA_TEST_MOTION=<factor>
    // overrides the scale (1 = as designed).
    void applyTestMotion()
    {
        if (!qEnvironmentVariableIsEmpty("RUYA_SHOTS_DIR"))
            return;
        auto *engine = qobject_cast<QQmlEngine *>(parent());
        if (!engine)
            return;
        if (QObject *theme = engine->singletonInstance<QObject *>("RuyaKit", "Theme"))
            theme->setProperty("motionFactor", testMotion());
    }

    void handleLoss(bool reactivate)
    {
        if (!m_last || !m_last->isVisible())
            return;
        qWarning("ruya-shell test: TEST WINDOW LOST ACTIVATION (the desktop took focus); "
                 "a focus failure right after this is not a product bug, re-run `shots`");
        m_lostTimer.start();
        if (!reactivate)
            return;
        QPointer<QQuickWindow> w = m_last;
        QTimer::singleShot(0, this, [w] {
            if (w)
                w->requestActivate();
        });
    }

    QPointer<QQuickWindow> m_last;
    QTimer m_lostTimer;
    bool m_simulated = false;
};

// Pictures for the art glow (T-281): solid-ish 160 x 90 pictures in a temporary directory, so no
// binary is committed. red, blue, green, white and dark are a gentle diagonal gradient of one
// colour; redblue is red on the left half and blue on the right; grey and pastel exercise the
// sampler's limits; brighttop, darktop, portraitdarktop, squaredarktop, darkpatch, clockstrip, clockbusy, bellstrip and greyflat exercise the top band. Exposed to the tests as `artFixtures` (a path); the mock library and store take
// the first six as card art (MockArt.h).
static QString writeArtFixtures(const QTemporaryDir &dir)
{
    if (!dir.isValid())
        return {};
    auto gradient = [&](const char *name, const QColor &from, const QColor &to) {
        QImage image(160, 90, QImage::Format_RGB32);
        QPainter p(&image);
        QLinearGradient g(0, 0, 160, 90);
        g.setColorAt(0, from);
        g.setColorAt(1, to);
        p.fillRect(image.rect(), g);
        p.end();
        image.save(dir.filePath(QString::fromLatin1(name) + QStringLiteral(".png")));
    };
    gradient("red", QColor(235, 40, 40), QColor(140, 15, 20));
    gradient("blue", QColor(50, 90, 235), QColor(20, 40, 140));
    gradient("green", QColor(50, 200, 80), QColor(20, 120, 50));
    gradient("white", QColor(255, 255, 255), QColor(235, 235, 240));
    gradient("dark", QColor(16, 16, 24), QColor(6, 6, 10));
    gradient("grey", QColor(150, 150, 150), QColor(110, 110, 110));
    gradient("pastel", QColor(255, 225, 230), QColor(245, 205, 215));
    gradient("darkred", QColor(40, 4, 4), QColor(20, 2, 2));
    QImage two(160, 90, QImage::Format_RGB32);
    QPainter p(&two);
    p.fillRect(0, 0, 80, 90, QColor(230, 30, 30));
    p.fillRect(80, 0, 80, 90, QColor(40, 80, 230));
    p.end();
    two.save(dir.filePath(QStringLiteral("redblue.png")));
    // The top band behind the status tray (RUY-1117): white over the top third and black below (brighttop), and the
    // other way round (darktop), 16:9; a 2:3 cover black over its top quarter and white below (portraitdarktop) and a
    // square tile black over its top 30 % (squaredarktop): drawn as a centred 16:9 crop, their top rows are off screen.
    auto band = [&](const char *name, int w, int h, int topRows, const QColor &top, const QColor &rest) {
        QImage image(w, h, QImage::Format_RGB32);
        image.fill(rest);
        QPainter bp(&image);
        bp.fillRect(0, 0, w, topRows, top);
        bp.end();
        image.save(dir.filePath(QString::fromLatin1(name) + QStringLiteral(".png")));
    };
    band("brighttop", 160, 90, 30, Qt::white, Qt::black);
    band("darktop", 160, 90, 30, Qt::black, Qt::white);
    band("portraitdarktop", 300, 450, 112, Qt::black, Qt::white);
    band("squaredarktop", 300, 300, 90, Qt::black, Qt::white);
    // Black with white in one rectangle, 16:9. Where the clock is (the sample column from 145 of 160, about 1740..1800
    // of a 1080p screen, RUY-1136): a small patch, about 5 % of the top band (darkpatch); a strip down the whole
    // height (clockstrip: the clock's own band is white, the rest of the bar's black); a strip over the top two of
    // the band's four sample rows only (clockbusy: the clock's own band is busy, the rest of the bar's black).
    auto blackWith = [&](const char *name, const QRect &white) {
        QImage image(160, 90, QImage::Format_RGB32);
        image.fill(Qt::black);
        QPainter wp(&image);
        wp.fillRect(white, Qt::white);
        wp.end();
        image.save(dir.filePath(QString::fromLatin1(name) + QStringLiteral(".png")));
    };
    blackWith("darkpatch", QRect(144, 0, 8, 18));
    blackWith("clockstrip", QRect(145, 0, 15, 90));
    blackWith("clockbusy", QRect(145, 0, 15, 10));
    // A patch edge through the clock (clockedge: white from sample column 30, x 0.9375, the clock lies over 0.898..0.95) and
    // busy art under the nav's words (navbusy: the top two rows of the band's four, over the left half), RUY-1159.
    blackWith("clockedge", QRect(150, 0, 10, 90));
    blackWith("navbusy", QRect(0, 0, 80, 10));
    // A strip under the bell tab only (sample columns 21 and 22 of 32, about 1260..1380 of a 1080p screen, left of the tray,
    // RUY-1170; the bell's 1268..1344 touches both, ArtPalette's GlyphShare): the nav's words and the tray on black.
    blackWith("bellstrip", QRect(105, 0, 10, 90));
    // A strip where the bell sat before RUY-1170, inside the nav's pill (sample column 14 of 32): the bell is not there now.
    blackWith("oldbellstrip", QRect(70, 0, 5, 90));
    // One flat grey of relative luminance 0.31 (greyflat): dark ink reads (6.2:1), Daylight's warning brown does not (2.5:1).
    QImage flat(160, 90, QImage::Format_RGB32);
    flat.fill(QColor(150, 150, 150));
    flat.save(dir.filePath(QStringLiteral("greyflat.png")));
    // Three pictures that cannot be mistaken for a dark failed load (RUY-856, the .play fixture's hero, card and cover): a teal
    // scene with a sun and stripes, an orange card with big circles, a portrait violet cover with a diamond.
    auto scene = [&](const char *name, int w, int h, const QColor &from, const QColor &to, const QColor &mark, int kind) {
        QImage image(w, h, QImage::Format_RGB32);
        QPainter sp(&image);
        sp.setRenderHint(QPainter::Antialiasing);
        QLinearGradient g(0, 0, w, h);
        g.setColorAt(0, from);
        g.setColorAt(1, to);
        sp.fillRect(image.rect(), g);
        sp.setPen(Qt::NoPen);
        sp.setBrush(mark);
        if (kind == 0) {
            sp.drawEllipse(QPointF(w * 0.72, h * 0.35), h * 0.22, h * 0.22);
            for (int i = 0; i < 6; ++i)
                sp.drawRect(QRectF(0, h * (0.62 + i * 0.06), w, h * 0.025));
        } else if (kind == 1) {
            sp.drawEllipse(QPointF(w * 0.3, h * 0.5), h * 0.35, h * 0.35);
            sp.drawEllipse(QPointF(w * 0.75, h * 0.4), h * 0.2, h * 0.2);
        } else {
            QPolygonF d;
            d << QPointF(w * 0.5, h * 0.2) << QPointF(w * 0.85, h * 0.5) << QPointF(w * 0.5, h * 0.8) << QPointF(w * 0.15, h * 0.5);
            sp.drawPolygon(d);
        }
        sp.end();
        image.save(dir.filePath(QString::fromLatin1(name) + QStringLiteral(".png")));
    };
    scene("playhero", 960, 540, QColor(10, 120, 130), QColor(20, 50, 90), QColor(255, 200, 80), 0);
    scene("playcard", 480, 270, QColor(240, 130, 40), QColor(170, 50, 30), QColor(255, 230, 150), 1);
    scene("playcover", 300, 450, QColor(120, 60, 200), QColor(50, 20, 110), QColor(240, 170, 255), 2);
    // A logo (RUY-856): white letters on a transparent ground, as a .play package's logo.webp.
    QImage logo(480, 120, QImage::Format_ARGB32);
    logo.fill(Qt::transparent);
    QPainter lp(&logo);
    lp.setRenderHint(QPainter::Antialiasing);
    QFont lf;
    lf.setPixelSize(80);
    lf.setBold(true);
    lp.setFont(lf);
    lp.setPen(Qt::white);
    lp.drawText(logo.rect(), Qt::AlignCenter, QStringLiteral("STAR HOP"));
    lp.end();
    logo.save(dir.filePath(QStringLiteral("logo.png")));
    return dir.path();
}

// ruya::useMockServices() (RUY-919): the choice for "mock", "dbus" and an unset RUYA_SERVICES on this
// OS. On Linux only "mock" is the mock (the Linux branch cannot run on the Windows host; the image's
// VM run covers it); elsewhere everything but "dbus" is. Restores the variable the suite runs with.
// Returns "" or what went wrong; tst_services_choice.qml asserts it (`servicesChoice`).
static QString checkServicesChoice()
{
    const QByteArray before = qgetenv("RUYA_SERVICES");
    QString problem;
    auto expect = [&problem](const char *value, bool wantMock) {
        if (value)
            qputenv("RUYA_SERVICES", value);
        else
            qunsetenv("RUYA_SERVICES");
        if (ruya::useMockServices() != wantMock)
            problem += QStringLiteral(" RUYA_SERVICES=%1 chose the wrong backend").arg(QLatin1String(value ? value : "(unset)"));
    };
#ifdef Q_OS_LINUX
    expect("mock", true);
    expect("dbus", false);
    expect(nullptr, false);
#else
    expect("mock", true);
    expect("dbus", false);
    expect(nullptr, true);
#endif
    qputenv("RUYA_SERVICES", before);
    return problem.trimmed();
}

// DeviceSettings.theme survives a restart (T-209): a second instance on the same store reads what
// the first wrote, and a stored value that is not a theme falls back to the default. Runs against an
// ini file in a temporary directory (DeviceSettings(iniPath)), never the developer's real store.
// Returns "" or what went wrong; the QML test tst_themes.qml asserts it (`themePersistence`).
static QString checkThemePersistence()
{
    QTemporaryDir dir;
    if (!dir.isValid())
        return QStringLiteral("no temporary directory");
    const QString path = dir.filePath(QStringLiteral("shell.ini"));
    QString problem;
    {
        DeviceSettings first(path);
        if (first.theme() != QLatin1String("dreamglass"))
            problem = QStringLiteral("the default theme is not dreamglass: ") + first.theme();
        first.setTheme(QStringLiteral("ember"));
    }
    {
        DeviceSettings second(path);
        if (second.theme() != QLatin1String("ember"))
            problem += QStringLiteral(" a restart lost the theme: ") + second.theme();
    }
    {
        QSettings raw(path, QSettings::IniFormat);
        raw.setValue(QStringLiteral("display/theme"), QStringLiteral("nonsense"));
    }
    {
        DeviceSettings third(path);
        if (third.theme() != QLatin1String("dreamglass"))
            problem += QStringLiteral(" a stored non-theme was accepted: ") + third.theme();
    }
    return problem.trimmed();
}

// DeviceSettings.wallpaper and wallpaperDim survive a restart (T-208), and a stored value that is not
// a wallpaper id (a path, a value out of range) falls back. Same hermetic store as above.
// Returns "" or what went wrong; tst_wallpaper.qml asserts it (`wallpaperPersistence`).
static QString checkWallpaperPersistence()
{
    QTemporaryDir dir;
    if (!dir.isValid())
        return QStringLiteral("no temporary directory");
    const QString path = dir.filePath(QStringLiteral("shell.ini"));
    QString problem;
    {
        DeviceSettings first(path);
        if (!first.wallpaper().isEmpty() || !qFuzzyCompare(first.wallpaperDim(), 0.2))
            problem = QStringLiteral("the defaults are not the default look and 20 %");
        first.setWallpaper(QStringLiteral("aurora"));
        first.setWallpaperDim(0.35);
    }
    {
        DeviceSettings second(path);
        if (second.wallpaper() != QLatin1String("aurora") || !qFuzzyCompare(second.wallpaperDim(), 0.35))
            problem += QStringLiteral(" a restart lost the wallpaper: ") + second.wallpaper();
    }
    {
        QSettings raw(path, QSettings::IniFormat);
        raw.setValue(QStringLiteral("display/wallpaper"), QStringLiteral("../../etc/passwd"));
        raw.setValue(QStringLiteral("display/wallpaperDim"), 0.9);
    }
    {
        DeviceSettings third(path);
        if (!third.wallpaper().isEmpty() || !qFuzzyCompare(third.wallpaperDim(), 0.2))
            problem += QStringLiteral(" a stored bad wallpaper was accepted: ") + third.wallpaper();
    }
    return problem.trimmed();
}

// DeviceSettings.pauseGamesInHub survives a restart (T-457): on by default, off stays off. Same hermetic
// store as above. Returns "" or what went wrong; tst_hub_pause.qml asserts it (`pausePersistence`).
static QString checkPausePersistence()
{
    QTemporaryDir dir;
    if (!dir.isValid())
        return QStringLiteral("no temporary directory");
    const QString path = dir.filePath(QStringLiteral("shell.ini"));
    QString problem;
    {
        DeviceSettings first(path);
        if (!first.pauseGamesInHub())
            problem = QStringLiteral("the pause is not on by default");
        first.setPauseGamesInHub(false);
    }
    {
        DeviceSettings second(path);
        if (second.pauseGamesInHub())
            problem += QStringLiteral(" a restart lost the switched-off pause");
        second.setPauseGamesInHub(true);
    }
    {
        DeviceSettings third(path);
        if (!third.pauseGamesInHub())
            problem += QStringLiteral(" a restart lost the switched-on pause");
    }
    return problem.trimmed();
}

// DeviceSettings.performanceOverlay is per profile and survives a restart (T-469): off by default, one
// profile's switch does not touch another's, off is forgotten again, and an id that is not a plain
// name is refused. Same hermetic store. Returns "" or what went wrong; tst_perf_overlay.qml asserts it
// (`overlayPersistence`).
static QString checkOverlayPersistence()
{
    QTemporaryDir dir;
    if (!dir.isValid())
        return QStringLiteral("no temporary directory");
    const QString path = dir.filePath(QStringLiteral("shell.ini"));
    QString problem;
    {
        DeviceSettings first(path);
        if (first.performanceOverlay(QStringLiteral("p2")))
            problem = QStringLiteral("the overlay is not off by default");
        first.setPerformanceOverlay(QStringLiteral("p2"), true);
        first.setPerformanceOverlay(QStringLiteral("p1"), true);
        first.setPerformanceOverlay(QStringLiteral("a/b"), true);
    }
    {
        DeviceSettings second(path);
        if (!second.performanceOverlay(QStringLiteral("p2")) || !second.performanceOverlay(QStringLiteral("p1")))
            problem += QStringLiteral(" a restart lost a profile's overlay");
        if (second.performanceOverlay(QStringLiteral("p3")))
            problem += QStringLiteral(" the overlay is on for a profile that never set it");
        if (second.performanceOverlay(QStringLiteral("a/b")) || second.performanceOverlayProfiles().size() != 2)
            problem += QStringLiteral(" a bad profile id was accepted");
        second.setPerformanceOverlay(QStringLiteral("p2"), false);
    }
    {
        DeviceSettings third(path);
        if (third.performanceOverlay(QStringLiteral("p2")))
            problem += QStringLiteral(" a restart brought back a switched-off overlay");
        if (!third.performanceOverlay(QStringLiteral("p1")))
            problem += QStringLiteral(" switching one profile off turned another off");
    }
    return problem.trimmed();
}

// A local HTTP server for the shell's art fetcher (RUY-1480, tst_art_fetch.qml): on 127.0.0.1, started on
// the first url(). "/a.png", "/glow.png", "/before.png", "/after.png" and "/plain.png" are a red 160 x 90
// PNG, "/big.png" a red PNG padded past ShellArtFetcher::MaxDownloadBytes, anything else a 404; a picture
// may be cached for an hour, as a CDN says ("/plain.png" only has an ETag). One request per connection, then it closes; hits(path) counts the requests for a path.
class ArtServer : public QObject
{
    Q_OBJECT

public:
    explicit ArtServer(QObject *parent = nullptr)
        : QObject(parent)
    {
        connect(&m_server, &QTcpServer::newConnection, this, [this] {
            while (QTcpSocket *socket = m_server.nextPendingConnection()) {
                connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
                connect(socket, &QTcpSocket::readyRead, socket, [this, socket] { answer(socket); });
            }
        });
    }

    // The address of `path` on this server ("http://127.0.0.1:<port>/a.png"), or "" if it cannot listen.
    Q_INVOKABLE QString url(const QString &path)
    {
        if (!m_server.isListening() && !m_server.listen(QHostAddress::LocalHost))
            return QString();
        return QStringLiteral("http://127.0.0.1:%1%2").arg(m_server.serverPort()).arg(path);
    }

    Q_INVOKABLE int hits(const QString &path) const { return m_hits.value(path.toUtf8()); }

private:
    void answer(QTcpSocket *socket)
    {
        QByteArray &request = m_requests[socket];
        request += socket->readAll();
        if (!request.contains("\r\n\r\n"))
            return;
        const QList<QByteArray> line = request.left(request.indexOf("\r\n")).split(' ');
        const QByteArray path = line.size() > 1 ? line.at(1) : QByteArray();
        m_requests.remove(socket);
        ++m_hits[path];
        QByteArray status = "200 OK";
        QByteArray headers = "Content-Type: image/png\r\nCache-Control: max-age=3600\r\n";
        QByteArray body;
        if (path == "/plain.png")
            // Only a validator, no freshness: stale at once, so Qt revalidates it under PreferNetwork and
            // PreferCache (If-None-Match, one more request).
            headers = "Content-Type: image/png\r\nETag: \"glow-1\"\r\n";
        if (path == "/a.png" || path == "/glow.png" || path == "/before.png" || path == "/after.png"
            || path == "/plain.png" || path == "/big.png") {
            QImage image(160, 90, QImage::Format_RGB32);
            image.fill(Qt::red);
            QBuffer buffer(&body);
            buffer.open(QIODevice::WriteOnly);
            image.save(&buffer, "PNG");
            if (path == "/big.png")
                body.append(QByteArray(int(ShellArtFetcher::MaxDownloadBytes) + 64 * 1024 - body.size(), '#'));
        } else {
            status = "404 Not Found";
            headers = "Content-Type: text/plain\r\n";
            body = "not here";
        }
        socket->write("HTTP/1.1 " + status + "\r\n" + headers + "Content-Length: "
                      + QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n");
        socket->write(body);
        socket->disconnectFromHost();   // after the bytes are written
    }

    QTcpServer m_server;
    QHash<QTcpSocket *, QByteArray> m_requests;
    QHash<QByteArray, int> m_hits;
};

class Setup : public QObject
{
    Q_OBJECT

public:
    Setup()
    {
        // Tests always run against the in-memory profiles service.
        qputenv("RUYA_SERVICES", "mock");
        // ...and device settings stay in memory, so tests never touch the real store.
        qputenv("RUYA_SETTINGS_EPHEMERAL", "1");
        // ...and the mock store installs in milliseconds.
        qputenv("RUYA_MOCK_FAST", "1");
        // ...and the mock USB stick is only plugged in by the tests that want it.
        qputenv("RUYA_MOCK_NO_STICK", "1");
        // ...and the ambient loop is given no file, so a test run makes no noise (T-227).
        qputenv("RUYA_SOUNDS_DRY", "1");
        // ...and a test may read a resource of the module with XMLHttpRequest (tst_glide.qml checks
        // that the liquid pill's compiled shader is in it).
        qputenv("QML_XHR_ALLOW_FILE_READ", "1");
    }

public slots:
    // `dev.ps1 shots` asks first whether a window presents frames at all (T-462): with the display
    // asleep `frameSwapped` never fires and every test that waits on a frame fails for no code
    // reason. RUYA_PROBE_FRAMES=1 shows one small window, waits up to 2 s for a swapped frame and
    // exits 0 (frames) or 3 (none) without running a test. RUYA_PROBE_NO_FRAMES=1 never shows the
    // window, which is how the script's "asleep" path is exercised on an awake desktop.
    void applicationAvailable()
    {
        if (qEnvironmentVariable("RUYA_PROBE_FRAMES") != QLatin1String("1"))
            return;
        QQuickWindow window;
        window.setColor(Qt::darkBlue);
        window.resize(200, 200);
        bool presented = false;
        QEventLoop loop;
        connect(&window, &QQuickWindow::frameSwapped, &loop, [&] { presented = true; loop.quit(); });
        QTimer::singleShot(2000, &loop, &QEventLoop::quit);
        if (qEnvironmentVariable("RUYA_PROBE_NO_FRAMES") != QLatin1String("1"))
            window.show();
        loop.exec();
        window.hide();
        std::exit(presented ? 0 : 3);
    }

    void qmlEngineAvailable(QQmlEngine *engine)
    {
        // The fonts and the kit's providers, as main.cpp sets them up. Setup is constructed before
        // the QGuiApplication exists, so this is the first place fonts can be registered; the
        // provider is set before the first test file's engine reads Theme.
        static bool kitReady = false;
        if (!kitReady) {
            kitReady = true;
            RuyaKit::loadFonts();
            ShellKit::install();
        }
        // Each engine's network access as main.cpp sets it up, its disk cache in a temporary folder.
        static QTemporaryDir networkCache;
        ShellKit::setUpEngine(engine, networkCache.path());
        // Set RUYA_SHOTS_DIR to have the screenshot test save PNGs there.
        static const QString persistence = checkThemePersistence();
        engine->rootContext()->setContextProperty(QStringLiteral("themePersistence"), persistence);
        static const QString servicesChoice = checkServicesChoice();
        engine->rootContext()->setContextProperty(QStringLiteral("servicesChoice"), servicesChoice);
        static const QString wallpaperCheck = checkWallpaperPersistence();
        engine->rootContext()->setContextProperty(QStringLiteral("wallpaperPersistence"), wallpaperCheck);
        static const QString pauseCheck = checkPausePersistence();
        engine->rootContext()->setContextProperty(QStringLiteral("pausePersistence"), pauseCheck);
        static const QString overlayCheck = checkOverlayPersistence();
        engine->rootContext()->setContextProperty(QStringLiteral("overlayPersistence"), overlayCheck);
        static QTemporaryDir artDir;
        static const QString artPath = writeArtFixtures(artDir);
        engine->rootContext()->setContextProperty(QStringLiteral("artFixtures"), artPath);
        engine->rootContext()->setContextProperty(QStringLiteral("artServer"), new ArtServer(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("windowGuard"), new WindowGuard(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("shotsDir"),
                                                  qEnvironmentVariable("RUYA_SHOTS_DIR"));
    }
};

QUICK_TEST_MAIN_WITH_SETUP(ruyashell, Setup)

#include "tst_main.moc"
