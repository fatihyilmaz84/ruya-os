#include "Audio.h"
#include "CueMixer.h"
#include "CueOutput.h"
#include "CueWorker.h"
#include "DeviceSettings.h"
#include "GameDataEntry.h"
#include "GameDataFilter.h"
#include "GameDataImport.h"
#include "KeySender.h"
#include "KitUiWriter.h"
#include "LibraryItemRecord.h"
#include "PlayInfoRecord.h"
#include "PlatformBackend.h"
#include "RuyaKit.h"
#include "ServicesChoice.h"
#include "ShellKit.h"
#include "SoundCue.h"
#include "SoundThemeCheck.h"
#include "TestKitUiFs.h"
#include "UserAcl.h"
#include "WindowGuard.h"

#include <atomic>
#include <cstdlib>
#include <cstring>
#include <memory>

#include <QBuffer>
#include <QCoreApplication>
#include <QDataStream>
#include <QEventLoop>
#include <QFont>
#include <QHash>
#include <QHostAddress>
#include <QImage>
#include <QLinearGradient>
#include <QMetaMethod>
#include <QMutex>
#include <QPainter>
#include <QPointer>
#include <QPolygonF>
#include <QGuiApplication>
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

// Pictures for the art glow (T-281): solid-ish 160 x 90 pictures in a temporary directory, so no
// binary is committed. red, blue, green, white and dark are a gentle diagonal gradient of one
// colour; redblue is red on the left half and blue on the right; grey and pastel exercise the
// sampler's limits; appicon0 to 2 are square app icons with clear corners; brighttop, darktop, portraitdarktop, squaredarktop, darkpatch, clockstrip, clockbusy, bellstrip, belowbar, tealflat and greyflat exercise the light behind the top bar; coverwhite, coverblack and coverbusy the ring on art. Exposed to the tests as `artFixtures` (a path); the mock library and store take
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
    // Three app icons: a rounded square with a white disc, clear corners.
    const QColor iconColours[] = {QColor(230, 110, 30), QColor(40, 120, 220), QColor(40, 160, 90)};
    for (int i = 0; i < 3; ++i) {
        QImage icon(512, 512, QImage::Format_ARGB32_Premultiplied);
        icon.fill(Qt::transparent);
        QPainter ip(&icon);
        ip.setRenderHint(QPainter::Antialiasing);
        ip.setPen(Qt::NoPen);
        ip.setBrush(iconColours[i]);
        ip.drawRoundedRect(16, 16, 480, 480, 110, 110);
        ip.setBrush(Qt::white);
        ip.drawEllipse(QPoint(256, 256), 110, 110);
        ip.end();
        icon.save(dir.filePath(QStringLiteral("appicon%1.png").arg(i)));
    }
    band("brighttop", 160, 90, 30, Qt::white, Qt::black);
    band("darktop", 160, 90, 30, Qt::black, Qt::white);
    band("portraitdarktop", 300, 450, 112, Qt::black, Qt::white);
    band("squaredarktop", 300, 300, 90, Qt::black, Qt::white);
    // Black with white in one rectangle, 16:9. Where the clock is (the sample column from 145 of 160, about 1740..1800
    // of a 1080p screen, RUY-1136): a small patch, about 5 % of the top band (darkpatch); a strip down the whole
    // height (clockstrip: the clock's own light is white, the rest of the bar's black); a strip of that one sample column
    // (clockbusy: the clock reaches into the black beside it, so it alone is busy).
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
    blackWith("clockbusy", QRect(145, 0, 5, 90));
    // A patch edge through the clock (clockedge: white from sample column 30, x 0.9375, the clock lies over 0.898..0.95) and
    // busy art under the nav's words (navbusy: white over the left quarter, which ends under them), RUY-1159.
    blackWith("clockedge", QRect(150, 0, 10, 90));
    blackWith("navbusy", QRect(0, 0, 40, 90));
    // A bright shape just under the bar (RUY-2076; 1 px is 12 u of a 1080p screen): from 180 u down, where the glyphs end
    // at 124 u (at 137 u with the UI at 125 %).
    blackWith("belowbar", QRect(0, 15, 160, 60));
    // A strip under the bell tab only (sample columns 21 and 22 of 32, about 1260..1380 of a 1080p screen, left of the tray,
    // RUY-1170; the bell's 1268..1344 touches both, ArtPalette's GlyphShare): the nav's words and the tray on black.
    blackWith("bellstrip", QRect(105, 0, 10, 90));
    // A strip where the bell sat before RUY-1170, inside the nav's pill (sample column 14 of 32): the bell is not there now.
    blackWith("oldbellstrip", QRect(70, 0, 5, 90));
    // One flat grey of relative luminance 0.31 (greyflat): dark ink reads (6.2:1), Daylight's warning brown does not (2.5:1).
    QImage flat(160, 90, QImage::Format_RGB32);
    flat.fill(QColor(150, 150, 150));
    flat.save(dir.filePath(QStringLiteral("greyflat.png")));

    // Bright teal all over (tealflat, relative luminance 0.32, RUY-2076): bare it takes dark ink, under the hero's left scrim it is
    // dark. No bright art of a real game is in the repo.
    QImage teal(160, 90, QImage::Format_RGB32);
    teal.fill(QColor(0, 170, 170));
    teal.save(dir.filePath(QStringLiteral("tealflat.png")));

    // Covers for the ring on art (RUY-2180, 04 §4): all white, all black, and a check of both with a strong colour.
    for (const char *name : {"coverwhite", "coverblack", "coverbusy"}) {
        const bool white = qstrcmp(name, "coverwhite") == 0;
        QImage cover(300, 450, QImage::Format_RGB32);
        cover.fill(white ? Qt::white : Qt::black);
        if (qstrcmp(name, "coverbusy") == 0) {
            QPainter painter(&cover);
            const QColor colours[] = {Qt::white, Qt::black, QColor(230, 60, 40)};
            for (int y = 0; y < 450; y += 15) {
                for (int x = 0; x < 300; x += 15)
                    painter.fillRect(x, y, 15, 15, colours[(x / 15 + y / 15) % 3]);
            }
        }
        cover.save(dir.filePath(QLatin1String(name) + QStringLiteral(".png")));
    }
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
    // How AppArt fits or crops (RUY-1823): a ROM's 683 x 1024 portrait cover (2:3), a 4:3 box art and a 1920 x 1080 scene.
    scene("romcover", 683, 1024, QColor(200, 60, 40), QColor(110, 20, 30), QColor(255, 220, 120), 2);
    scene("fourthree", 640, 480, QColor(40, 150, 90), QColor(20, 70, 60), QColor(240, 240, 160), 1);
    // The two shapes a 2:3 cover card crops most (04 §5.9, RUY-1954): a US SNES box (1.43) and a Super Famicom box (0.55).
    scene("boxwide", 512, 358, QColor(60, 80, 200), QColor(20, 30, 90), QColor(160, 220, 255), 1);
    scene("boxtall", 283, 512, QColor(200, 150, 40), QColor(110, 60, 10), QColor(255, 250, 210), 2);
    // Narrower than 0.75 x a cover card's own 2:3 (0.4): only `cropKeep` 0 keeps it from being fitted there.
    scene("boxslim", 200, 500, QColor(90, 90, 100), QColor(30, 30, 40), QColor(255, 180, 180), 2);
    scene("widehd", 1920, 1080, QColor(10, 120, 130), QColor(20, 50, 90), QColor(255, 200, 80), 0);
    // A ROM's own screen (04 §5.16, RUY-2151): 256 x 224, every pixel white or black and never its neighbour's colour, so any
    // smoothing and any pixel of another size shows.
    QImage snap(256, 224, QImage::Format_RGB32);
    for (int y = 0; y < snap.height(); ++y) {
        for (int x = 0; x < snap.width(); ++x)
            snap.setPixelColor(x, y, (x + y) % 2 == 0 ? Qt::white : Qt::black);
    }
    snap.save(dir.filePath(QStringLiteral("snap.png")));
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

