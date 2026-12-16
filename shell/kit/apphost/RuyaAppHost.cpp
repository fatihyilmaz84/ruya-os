#include "RuyaAppHost.h"

#include "KitUiReader.h"
#include "PadKeys.h"
#include "RuyaKit.h"
#include "UiInputSource.h"
#include "UiJson.h"
#include "UiThemeSource.h"

#include <QCoreApplication>
#include <QPointer>

namespace RuyaAppHost {

void install()
{
    // Once: a second call would make a second reader with its own watch, the first left alive and unused.
    static bool installed = false;
    if (installed)
        return;
    installed = true;
    // One reader for the process, ended with the application.
    install(new KitUiReader(QString::fromLatin1(RuyaKit::UiJson::Directory), KitUiReader::ownUser(),
                            QCoreApplication::instance()));
}

void install(KitUiReader *reader)
{
    // One hook per line: each provider is made per engine and follows the process's reader. A new hook (AppSfx)
    // is one more RuyaKit::set...Provider line here.
    const QPointer<KitUiReader> ui(reader);
    RuyaKit::setThemeProvider([ui](QQmlEngine *) -> ThemeSource * { return new UiThemeSource(ui); });
    RuyaKit::setInputProvider([ui](QQmlEngine *) -> InputSource * { return new UiInputSource(ui); });
    // The app's pad: one for the process, started now (keys are dropped until there is a focus window).
    auto *pad = new PadKeys(reader, nullptr, QCoreApplication::instance());
    pad->start();
}

}
