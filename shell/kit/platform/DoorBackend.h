#pragma once

#include "Platform1Members.h"

#include <QObject>
#include <QString>
#include <QVariantList>

#include <memory>

// Transport behind one Platform1 interface's facade (Lifecycle, RomsManage, SavesManage): org.ruyaos.Platform1 over
// D-Bus (DBusDoorBackend, every member by the table of Platform1Members.h), or an in-memory mock that
// answers as the service does (MockLifecycleBackend, MockRomsManageBackend, MockSavesManageBackend). Answers arrive
// asynchronously, as signals.
class DoorBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    // Sends the method `member` with `args` in its in-arguments' order; the answer is replied(call, ...).
    virtual void call(int call, const ruya::platform1::Member &member, const QVariantList &args) = 0;

signals:
    // A method's answer: its status word as the service sent it (the XML's stable words; "failed" when the
    // call never reached the service) and its other out-arguments, one value per argument, as QML sees them.
    void replied(int call, const QString &member, const QString &status, const QVariantList &values);
    // A D-Bus signal of the interface: one value per argument.
    void signalled(const QString &member, const QVariantList &args);

protected:
    // Answers `call` of `member`: `values` are its out-arguments after status; a missing one (a refused
    // call) is its signature's empty value, and each record keeps only its table's keys.
    void reply(int call, const ruya::platform1::Member &member, const QString &status, QVariantList values = {})
    {
        using namespace ruya::platform1;
        const QList<Arg> outs = args(member.out).mid(1);
        values = shaped(member, outs, values);
        emit replied(call, QString::fromLatin1(member.name), status, values);
    }

    // Sends the D-Bus signal `member` with `values`, shaped as reply() shapes a method's.
    void notify(const ruya::platform1::Member &member, QVariantList values)
    {
        values = shaped(member, ruya::platform1::args(member.in), values);
        emit signalled(QString::fromLatin1(member.name), values);
    }

private:
    static QVariantList shaped(const ruya::platform1::Member &member, const QList<ruya::platform1::Arg> &argList,
                               const QVariantList &values)
    {
        using namespace ruya::platform1;
        QStringList names = recordNames(member);
        QVariantList out;
        for (qsizetype i = 0; i < argList.size(); ++i) {
            const QString &sig = argList.at(i).signature;
            QVariant v = i < values.size() ? values.at(i) : emptyValue(sig);
            const Record *rec = carriesRecords(sig) && !names.isEmpty() ? record(names.takeFirst()) : nullptr;
            if (rec && sig == QLatin1String("a{sv}")) {
                v = servedRecord(*rec, v.toMap());
            } else if (rec) {
                QVariantList list;
                for (const QVariant &item : v.toList())
                    list.append(servedRecord(*rec, item.toMap()));
                v = list;
            }
            out.append(v);
        }
        return out;
    }
};

// A facade's end of its backend: numbers the calls (an app tells its replies apart by the number each
// method returned) and hands every argument over as the contract carries it (contractValue).
class DoorCalls
{
public:
    DoorCalls(std::unique_ptr<DoorBackend> backend, const char *interface)
        : m_backend(std::move(backend))
        , m_interface(interface)
    {
    }

    DoorBackend *backend() const { return m_backend.get(); }

    int send(const char *name, const QVariantList &args)
    {
        const ruya::platform1::Member *m = ruya::platform1::member(m_interface, name);
        Q_ASSERT(m && m->kind == ruya::platform1::Kind::Method);
        QVariantList values;
        for (const QVariant &v : args)
            values.append(ruya::platform1::contractValue(v));
        const int call = ++m_calls;
        m_backend->call(call, *m, values);
        return call;
    }

private:
    std::unique_ptr<DoorBackend> m_backend;
    const char *m_interface;
    int m_calls = 0;
};