// The filter GameData1 CountEntries gets (RUY-1724): `ids` and `sha1s` leave as string lists (`as`:
// ruya-gamedata refuses the `av` a QML array would become), `system` and an unknown key as they
// came. QtDBus runs only on Linux, so the conversion is a pure function checked here.
// Returns "" or what went wrong; tst_gamedata.qml asserts it (`gameDataFilterCheck`).
static QString checkGameDataFilter()
{
    QString problem;
    const QVariantMap in{{QStringLiteral("ids"), QVariantList{QStringLiteral("a"), QStringLiteral("b")}},
                         {QStringLiteral("sha1s"), QVariantList{QStringLiteral("c")}},
                         {QStringLiteral("system"), QStringLiteral("snes")},
                         {QStringLiteral("colour"), 7}};
    const QVariantMap out = gameDataWireFilter(in);
    for (const char *key : {"ids", "sha1s"}) {
        const QVariant v = out.value(QLatin1String(key));
        if (v.metaType().id() != QMetaType::QStringList)
            problem += QStringLiteral(" %1 is not a string list").arg(QLatin1String(key));
    }
    if (out.value(QStringLiteral("ids")).toStringList() != QStringList{QStringLiteral("a"), QStringLiteral("b")})
        problem += QStringLiteral(" ids lost their values");
    if (out.value(QStringLiteral("system")) != QVariant(QStringLiteral("snes")))
        problem += QStringLiteral(" system changed");
    if (out.value(QStringLiteral("colour")) != QVariant(7))
        problem += QStringLiteral(" an unknown key changed");
    if (!gameDataWireFilter({}).isEmpty())
        problem += QStringLiteral(" an empty filter is not empty");
    // ListEntries: the filter converted as above, `offset` and `limit` as `u` (never the `i` an int is).
    const QVariantList list = gameDataListArguments(in, 20, 40);
    if (list.size() != 3)
        return problem.trimmed() + QStringLiteral(" ListEntries has not three arguments");
    if (list.at(0).metaType().id() != QMetaType::QVariantMap
        || list.at(0).toMap().value(QStringLiteral("sha1s")).metaType().id() != QMetaType::QStringList)
        problem += QStringLiteral(" the ListEntries filter is not the wire filter");
    for (int i : {1, 2}) {
        if (list.at(i).metaType().id() != QMetaType::UInt)
            problem += QStringLiteral(" ListEntries argument %1 is not u").arg(i);
    }
    if (list.at(1).toUInt() != 20 || list.at(2).toUInt() != 40)
        problem += QStringLiteral(" offset or limit changed");
    return problem.trimmed();
}

// GameData1.Import's arguments (RUY-1492, ADR-048 A16 point 6): volume s, owner s, args a{sv} with
// `scan` s and `systems` as (a QStringList: never the `av` of a QML array), "" kept, a group named
// twice once, no `systems` without `scan`, no empty `systems`, never `location`. QtDBus runs only on
// Linux, so the arguments are a pure function checked here. Returns "" or what went wrong;
// tst_gamedata.qml asserts it (`gameDataImportCheck`).
static QString checkGameDataImport()
{
    QString problem;
    const QStringList chosen{QStringLiteral("snes"), QString(), QStringLiteral("snes"), QStringLiteral("psx")};
    const QVariantList list = gameDataImportArguments(QStringLiteral("vol-1"), QStringLiteral("p1"),
                                                      QStringLiteral("scan-3"), chosen);
    if (list.size() != 3)
        return QStringLiteral("Import has not three arguments");
    if (list.at(0).metaType().id() != QMetaType::QString || list.at(1).metaType().id() != QMetaType::QString
        || list.at(0).toString() != QLatin1String("vol-1") || list.at(1).toString() != QLatin1String("p1"))
        problem += QStringLiteral(" volume or owner is not its s");
    if (list.at(2).metaType().id() != QMetaType::QVariantMap)
        return (problem + QStringLiteral(" args is not a{sv}")).trimmed();
    const QVariantMap args = list.at(2).toMap();
    if (args.keys() != QStringList{QStringLiteral("scan"), QStringLiteral("systems")})
        problem += QStringLiteral(" args keys are %1").arg(args.keys().join(QLatin1Char(',')));
    if (args.value(QStringLiteral("scan")).metaType().id() != QMetaType::QString
        || args.value(QStringLiteral("scan")).toString() != QLatin1String("scan-3"))
        problem += QStringLiteral(" scan is not its s");
    const QVariant systems = args.value(QStringLiteral("systems"));
    if (systems.metaType().id() != QMetaType::QStringList)
        problem += QStringLiteral(" systems is not a string list");
    if (systems.toStringList() != QStringList{QStringLiteral("snes"), QString(), QStringLiteral("psx")})
        problem += QStringLiteral(" systems are %1").arg(systems.toStringList().join(QLatin1Char(',')));
    // No scan: nothing to send (systems without scan is invalid-argument at the service, and no args
    // would import every group).
    if (gameDataImportArgs(QString(), chosen) || !gameDataImportArguments(QStringLiteral("vol-1"), QStringLiteral("p1"),
                                                                           QString(), chosen).isEmpty())
        problem += QStringLiteral(" args without a scan were built");
    // No group chosen: nothing to send ({scan} alone would mean every group).
    if (gameDataImportArgs(QStringLiteral("scan-3"), {}))
        problem += QStringLiteral(" an empty selection was built (the service reads it as every group)");
    // Only the "" group: kept, not dropped as empty.
    const auto needsSystem = gameDataImportArgs(QStringLiteral("scan-3"), {QString()});
    if (!needsSystem || needsSystem->value(QStringLiteral("systems")).toStringList() != QStringList{QString()})
        problem += QStringLiteral(" the needs-system group was lost");
    return problem.trimmed();
}

