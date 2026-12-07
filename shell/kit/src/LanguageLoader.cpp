#include "LanguageLoader.h"

#include "ThemeSource.h"

#include <QCoreApplication>
#include <QLocale>
#include <QPointer>
#include <QQmlEngine>

namespace {
const QString kCatalogueDir = QStringLiteral(":/i18n");

// Swaps `translator` to `catalogue`_`language`: removed first, installed again only when it loaded.
bool install(QTranslator &translator, const QString &catalogue, const QString &language)
{
    QCoreApplication::removeTranslator(&translator);
    if (!translator.load(QStringLiteral("%1_%2").arg(catalogue, language), kCatalogueDir)) {
        qWarning("RuyaKit: no %s translation for '%s'", qPrintable(catalogue), qPrintable(language));
        return false;
    }
    QCoreApplication::installTranslator(&translator);
    return true;
}
}

LanguageLoader::LanguageLoader(const QString &hostCatalogue, QObject *parent)
    : QObject(parent)
    , m_hostCatalogue(hostCatalogue)
{
}

LanguageLoader::~LanguageLoader()
{
    QCoreApplication::removeTranslator(&m_host);
    QCoreApplication::removeTranslator(&m_kit);
}

bool LanguageLoader::apply(const QString &language, QQmlEngine *engine)
{
    m_language = language;
    QLocale::setDefault(QLocale(language));
    const bool host = install(m_host, m_hostCatalogue, language);
    const bool kit = install(m_kit, QStringLiteral("ruyakit"), language);
    if (engine)
        engine->retranslate();
    return host && kit;
}

void LanguageLoader::follow(QQmlEngine *engine)
{
    disconnect(m_following);
    auto *source = engine ? engine->singletonInstance<ThemeSource *>("RuyaKit", "ThemeSource") : nullptr;
    if (!source) {
        qWarning("RuyaKit: LanguageLoader::follow() found no ThemeSource (has the engine imported RuyaKit?)");
        return;
    }
    QPointer<QQmlEngine> target(engine);
    apply(source->language(), engine);
    m_following = connect(source, &ThemeSource::languageChanged, this, [this, source, target] {
        apply(source->language(), target.data());
    });
}
