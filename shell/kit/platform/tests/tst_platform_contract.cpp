// The contract test of RuyaPlatform (RUY-1407): the member table (Platform1Members.h) against
// api/dbus/org.ruyaos.Platform1.xml, read with QXmlStreamReader (QDBusIntrospection is private Qt API,
// ADR-015 A2.1), and the facades' meta-objects against the table. A member added to the XML, an argument
// renamed or retyped, a record key changed or a facade member that does not follow the table fails here.

#include "Platform1Members.h"

#include <QFile>
#include <QHash>
#include <QMetaMethod>
#include <QQmlEngine>
#include <QRegularExpression>
#include <QSet>
#include <QXmlStreamReader>
#include <QtTest>

using namespace ruya::platform1;

namespace {

// Not bound. Declared in the XML, not served by ruya-platform (a call is UnknownMethod): their bindings
// come with the service (in-place locations RUY-1420).
const QStringList NotBuilt = {
    QStringLiteral("org.ruyaos.Platform1.RomsManage.Move"),
    QStringLiteral("org.ruyaos.Platform1.RomsManage.AddLocation"),
    QStringLiteral("org.ruyaos.Platform1.RomsManage.RemoveLocation"),
};

// The facades' members that are no member of the XML: OpenArt's pictures (ADR-048 A33.8).
const QHash<QByteArray, QByteArray> KitOnly = {
    {"artUrl", "QString artUrl(QString id, QString token)"},
};

// The interfaces RuyaPlatform binds, with the QML singleton of each.
const QList<QPair<QString, QString>> Bound = {
    {QString::fromLatin1(LifecycleInterface), QStringLiteral("Lifecycle")},
    {QString::fromLatin1(RomsManageInterface), QStringLiteral("RomsManage")},
    {QString::fromLatin1(SavesManageInterface), QStringLiteral("SavesManage")},
};

struct XmlMember
{
    Kind kind = Kind::Method;
    QList<Arg> in;
    QList<Arg> out;
};

struct Contract
{
    QHash<QString, XmlMember> members;            // "interface.member"
    QStringList order;                            // the XML's order
    QHash<QString, QList<Arg>> records;           // "<name> record (a{sv}), keys:" blocks
    QString error;
};

// The record blocks of one comment: the key lines are the lines at the first key line's indent; a deeper
// line continues a description; a blank line or a shallower one ends the block.
void readRecords(const QString &comment, QHash<QString, QList<Arg>> &records)
{
    static const QRegularExpression head(QStringLiteral("^\\s*(\\w+) record \\(a\\{sv\\}\\), keys:\\s*$"));
    static const QRegularExpression keyLine(QStringLiteral("^( +)(\\w+) +(\\S+)(\\s|$)"));
    const QStringList lines = comment.split(QLatin1Char('\n'));
    for (qsizetype i = 0; i < lines.size(); ++i) {
        const QRegularExpressionMatch h = head.match(lines.at(i));
        if (!h.hasMatch())
            continue;
        QList<Arg> keys;
        qsizetype indent = -1;
        for (qsizetype j = i + 1; j < lines.size(); ++j) {
            const QString &line = lines.at(j);
            if (line.trimmed().isEmpty())
                break;
            const qsizetype lead = line.size() - QString(line).remove(QRegularExpression(QStringLiteral("^ +"))).size();
            if (indent < 0)
                indent = lead;
            if (lead < indent)
                break;
            if (lead > indent)
                continue;
            const QRegularExpressionMatch k = keyLine.match(line);
            if (!k.hasMatch())
                break;
            keys.append({k.captured(2), k.captured(3)});
        }
        records.insert(h.captured(1), keys);
    }
}

Contract readContract(const QString &path)
{
    Contract c;
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        c.error = QStringLiteral("cannot read ") + path;
        return c;
    }
    QXmlStreamReader xml(&file);
    QString interface;
    QString current;
    while (!xml.atEnd()) {
        xml.readNext();
        if (xml.isComment()) {
            readRecords(xml.text().toString(), c.records);
        } else if (xml.isStartElement()) {
            const QStringView tag = xml.name();
            const QString name = xml.attributes().value(QLatin1String("name")).toString();
            if (tag == QLatin1String("interface")) {
                interface = name;
            } else if (tag == QLatin1String("method") || tag == QLatin1String("signal")) {
                current = interface + QLatin1Char('.') + name;
                XmlMember m;
                m.kind = tag == QLatin1String("method") ? Kind::Method : Kind::Signal;
                c.members.insert(current, m);
                c.order.append(current);
            } else if (tag == QLatin1String("arg") && !current.isEmpty()) {
                const Arg arg{name, xml.attributes().value(QLatin1String("type")).toString()};
                XmlMember &m = c.members[current];
                if (xml.attributes().value(QLatin1String("direction")) == QLatin1String("out"))
                    m.out.append(arg);
                else
                    m.in.append(arg);
            }
        } else if (xml.isEndElement()) {
            if (xml.name() == QLatin1String("method") || xml.name() == QLatin1String("signal"))
                current.clear();
            else if (xml.name() == QLatin1String("interface"))
                interface.clear();
        }
    }
    if (xml.hasError())
        c.error = xml.errorString();
    return c;
}