// The Entry record of GameData1.ListEntries as the shell's cards read it (RUY-1737): the size is
// the bytes of every member, the sha1 the record's, and the keys the service does not serve default
// so that nothing is flagged that it did not say. Returns "" or what went wrong; tst_gamedata.qml
// asserts it (`gameDataEntryCheck`).
static QString checkGameDataEntry()
{
    QString problem;
    const auto member = [](const char *name, qulonglong size) {
        return QVariantMap{{QStringLiteral("name"), QLatin1String(name)}, {QStringLiteral("size"), size},
                           {QStringLiteral("hashes"), QVariantMap{{QStringLiteral("sha1"), QStringLiteral("aa")}}}};
    };
    const QVariantMap wire{{QStringLiteral("id"), QStringLiteral("e1")},
                           {QStringLiteral("title"), QStringLiteral("Saga")},
                           {QStringLiteral("system"), QStringLiteral("psx")},
                           {QStringLiteral("hashes"), QVariantMap{{QStringLiteral("sha1"), QStringLiteral("bb")}}},
                           {QStringLiteral("members"), QVariantList{member("a.m3u", 100), member("d1", 5000000000ULL),
                                                                    member("d2", 6)}},
                           {QStringLiteral("discs"), quint32(2)},
                           {QStringLiteral("available"), true}};
    const QVariantMap entry = gameDataEntry(wire);
    if (entry.value(QStringLiteral("size")).toULongLong() != 5000000106ULL)
        problem += QStringLiteral(" the size is not the bytes of every member");
    if (entry.value(QStringLiteral("fileName")).toString() != QLatin1String("Saga"))
        problem += QStringLiteral(" a set of discs is not named by its title");
    const QVariantMap file{{QStringLiteral("title"), QStringLiteral("boot")}, {QStringLiteral("members"), QVariantList{member("a/boot.img", 1)}}};
    if (gameDataEntry(file).value(QStringLiteral("fileName")).toString() != QLatin1String("boot.img"))
        problem += QStringLiteral(" a file is not named by its file name");
    if (gameDataEntry({{QStringLiteral("title"), QStringLiteral("boot")}}).value(QStringLiteral("fileName")).toString() != QLatin1String("boot"))
        problem += QStringLiteral(" an entry with no member has no name");
    if (entry.value(QStringLiteral("sha1")).toString() != QLatin1String("bb"))
        problem += QStringLiteral(" the sha1 is not the record's");
    if (entry.value(QStringLiteral("discs")).toInt() != 2 || !entry.value(QStringLiteral("available")).toBool())
        problem += QStringLiteral(" discs or available lost");
    if (entry.value(QStringLiteral("region")).toString() != QString())
        problem += QStringLiteral(" a missing region is not empty");
    if (!entry.value(QStringLiteral("identified")).toBool() || !entry.value(QStringLiteral("missing")).toStringList().isEmpty())
        problem += QStringLiteral(" an unserved identified or missing is flagged");
    if (entry.value(QStringLiteral("memberSha1s")).toStringList() != QStringList(3, QStringLiteral("aa")))
        problem += QStringLiteral(" the members' sha1s are not read");
    // Sorted, whatever the members' order; a member without one leaves none.
    const auto of = [](const QStringList &sha1s) {
        QVariantList members;
        for (const QString &sha1 : sha1s)
            members.append(QVariantMap{{QStringLiteral("hashes"), sha1.isEmpty() ? QVariantMap() : QVariantMap{{QStringLiteral("sha1"), sha1}}}});
        return gameDataEntry({{QStringLiteral("members"), members}}).value(QStringLiteral("memberSha1s")).toStringList();
    };
    if (of({QStringLiteral("cc"), QStringLiteral("aa"), QStringLiteral("cc")}) != QStringList({QStringLiteral("aa"), QStringLiteral("cc"), QStringLiteral("cc")}))
        problem += QStringLiteral(" the members' sha1s are not sorted or one is lost");
    if (!of({QStringLiteral("aa"), QString()}).isEmpty())
        problem += QStringLiteral(" a member without a sha1 is not told");
    // The record's `identified` is read as it is, true or false (RUY-1767).
    QVariantMap matched = wire;
    matched.insert(QStringLiteral("identified"), true);
    QVariantMap unmatched = wire;
    unmatched.insert(QStringLiteral("identified"), false);
    if (!gameDataEntry(matched).value(QStringLiteral("identified")).toBool())
        problem += QStringLiteral(" an identified record reads as unidentified");
    if (gameDataEntry(unmatched).value(QStringLiteral("identified")).toBool())
        problem += QStringLiteral(" an unidentified record reads as identified");
    if (gameDataEntry({}).value(QStringLiteral("available")).toBool() || gameDataEntry({}).value(QStringLiteral("discs")).toInt() != 1)
        problem += QStringLiteral(" an empty record is available or has no disc");
    return problem.trimmed();
}