QString describe(const QList<Arg> &args)
{
    QStringList parts;
    for (const Arg &a : args)
        parts.append(a.name + QLatin1Char(':') + a.signature);
    return parts.join(QLatin1Char(' '));
}

// The index after the complete type that starts at `i`.
qsizetype skipType(const QString &signature, qsizetype i)
{
    const QChar c = signature.at(i);
    if (c == QLatin1Char('a'))
        return skipType(signature, i + 1);
    if (c != QLatin1Char('(') && c != QLatin1Char('{'))
        return i + 1;
    int depth = 0;
    for (; i < signature.size(); ++i) {
        const QChar d = signature.at(i);
        if (d == QLatin1Char('(') || d == QLatin1Char('{'))
            ++depth;
        else if ((d == QLatin1Char(')') || d == QLatin1Char('}')) && --depth == 0)
            return i + 1;
    }
    return i;
}

// How many complete types a struct signature "(...)" holds.
int structFieldCount(const QString &signature)
{
    int count = 0;
    for (qsizetype i = 1; i + 1 < signature.size(); i = skipType(signature, i))
        ++count;
    return count;
}

// The C++ type a facade uses for an argument of `signature` (what QML sees).
QByteArray facadeType(const QString &signature)
{
    if (signature == QLatin1String("s"))
        return "QString";
    if (signature == QLatin1String("b"))
        return "bool";
    if (signature == QLatin1String("u"))
        return "uint";
    if (signature == QLatin1String("t") || signature == QLatin1String("x"))
        return "double";
    if (signature == QLatin1String("v"))
        return "QVariant";
    if (signature == QLatin1String("as"))
        return "QStringList";
    if (signature.startsWith(QLatin1String("a{")))
        return "QVariantMap";
    if (signature.startsWith(QLatin1Char('a')))
        return "QVariantList";
    return "?";
}

struct Expected
{
    QByteArray name;
    QMetaMethod::MethodType type;
    QList<QByteArray> types;
    QList<QByteArray> names;
};

QString signatureOf(const QList<QByteArray> &types, const QList<QByteArray> &names)
{
    QStringList parts;
    for (qsizetype i = 0; i < types.size(); ++i)
        parts.append(QString::fromLatin1(types.at(i) + ' ' + names.value(i)));
    return parts.join(QStringLiteral(", "));
}

} // namespace

class PlatformContract : public QObject
{
    Q_OBJECT

private:
    Contract m_xml;

private slots:
    void initTestCase()
    {
        qputenv("RUYA_SERVICES", "mock");
        m_xml = readContract(QStringLiteral(RUYA_PLATFORM1_XML));
        QVERIFY2(m_xml.error.isEmpty(), qPrintable(m_xml.error));
        QVERIFY2(m_xml.members.size() > 20, "the XML parsed to almost nothing");
    }

    // Every bound member is in the XML with the same kind and the same arguments, in order.
    void table_matches_the_xml()
    {
        for (const Member &m : Members) {
            const QString key = QString::fromLatin1(m.interface) + QLatin1Char('.') + QString::fromLatin1(m.name);
            QVERIFY2(m_xml.members.contains(key), qPrintable(key + QStringLiteral(" is bound but not in the XML")));
            const XmlMember &x = m_xml.members.value(key);
            QVERIFY2(x.kind == m.kind, qPrintable(key + QStringLiteral(": a method in one, a signal in the other")));
            QCOMPARE(describe(args(m.in)), describe(x.in));
            QCOMPARE(describe(args(m.out)), describe(x.out));
            if (m.kind == Kind::Method)
                QVERIFY2(describe(x.out).startsWith(QLatin1String("status:s")), qPrintable(key + QStringLiteral(": status is not the first out-argument")));
            const QStringList names = recordNames(m);
            for (const QString &name : names)
                QVERIFY2(record(name), qPrintable(key + QStringLiteral(": no record table ") + name));
            // Of a method's answer or a signal, each argument that carries records has its name.
            const QList<Arg> served = args(m.kind == Kind::Method ? m.out : m.in);
            const auto carrying = std::count_if(served.cbegin(), served.cend(), [](const Arg &a) { return carriesRecords(a.signature); });
            QVERIFY2(names.size() == carrying, qPrintable(key + QStringLiteral(" names another number of records than it carries")));
        }
    }

    // Every member of the bound interfaces is bound, or listed as declared-only; nothing twice.
    void every_xml_member_is_bound_or_not_built()
    {
        QSet<QString> bound;
        for (const Member &m : Members) {
            const QString key = QString::fromLatin1(m.interface) + QLatin1Char('.') + QString::fromLatin1(m.name);
            QVERIFY2(!bound.contains(key), qPrintable(key + QStringLiteral(" is in the table twice")));
            bound.insert(key);
        }
        for (const QString &key : NotBuilt) {
            QVERIFY2(m_xml.members.contains(key), qPrintable(key + QStringLiteral(" is listed as not built but is not in the XML")));
            QVERIFY2(!bound.contains(key), qPrintable(key + QStringLiteral(" is bound and listed as not built")));
        }
        for (const QString &key : m_xml.order) {
            const bool inBound = std::any_of(Bound.cbegin(), Bound.cend(), [&key](const auto &b) {
                return key.startsWith(b.first + QLatin1Char('.')) && !key.mid(b.first.size() + 1).contains(QLatin1Char('.'));
            });
            if (inBound)
                QVERIFY2(bound.contains(key) || NotBuilt.contains(key), qPrintable(key + QStringLiteral(" is in the XML but neither bound nor listed as not built")));
        }
    }

    // The record tables equal the XML's blocks, key by key with each signature.
    void records_match_the_xml()
    {
        for (const Record &r : Records) {
            const QString name = QString::fromLatin1(r.name);
            QVERIFY2(m_xml.records.contains(name), qPrintable(QStringLiteral("no \"") + name + QStringLiteral(" record (a{sv}), keys:\" block in the XML")));
            QCOMPARE(describe(args(r.keys)), describe(m_xml.records.value(name)));
            // A key that carries records names theirs, or they would reach QML unchecked.
            const QList<Arg> keys = args(r.keys);
            const bool carries = std::any_of(keys.cbegin(), keys.cend(), [](const Arg &k) { return carriesRecords(k.signature); });
            QVERIFY2(carries == (record(QString::fromLatin1(r.nested)) != nullptr), qPrintable(name + QStringLiteral(": its nested record")));
        }
    }

    // Each struct the binding names fields of is carried by a bound argument or record key, with one name
    // per field.
    void structs_name_every_field()
    {
        for (const Struct &s : Structs) {
            const QString sig = QString::fromLatin1(s.signature);
            const int fields = int(QString::fromLatin1(s.fields).split(QLatin1Char(' ')).size());
            QCOMPARE(fields, structFieldCount(sig));
            bool used = false;
            for (const Member &m : Members)
                used = used || (describe(args(m.in)) + QLatin1Char(' ') + describe(args(m.out))).contains(QLatin1String(":a") + sig);
            for (const Record &r : Records)
                used = used || QString::fromLatin1(r.keys).contains(QLatin1String(":a") + sig);
            QVERIFY2(used, qPrintable(sig + QStringLiteral(" is carried by no bound member or record")));
        }
    }