// The Inspect record of Play1 as the client reads it (RUY-2009): every play_rom_* key of a package that needs a ROM reaches
// QML, and a package that needs none has none of them. Returns "" or what went wrong; tst_installusb.qml asserts it
// (`playInfoCheck`).
static QString checkPlayInfoRecord()
{
    const QStringList sha1s{QString(40, QLatin1Char('a')), QString(40, QLatin1Char('b'))};
    const QVariantMap port{{QStringLiteral("id"), QStringLiteral("com.example.dx")},
                           {QStringLiteral("play_rom_system"), QStringLiteral("megadrive")},
                           {QStringLiteral("play_rom_system_name"), QStringLiteral("Sega Mega Drive / Genesis")},
                           {QStringLiteral("play_rom_name"), QStringLiteral("Lanternfall")},
                           {QStringLiteral("play_rom_size"), qulonglong(1048576)},
                           {QStringLiteral("play_rom_sha1s"), sha1s}};
    const QVariantMap seen = playInfoFromRecord(QStringLiteral("/x"), port).toVariant();
    const QVariantMap want{{QStringLiteral("playRomSystem"), QStringLiteral("megadrive")},
                           {QStringLiteral("playRomSystemName"), QStringLiteral("Sega Mega Drive / Genesis")},
                           {QStringLiteral("playRomName"), QStringLiteral("Lanternfall")},
                           {QStringLiteral("playRomSize"), qint64(1048576)},
                           {QStringLiteral("playRomSha1s"), sha1s}};
    QString problem;
    for (auto it = want.cbegin(); it != want.cend(); ++it) {
        if (seen.value(it.key()) != it.value())
            problem += QStringLiteral(" %1 is not read").arg(it.key());
        if (playInfoFromRecord(QStringLiteral("/x"), {{QStringLiteral("id"), QStringLiteral("a.b.c")}}).toVariant().contains(it.key()))
            problem += QStringLiteral(" a package that needs no ROM has %1").arg(it.key());
    }
    return problem;
}

// The Item record of Library1.ListItems as the client reads it (RUY-1985 keys, RUY-1986): every play_rom_* key of a port and
// every rom_* key of a ROM entry reaches the item; play_rom_size missing is 0 and the port still requires a ROM; no
// play_rom_system, no ROM requirement; a port linked into a Steam game (RUY-137: the game's keys are its preferred
// installation's, under the game's id) reads the same keys as a port of its own id. Returns "" or what went wrong;
// tst_port_copy.qml asserts it (`libraryItemCheck`).
static QString checkLibraryItemRecord()
{
    QString problem;
    const QStringList matches{QStringLiteral("rom:aa"), QStringLiteral("rom:bb")};
    const QVariantMap port{{QStringLiteral("id"), QStringLiteral("flatpak:play.com.example.dx")},
                           {QStringLiteral("kind"), QStringLiteral("game")},
                           {QStringLiteral("source"), QStringLiteral("flatpak")},
                           {QStringLiteral("play"), true},
                           {QStringLiteral("play_rom_system"), QStringLiteral("megadrive")},
                           {QStringLiteral("play_rom_system_name"), QStringLiteral("Sega Mega Drive / Genesis")},
                           {QStringLiteral("play_rom_name"), QStringLiteral("Lanternfall")},
                           {QStringLiteral("play_rom_size"), qulonglong(1048576)},
                           {QStringLiteral("play_rom_matches"), matches}};
    const LibraryItem item = libraryItemFromRecord(port);
    if (!item.requiresRom || item.playRomSystem != QLatin1String("megadrive")
        || item.playRomSystemName != QLatin1String("Sega Mega Drive / Genesis")
        || item.playRomName != QLatin1String("Lanternfall") || item.playRomSize != 1048576 || item.playRomMatches != matches)
        problem += QStringLiteral(" a port's play_rom_* keys are not all read");
    // No play_rom_size: the package names none, 0 (never a stale or negative size), and the requirement stands.
    QVariantMap noSize = port;
    noSize.remove(QStringLiteral("play_rom_size"));
    noSize.remove(QStringLiteral("play_rom_matches"));
    const LibraryItem unsized = libraryItemFromRecord(noSize);
    if (!unsized.requiresRom || unsized.playRomSize != 0 || !unsized.playRomMatches.isEmpty())
        problem += QStringLiteral(" a missing play_rom_size is not 0 or lost the requirement");
    // No play_rom_matches: the collection is not read yet, which is not "no copy" (RUY-2009): QML has no such key.
    if (unsized.playRomMatchesKnown || unsized.toVariant().contains(QStringLiteral("playRomMatches"))
        || !item.playRomMatchesKnown || item.toVariant().value(QStringLiteral("playRomMatches")).toStringList() != matches)
        problem += QStringLiteral(" a missing play_rom_matches reads as a list");
    // No play_rom_system: an ordinary .play game.
    QVariantMap plain = port;
    plain.remove(QStringLiteral("play_rom_system"));
    if (libraryItemFromRecord(plain).requiresRom)
        problem += QStringLiteral(" a port without play_rom_system requires a ROM");
    // A port linked into a Steam game: the game's id and source, the port's keys.
    QVariantMap grouped = port;
    grouped.insert(QStringLiteral("id"), QStringLiteral("steam:480"));
    grouped.insert(QStringLiteral("source"), QStringLiteral("steam"));
    const LibraryItem game = libraryItemFromRecord(grouped);
    if (game.id != QLatin1String("steam:480") || !game.requiresRom || game.playRomMatches != matches
        || game.playRomName != QLatin1String("Lanternfall"))
        problem += QStringLiteral(" a port grouped into another game does not read its keys");
    // A ROM entry: every rom_* key, rom_size as bytes, rom_ports as ids.
    const QStringList ports{QStringLiteral("flatpak:play.com.example.dx")};
    const QVariantMap rom{{QStringLiteral("id"), QStringLiteral("rom:aa")},
                          {QStringLiteral("source"), QStringLiteral("rom")},
                          {QStringLiteral("rom_system"), QStringLiteral("megadrive")},
                          {QStringLiteral("rom_system_name"), QStringLiteral("Sega Mega Drive / Genesis")},
                          {QStringLiteral("rom_region"), QStringLiteral("Europe")},
                          {QStringLiteral("rom_members"), quint32(1)},
                          {QStringLiteral("rom_discs"), quint32(1)},
                          {QStringLiteral("rom_size"), qulonglong(1048576)},
                          {QStringLiteral("rom_ports"), ports}};
    const LibraryItem entry = libraryItemFromRecord(rom);
    if (entry.romSystem != QLatin1String("megadrive") || entry.romSystemName != QLatin1String("Sega Mega Drive / Genesis")
        || entry.romRegion != QLatin1String("Europe") || entry.romMembers != 1 || entry.romDiscs != 1
        || entry.romSize != 1048576 || entry.romPorts != ports)
        problem += QStringLiteral(" a ROM's rom_* keys are not all read");
    QVariantMap noPorts = rom;
    noPorts.remove(QStringLiteral("rom_ports"));
    noPorts.remove(QStringLiteral("rom_size"));
    const LibraryItem lonely = libraryItemFromRecord(noPorts);
    if (!lonely.romPorts.isEmpty() || lonely.romSize != 0)
        problem += QStringLiteral(" a ROM without rom_ports or rom_size has some");
    return problem.trimmed();
}