    // The facades follow the table: a method is an invokable returning its call number with the
    // in-arguments' types and names, answered by <qml>Finished(call, status, out-arguments); a signal is
    // <qml>(arguments). And they have nothing else but the mock hooks.
    void facades_follow_the_table()
    {
        QQmlEngine engine;
        engine.addImportPath(QStringLiteral(RUYAKIT_IMPORT_DIR));
        for (const auto &b : Bound) {
            QObject *facade = engine.singletonInstance<QObject *>(QStringLiteral("RuyaPlatform"), b.second);
            QVERIFY2(facade, qPrintable(QStringLiteral("RuyaPlatform.") + b.second + QStringLiteral(" did not load")));
            QList<Expected> expected;
            for (const Member &m : Members) {
                if (QString::fromLatin1(m.interface) != b.first || !*m.qml)
                    continue;   // another interface's, or called by the binding itself
                Expected e;
                e.name = m.qml;
                const QList<Arg> ins = args(m.in);
                for (const Arg &a : ins) {
                    e.types.append(facadeType(a.signature));
                    e.names.append(lowerCamel(a.name).toLatin1());
                }
                if (m.kind == Kind::Signal) {
                    e.type = QMetaMethod::Signal;
                    expected.append(e);
                    continue;
                }
                e.type = QMetaMethod::Method;
                expected.append(e);
                Expected done;
                done.name = QByteArray(m.qml) + "Finished";
                done.type = QMetaMethod::Signal;
                done.types = {"int", "QString"};
                done.names = {"call", "status"};
                const QList<Arg> outs = args(m.out);
                for (qsizetype i = 1; i < outs.size(); ++i) {
                    done.types.append(facadeType(outs.at(i).signature));
                    done.names.append(lowerCamel(outs.at(i).name).toLatin1());
                }
                expected.append(done);
            }
            const QMetaObject *meta = facade->metaObject();
            QSet<QByteArray> seen;
            for (int i = meta->methodOffset(); i < meta->methodCount(); ++i) {
                const QMetaMethod method = meta->method(i);
                if (method.access() != QMetaMethod::Public || method.methodType() == QMetaMethod::Slot)
                    continue;
                const QByteArray name = method.name();
                if (name.startsWith("mock"))
                    continue;   // the tests' hooks, no-ops on D-Bus
                if (KitOnly.contains(name)) {
                    QCOMPARE(method.typeName() + QByteArray(" ") + name + '(' + signatureOf(method.parameterTypes(), method.parameterNames()).toLatin1() + ')',
                             KitOnly.value(name));
                    continue;
                }
                const auto e = std::find_if(expected.cbegin(), expected.cend(), [&](const Expected &x) { return x.name == name; });
                QVERIFY2(e != expected.cend(), qPrintable(b.second + QLatin1Char('.') + QString::fromLatin1(name) + QStringLiteral(" is not in the member table")));
                QVERIFY2(method.methodType() == e->type, qPrintable(b.second + QLatin1Char('.') + QString::fromLatin1(name) + QStringLiteral(": wrong kind")));
                QCOMPARE(signatureOf(method.parameterTypes(), method.parameterNames()), signatureOf(e->types, e->names));
                if (e->type == QMetaMethod::Method)
                    QCOMPARE(QByteArray(method.typeName()), QByteArray("int"));
                seen.insert(name);
            }
            for (const Expected &e : expected)
                QVERIFY2(seen.contains(e.name), qPrintable(b.second + QStringLiteral(" has no ") + QString::fromLatin1(e.name)));
        }
    }
};

QTEST_GUILESS_MAIN(PlatformContract)

#include "tst_platform_contract.moc"