// The arguments of Platform1.Manage.AnswerAccess as QtDBus marshals them: request s, choice s and
// the ids `as` (a QStringList, never the `av` of a QML array). QtDBus runs only on Linux, so the
// arguments are a pure function checked here. Returns "" or what went wrong; tst_platform_access.qml
// asserts it (`accessAnswerCheck`).
static QString checkAccessAnswerArguments()
{
    QString problem;
    const QVariantList args = accessAnswerArguments(QStringLiteral("r1"), QStringLiteral("once"),
                                                    {QStringLiteral("a"), QStringLiteral("b")});
    if (args.size() != 3)
        return QStringLiteral("AnswerAccess has not three arguments");
    if (args.at(0).metaType().id() != QMetaType::QString || args.at(0).toString() != QLatin1String("r1"))
        problem += QStringLiteral(" the request is not the first s");
    if (args.at(1).metaType().id() != QMetaType::QString || args.at(1).toString() != QLatin1String("once"))
        problem += QStringLiteral(" the choice is not the second s");
    if (args.at(2).metaType().id() != QMetaType::QStringList
        || args.at(2).toStringList() != QStringList{QStringLiteral("a"), QStringLiteral("b")})
        problem += QStringLiteral(" the ids are not an as");
    if (accessAnswerArguments(QStringLiteral("r"), QStringLiteral("cancel"), {}).at(2).metaType().id() != QMetaType::QStringList)
        problem += QStringLiteral(" no ids is not an empty as");
    // RUY-1720: ManageClosed and AccessClosed are (request s, reason s); the backend signals they are
    // connected to must take exactly two strings, or QtDBus would not fill them.
    for (const char *signal : {PlatformBackend::manageClosedSignal(), PlatformBackend::accessClosedSignal()}) {
        const int index = PlatformBackend::staticMetaObject.indexOfSignal(QMetaObject::normalizedSignature(signal + 1));
        const QMetaMethod method = index >= 0 ? PlatformBackend::staticMetaObject.method(index) : QMetaMethod();
        if (!method.isValid() || method.parameterCount() != 2 || method.parameterMetaType(0) != QMetaType::fromType<QString>()
            || method.parameterMetaType(1) != QMetaType::fromType<QString>())
            problem += QStringLiteral(" %1 is not (request s, reason s)").arg(QLatin1String(signal + 1));
    }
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

// The one ACL writer's bytes (UserAcl, RUY-1782): the kernel's posix_acl_xattr layout (version 2, then
// 8-byte entries user_obj, user, group_obj, mask, other, little-endian on x86), checked against bytes
// written out by hand, for the folder ACL of KitUiWriter and the socket ACL of ProfileSockets; the two
// xattr names; the plain-name rule a user name must pass before it reaches a path.
// Returns "" or what went wrong; tst_kit_ui_json.qml asserts it (`userAclCheck`).
static QString checkUserAcl()
{
    QString problem;
    const auto expect = [&](const char *what, const QByteArray &got, const char *hex) {
        if (got.toHex() != QByteArray(hex))
            problem += QStringLiteral(" %1: %2").arg(QLatin1String(what), QString::fromLatin1(got.toHex()));
    };
    // owner rwx, user 1001 r-x, group ---, mask r-x, other ---.
    expect("folder", UserAcl::xattr(UserAcl::All, 1001, UserAcl::ReadExecute),
           "02000000" "01000700ffffffff" "02000500e9030000" "04000000ffffffff" "10000500ffffffff" "20000000ffffffff");
    // owner rw-, user 1001 rw-, group ---, mask rw-, other --- (the socket's, as before RUY-1782).
    expect("socket", UserAcl::xattr(UserAcl::ReadWrite, 1001, UserAcl::ReadWrite),
           "02000000" "01000600ffffffff" "02000600e9030000" "04000000ffffffff" "10000600ffffffff" "20000000ffffffff");
    if (qstrcmp(UserAcl::xattrName(UserAcl::Kind::Access), "system.posix_acl_access") != 0
        || qstrcmp(UserAcl::xattrName(UserAcl::Kind::Default), "system.posix_acl_default") != 0)
        problem += QStringLiteral(" wrong xattr names");
    for (const QString &bad : {QString(), QStringLiteral("."), QStringLiteral(".."), QStringLiteral(".ruya-a"),
                               QStringLiteral("ruya-a/b"), QStringLiteral("../ruya-a"), QStringLiteral("ruya-a\\..\\ruya-b"),
                               QStringLiteral("ruya-a") + QChar(0) + QStringLiteral("x")}) {
        if (UserAcl::plainName(bad))
            problem += QStringLiteral(" %1 passed as a plain name").arg(bad);
    }
    if (!UserAcl::plainName(QStringLiteral("ruya-p1")))
        problem += QStringLiteral(" ruya-p1 is not a plain name");
    return problem.trimmed();
}

// Audio.uiSoundGain (RUY-1794), which SoundPlayer applies and ui.json carries as uiSoundGain (RUY-1782): the
// "UI sounds" channel / 100, clamped to 0..1, 1 when unset. The channel map is fed straight in (the mock's
// setChannelVolume clamps to 0..100 itself). Returns "" or what went wrong; tst_audio.qml asserts it
// (`audioUiSoundGainCheck`).
static QString checkAudioUiSoundGain()
{
    QString problem;
    const auto expect = [&](const QVariantMap &volumes, double want, const char *what) {
        const double got = Audio::uiGainOf(volumes);
        if (!qFuzzyCompare(got + 1.0, want + 1.0))
            problem += QStringLiteral(" %1: %2").arg(QLatin1String(what)).arg(got);
    };
    const QString ui = QStringLiteral("ui");
    expect({}, 1.0, "unset");
    expect({{ui, 100}}, 1.0, "100");
    expect({{ui, 40}}, 0.4, "40");
    expect({{ui, 0}}, 0.0, "0");
    expect({{ui, 150}}, 1.0, "150 (clamped)");
    expect({{ui, -20}}, 0.0, "-20 (clamped)");
    expect({{ui, QStringLiteral("loud")}}, 1.0, "not a number");
    expect({{QStringLiteral("media"), 10}}, 1.0, "another channel only");
    return problem.trimmed();
}

// A 16-bit PCM WAV file of these samples (interleaved).
static QByteArray cueWav(const QList<qint16> &samples, quint16 channels, quint32 rate)
{
    QByteArray wav;
    QDataStream out(&wav, QIODevice::WriteOnly);
    out.setByteOrder(QDataStream::LittleEndian);
    const quint32 bytes = quint32(samples.size() * 2);
    out.writeRawData("RIFF", 4);
    out << quint32(36 + bytes);
    out.writeRawData("WAVEfmt ", 8);
    out << quint32(16) << quint16(1) << channels << rate << quint32(rate * channels * 2) << quint16(channels * 2) << quint16(16);
    out.writeRawData("data", 4);
    out << bytes;
    for (qint16 sample : samples)
        out << sample;
    return wav;
}

// CueMixer and SoundTheme::readCue (RUY-2198): what the shell's cue stream is made of. Returns "" or what went
// wrong; tst_sounds.qml asserts it (`cueMixerCheck`).
static QString checkCueMixer()
{
    QString problem;
    const auto expect = [&](const QList<float> &got, const QList<float> &want, const char *what) {
        bool same = got.size() == want.size();
        for (qsizetype i = 0; same && i < got.size(); ++i)
            same = qAbs(got[i] - want[i]) < 0.0001f;
        if (!same) {
            problem += QStringLiteral(" %1:").arg(QLatin1String(what));
            for (float v : got)
                problem += QStringLiteral(" %1").arg(v);
            problem += QLatin1Char(';');
        }
    };
    const auto read = [](CueMixer &mixer, int frames) {
        const QByteArray data = mixer.read(frames * CueMixer::FrameBytes);
        QList<float> out(data.size() / qsizetype(sizeof(float)));
        std::memcpy(out.data(), data.constData(), std::size_t(out.size()) * sizeof(float));
        return out;
    };
    const auto samples = [](QList<float> list) { return std::make_shared<const QList<float>>(std::move(list)); };

    CueMixer mixer;
    expect(read(mixer, 4), {}, "silent without a cue");
    mixer.add(samples({0.5f, -0.5f, 0.25f, 0.25f, 0.1f, 0.1f}), 0.5f);
    expect(read(mixer, 1), {0.25f, -0.25f}, "the gain");
    mixer.add(samples({0.5f, 0.5f}), 1.0f);
    if (mixer.bytesAvailable() != 2 * CueMixer::FrameBytes)
        problem += QStringLiteral(" the longest cue counts: %1;").arg(mixer.bytesAvailable());
    expect(read(mixer, 8), {0.625f, 0.625f, 0.05f, 0.05f}, "two cues sum, each from its own place");
    if (mixer.isActive() || mixer.bytesAvailable() != 0)
        problem += QStringLiteral(" an ended cue is still there;");
    mixer.add(samples({0.9f, -0.9f}), 1.0f);
    mixer.add(samples({0.9f, -0.9f}), 1.0f);
    expect(read(mixer, 1), {1.0f, -1.0f}, "the sum stays inside -1..1");
    mixer.add(samples({1.0f, 1.0f}), 1.0f);
    for (std::size_t i = 0; i < CueMixer::MaxVoices; ++i)
        mixer.add(samples({0.01f, 0.01f}), 1.0f);
    expect(read(mixer, 1), {0.16f, 0.16f}, "one cue too many ends the oldest");

    // An output that was slow to start: of the cues that wait, the one that is in time and the newest late one.
    const QDeadlineTimer late(0);
    mixer.add(samples({0.1f, 0.1f, 0.1f, 0.1f}), 1.0f, late);
    expect(read(mixer, 1), {0.1f, 0.1f}, "a lone late cue sounds");
    mixer.add(samples({0.5f, 0.5f}), 1.0f, late);
    mixer.add(samples({0.5f, 0.5f}), 1.0f, late);
    mixer.add(samples({0.02f, 0.02f}), 1.0f);
    mixer.add(samples({0.04f, 0.04f}), 1.0f, late);
    expect(read(mixer, 1), {0.16f, 0.16f}, "late cues with a newer one behind them are dropped, a begun one is not");
    if (mixer.isActive())
        problem += QStringLiteral(" a dropped cue is still there;");

    QTemporaryDir dir;
    const auto cue = [&](const QByteArray &wav, QString *why) {
        const QString path = dir.filePath(QStringLiteral("cue.wav"));
        QFile file(path);
        if (file.open(QIODevice::WriteOnly))
            file.write(wav);
        file.close();
        return SoundTheme::readCue(path, why);
    };
    QString why;
    expect(cue(cueWav({16384, -16384}, 1, 48000), &why), {0.5f, 0.5f, -0.5f, -0.5f}, "a mono file is on both sides");
    expect(cue(cueWav({16384, -8192, 0, 8192}, 2, 48000), &why), {0.5f, -0.25f, 0.0f, 0.25f}, "a stereo file keeps its sides");
    if (!why.isEmpty())
        problem += QStringLiteral(" a good file: %1;").arg(why);
    expect(cue(cueWav({16384}, 1, 44100), &why), {}, "another sample rate is refused");
    if (!why.contains(QLatin1String("sample rate")))
        problem += QStringLiteral(" the refusal says why: '%1';").arg(why);
    return problem.trimmed();
}

// CueOutput with a real output, where the machine has one (RUY-2198): cues played over each other, two outputs'
// lives, the second ended while a cue sounds. The samples are zeros: nothing is heard. Everything the cue
// thread owns must also end there; Qt logs a line about "another thread" when a notifier or a timer does not.
// Returns "" or those lines; tst_sounds.qml asserts it (`cueOutputCheck`).
static QStringList threadComplaints;
static QtMessageHandler handlerBeforeCues = nullptr;
static QString checkCueOutput()
{
    QTemporaryDir dir;
    const QString path = dir.filePath(QStringLiteral("silence.wav"));
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return QStringLiteral("no temporary file");
    file.write(cueWav(QList<qint16>(2400), 1, 48000));      // 50 ms
    file.close();

    threadComplaints.clear();
    static QBasicMutex lock;
    handlerBeforeCues = qInstallMessageHandler([](QtMsgType type, const QMessageLogContext &context, const QString &text) {
        if (text.contains(QLatin1String("another thread")) || text.contains(QLatin1String("different thread"))) {
            const QMutexLocker guard(&lock);
            threadComplaints.append(text);
        } else if (handlerBeforeCues) {
            handlerBeforeCues(type, context, text);
        }
    });
    for (int life = 0; life < 2; ++life) {
        const std::shared_ptr<CueOutput> output = CueOutput::shared();
        output->setCue(1, path);
        for (int i = 0; i < 10; ++i) {
            output->play(1, 1.0f);
            QTest::qWait(20);
        }
    }
    qInstallMessageHandler(handlerBeforeCues);
    return threadComplaints.join(QStringLiteral("; "));
}

// An audio output for the tests: it holds up to 40 ms like the real one, and takes them only in serve(), so one
// that nobody serves is a sound server that does not answer. `heard` is what came out.
class FakeCueStream : public CueStream
{
public:
    static constexpr qint64 HoldBytes = 1920 * CueMixer::FrameBytes;

    // Connected as QAudioSink does it (Qt 6.11.3): in the mixer's name, never taken back. `ghostReads` counts
    // what reaches a stream that is gone; a real one would use freed memory there.
    explicit FakeCueStream(int *ghostReads = nullptr)
    {
        connect(&mixer(), &QIODevice::readyRead, &mixer(), [this, ghostReads, alive = std::weak_ptr<int>(m_alive)] {
            if (!alive.expired())
                fill();
            else if (ghostReads)
                ++*ghostReads;
        });
    }

    void resume() override { suspended = false; }
    void suspend() override { suspended = true; }
    bool isDrained() const override { ++drainedAsked; return m_held.isEmpty(); }
    void setAudible(bool on) override { audible = on; }

    void serve()
    {
        while (!suspended && !m_held.isEmpty()) {
            QList<float> out(m_held.size() / qsizetype(sizeof(float)));
            std::memcpy(out.data(), m_held.constData(), std::size_t(m_held.size()));
            for (const float sample : std::as_const(out))
                heard.append(audible ? sample : 0.0f);
            m_held.clear();
            fill();
        }
        emit drained();
    }

    bool suspended = true;
    bool audible = true;
    mutable int drainedAsked = 0;
    QList<float> heard;

private:
    void fill() { m_held += mixer().read(HoldBytes - m_held.size()); }

    const std::shared_ptr<int> m_alive = std::make_shared<int>(0);
    QByteArray m_held;
};

// CueWorker on an output that stalls (RUY-2198): a cue is heard late and whole, and one that waited too long is
// never heard, not even the part in the stream's own buffer (the few ms a real server already took may be). Returns "" or what went wrong; tst_sounds.qml asserts it.
static QString checkCueStall()
{
    QTemporaryDir dir;
    const QString path = dir.filePath(QStringLiteral("cue.wav"));
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return QStringLiteral("no temporary file");
    file.write(cueWav(QList<qint16>(5760, 16384), 1, 48000));       // 120 ms at 0.5
    file.close();
    const QList<float> whole(5760 * CueMixer::Channels, 0.5f);

    FakeCueStream *stream = nullptr;
    CueWorker worker([&stream](const QAudioDevice &) {
        auto made = std::make_unique<FakeCueStream>();
        stream = made.get();
        return made;
    }, 50);
    worker.setDevice(QAudioDevice());
    worker.setCue(1, path);
    const auto play = [&] { worker.play(1, 1.0f, QDeadlineTimer(CueOutput::LateMs)); };

    QString problem;
    const auto expect = [&problem](bool ok, const char *what) {
        if (!ok)
            problem += QStringLiteral(" %1;").arg(QLatin1String(what));
    };

    play();
    expect(QTest::qWaitFor([&] { return stream->suspended || stream->drainedAsked >= 2 || !stream->audible; }),
           "the running stream is looked at");
    expect(!stream->suspended, "suspended before the cue was heard");
    stream->serve();
    expect(stream->heard == whole, "a cue on a slow output is heard late and whole");
    stream->heard.clear();
    play();
    stream->serve();
    expect(stream->heard == whole, "the cue after it is heard alone");
    expect(QTest::qWaitFor([&] { return stream->suspended; }), "suspended when nothing sounds");

    stream->heard.clear();
    play();
    expect(QTest::qWaitFor([&] { return !stream->audible; }), "an output that takes nothing is given up");
    play();
    stream->serve();
    expect(!stream->heard.isEmpty() && stream->heard.count(0.0f) == stream->heard.size(),
           "nothing old is heard when the output comes back");
    expect(QTest::qWaitFor([&] { return stream->suspended; }), "suspended when the held part is out");
    stream->heard.clear();
    play();
    stream->serve();
    expect(stream->heard == whole, "a cue after the stall is heard whole and alone");
    return problem.trimmed();
}

// CueWorker when the output changes while a cue waits (RUY-2198): nothing stays connected to the old stream, and
// the next cue is heard whole and alone. Returns "" or what went wrong; tst_sounds.qml asserts it.
static QString checkCueOutputChange()
{
    QTemporaryDir dir;
    const QString path = dir.filePath(QStringLiteral("cue.wav"));
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return QStringLiteral("no temporary file");
    file.write(cueWav(QList<qint16>(5760, 16384), 1, 48000));       // 120 ms at 0.5
    file.close();

    int ghostReads = 0;
    FakeCueStream *stream = nullptr;
    QList<QPointer<QObject>> mixers;
    CueWorker worker([&](const QAudioDevice &) {
        auto made = std::make_unique<FakeCueStream>(&ghostReads);
        stream = made.get();
        mixers.append(&made->mixer());
        return made;
    });
    worker.setCue(1, path);
    const auto play = [&] { worker.play(1, 1.0f, QDeadlineTimer(CueOutput::LateMs)); };

    QString problem;
    for (int change = 0; change < 3; ++change) {
        worker.open(QAudioDevice());
        play();                                     // the first two are cut off, 40 ms held and 80 waiting
    }
    stream->serve();
    if (stream->heard != QList<float>(5760 * CueMixer::Channels, 0.5f))
        problem += QStringLiteral(" the cue after two changes is not whole and alone: %1 samples;").arg(stream->heard.size());
    if (ghostReads != 0)
        problem += QStringLiteral(" %1 reads by a stream that is gone;").arg(ghostReads);
    if (mixers.size() != 3 || mixers[0] || mixers[1] || !mixers[2])
        problem += QStringLiteral(" a closed output's mixer lives on;");
    return problem.trimmed();
}

// SoundCue.play() reaches the output, at its volume, and a muted one does not (RUY-2198). The output is a
// FakeCueStream that serves itself on the cue thread. Returns "" or what went wrong; tst_sounds.qml asserts it.
static QString checkSoundCue()
{
    QTemporaryDir dir;
    const QString path = dir.filePath(QStringLiteral("cue.wav"));
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return QStringLiteral("no temporary file");
    file.write(cueWav(QList<qint16>(480, 16384), 1, 48000));        // 10 ms at 0.5
    file.close();

    const auto heard = std::make_shared<std::atomic<int>>(0);       // samples at 0.25: the file at half volume
    const std::shared_ptr<CueOutput> output = CueOutput::shared([heard](const QAudioDevice &) {
        auto stream = std::make_unique<FakeCueStream>();
        QObject::connect(&stream->mixer(), &QIODevice::readyRead, stream.get(), [heard, s = stream.get()] {
            s->serve();
            *heard += int(s->heard.count(0.25f));
            s->heard.clear();
        });
        return stream;
    });

    SoundCue muted;
    muted.setMuted(true);
    muted.setVolume(0.5);
    muted.setSource(QUrl::fromLocalFile(path));
    muted.play();
    SoundCue cue;
    cue.setVolume(0.5);
    cue.setSource(QUrl::fromLocalFile(path));
    cue.play();
    const int once = 480 * CueMixer::Channels;
    if (!QTest::qWaitFor([&] { return *heard >= once; }))
        return QStringLiteral("play() was not heard");
    return *heard == once ? QString() : QStringLiteral("%1 samples heard, not %2").arg(int(*heard)).arg(once);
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

// The checks of the cue stream that wait, for tst_sounds.qml only (`cueOutputCheck`): each takes up to a second.
class CueOutputCheck : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;
    Q_INVOKABLE QString run() const { return checkCueOutput(); }
    Q_INVOKABLE QString stall() const { return checkCueStall(); }
    Q_INVOKABLE QString outputChange() const { return checkCueOutputChange(); }
    Q_INVOKABLE QString soundCue() const { return checkSoundCue(); }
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
        static const QString gameDataFilter = checkGameDataFilter();
        engine->rootContext()->setContextProperty(QStringLiteral("gameDataFilterCheck"), gameDataFilter);
        static const QString importCheck = checkGameDataImport();
        engine->rootContext()->setContextProperty(QStringLiteral("gameDataImportCheck"), importCheck);
        static const QString entryCheck = checkGameDataEntry();
        engine->rootContext()->setContextProperty(QStringLiteral("gameDataEntryCheck"), entryCheck);
        static const QString libraryItem = checkLibraryItemRecord();
        engine->rootContext()->setContextProperty(QStringLiteral("libraryItemCheck"), libraryItem);
        static const QString playInfo = checkPlayInfoRecord();
        engine->rootContext()->setContextProperty(QStringLiteral("playInfoCheck"), playInfo);
        static const QString accessAnswer = checkAccessAnswerArguments();
        engine->rootContext()->setContextProperty(QStringLiteral("accessAnswerCheck"), accessAnswer);
        static const QString wallpaperCheck = checkWallpaperPersistence();
        engine->rootContext()->setContextProperty(QStringLiteral("wallpaperPersistence"), wallpaperCheck);
        static const QString pauseCheck = checkPausePersistence();
        engine->rootContext()->setContextProperty(QStringLiteral("pausePersistence"), pauseCheck);
        static const QString overlayCheck = checkOverlayPersistence();
        engine->rootContext()->setContextProperty(QStringLiteral("overlayPersistence"), overlayCheck);
        static QTemporaryDir artDir;
        static const QString artPath = writeArtFixtures(artDir);
        static const QString userAcl = checkUserAcl();
        engine->rootContext()->setContextProperty(QStringLiteral("userAclCheck"), userAcl);
        static const QString soundGain = checkAudioUiSoundGain();
        engine->rootContext()->setContextProperty(QStringLiteral("audioUiSoundGainCheck"), soundGain);
        static const QString cueMixer = checkCueMixer();
        engine->rootContext()->setContextProperty(QStringLiteral("cueMixerCheck"), cueMixer);
        engine->rootContext()->setContextProperty(QStringLiteral("cueOutputCheck"), new CueOutputCheck(engine));
        // ui-v1's bounds, the numbers the schema states (RUY-1803; tst_kit_ui_json.qml compares them).
        engine->rootContext()->setContextProperty(
            QStringLiteral("uiJsonBounds"),
            QVariantMap{{QStringLiteral("maxUiScale"), RuyaKit::UiJson::MaxUiScale},
                        {QStringLiteral("maxThemeLength"), RuyaKit::UiJson::MaxThemeLength},
                        {QStringLiteral("maxLanguageLength"), RuyaKit::UiJson::MaxLanguageLength},
                        {QStringLiteral("languagePattern"), QString::fromLatin1(RuyaKit::UiJson::LanguagePattern)}});
        // ui.json's writer gets this file system in tst_kit_ui_json.qml: a fresh temporary folder per engine.
        engine->rootContext()->setContextProperty(QStringLiteral("kitUiFs"), new TestKitUiFs(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("artFixtures"), artPath);
        engine->rootContext()->setContextProperty(QStringLiteral("artServer"), new ArtServer(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("windowGuard"), new WindowGuard(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("keySender"), new KeySender(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("shotsDir"),
                                                  qEnvironmentVariable("RUYA_SHOTS_DIR"));
    }
};

QUICK_TEST_MAIN_WITH_SETUP(ruyashell, Setup)

#include "tst_main.moc"
