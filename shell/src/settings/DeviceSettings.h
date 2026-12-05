#pragma once

#include <QObject>
#include <QPointer>
#include <QQmlEngine>
#include <QSettings>
#include <QString>
#include <QStringList>
#include <QVariantMap>
#include <QTranslator>

#include <memory>
#include <optional>

// Per-device settings (not per profile): reduced motion, effects quality tier, the
// overscan-safe margin, the colour theme and the UI language (setting it installs the matching QTranslator and
// retranslates the QML engine, so the UI follows live). Persisted with QSettings (ruyaos/shell). With
// RUYA_SETTINGS_EPHEMERAL=1 values live in memory only (tests).
//
// Command-line overrides (--reduced-motion, --effects) are session-only: main.cpp passes
// them as RUYA_FORCE_REDUCED_MOTION / RUYA_FORCE_EFFECTS; they win over the stored value
// and are never written back.
class DeviceSettings : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(bool reducedMotion READ reducedMotion WRITE setReducedMotion NOTIFY reducedMotionChanged)
    // "high" | "balanced" | "performance"
    Q_PROPERTY(QString effectsQuality READ effectsQuality WRITE setEffectsQuality NOTIFY effectsQualityChanged)
    // Session-only: the console is running hot (T-200), so effectsQuality reads "performance"
    // whatever the owner chose, until this is cleared. Never stored; the owner's choice is kept
    // (storedEffectsQuality) and comes back by itself.
    Q_PROPERTY(bool thermalLimited READ thermalLimited WRITE setThermalLimited NOTIFY thermalLimitedChanged)
    Q_PROPERTY(QString storedEffectsQuality READ storedEffectsQuality NOTIFY effectsQualityChanged)
    // Safe-area margin as a fraction of the screen, 0.0 - 0.10.
    Q_PROPERTY(qreal overscan READ overscan WRITE setOverscan NOTIFY overscanChanged)
    // Colour theme (04 §3.1, T-209): one of availableThemes, default "dreamglass". Stored per device.
    // kit/qml/themes/Themes.qml (RuyaKit) defines the sets; tst_theme.qml checks that the two lists agree.
    Q_PROPERTY(QString theme READ theme WRITE setTheme NOTIFY themeChanged)
    Q_PROPERTY(QStringList availableThemes READ availableThemes CONSTANT)
    // UI language: "en" | "tr". Chosen in first-boot setup or Settings -> System.
    // Default: the stored value, else the system locale (persistent mode), else "en"; ephemeral = "en".
    Q_PROPERTY(QString language READ language WRITE setLanguage NOTIFY languageChanged)
    // The wallpaper (T-208): "" = the default look (the animated blobs), a bundled id ("dusk", ...)
    // or "user:<file>" for a copy in the Wallpapers library. Whether it exists is the library's
    // business; the shell resets it to "" when the picture cannot be loaded.
    Q_PROPERTY(QString wallpaper READ wallpaper WRITE setWallpaper NOTIFY wallpaperChanged)
    // How much the wallpaper is darkened, 0.0 - 0.6 (a picture that needs more for legible text is
    // darkened further, Wallpapers.requiredDim).
    Q_PROPERTY(qreal wallpaperDim READ wallpaperDim WRITE setWallpaperDim NOTIFY wallpaperDimChanged)
    // Power saving (T-202), minutes without input, 0 = never / off; stored per device. The defaults
    // are the timeline of 01 §2.2: screen saver 10, screen off 30, sleep 60, idle controllers 15.
    Q_PROPERTY(int saverMinutes READ saverMinutes WRITE setSaverMinutes NOTIFY saverMinutesChanged)
    Q_PROPERTY(int screenOffMinutes READ screenOffMinutes WRITE setScreenOffMinutes NOTIFY screenOffMinutesChanged)
    Q_PROPERTY(int sleepMinutes READ sleepMinutes WRITE setSleepMinutes NOTIFY sleepMinutesChanged)
    Q_PROPERTY(int padIdleMinutes READ padIdleMinutes WRITE setPadIdleMinutes NOTIFY padIdleMinutesChanged)
    // How often the Ruya Hub's Performance view asks for new numbers (T-451), ms, 500-5000 (the
    // panel offers 0.5, 1, 2 and 5 s); 1000 by default. Stored per device.
    Q_PROPERTY(int performanceIntervalMs READ performanceIntervalMs WRITE setPerformanceIntervalMs NOTIFY performanceIntervalMsChanged)
    // The performance overlay over a game (T-469), per profile (the one setting here that is): a map
    // { "<profile id>": true } of the profiles that switched it on; off is absent. Read
    // `performanceOverlayProfiles[Profiles.activeProfile] === true` in a binding.
    Q_PROPERTY(QVariantMap performanceOverlayProfiles READ performanceOverlayProfiles NOTIFY performanceOverlayChanged)
    // Opening the Ruya Hub over a game freezes it, closing it thaws it (T-457, 02 §1.6): Settings ->
    // System, "Pause games when Ruya Hub opens". On by default; stored per device.
    Q_PROPERTY(bool pauseGamesInHub READ pauseGamesInHub WRITE setPauseGamesInHub NOTIFY pauseGamesInHubChanged)
    // Sound (T-227): the sound theme ("dreamglass" or "user:<folder>", see SoundThemes; whether it is
    // usable is the checker's business, the bundled one plays instead) and the Ambient on/off switch
    // (Settings -> Audio; the level is the Ambient channel of the Audio service). Stored per device.
    Q_PROPERTY(QString soundTheme READ soundTheme WRITE setSoundTheme NOTIFY soundThemeChanged)
    Q_PROPERTY(bool ambientSound READ ambientSound WRITE setAmbientSound NOTIFY ambientSoundChanged)

public:
    // `persistent == false` keeps everything in memory.
    explicit DeviceSettings(bool persistent, QObject *parent = nullptr);
    // Persistent, in an explicit ini file instead of the system store (tests: a temporary file).
    explicit DeviceSettings(const QString &iniPath, QObject *parent = nullptr);
    ~DeviceSettings() override;

    static DeviceSettings *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    bool reducedMotion() const;
    QString effectsQuality() const;
    QString storedEffectsQuality() const { return m_forcedQuality.value_or(m_quality); }
    bool thermalLimited() const { return m_thermalLimited; }
    qreal overscan() const { return m_overscan; }
    QString language() const { return m_language; }
    QString wallpaper() const { return m_wallpaper; }
    qreal wallpaperDim() const { return m_wallpaperDim; }
    QString theme() const { return m_theme; }
    static QStringList availableThemes();
    int saverMinutes() const { return m_saverMinutes; }
    int screenOffMinutes() const { return m_screenOffMinutes; }
    int sleepMinutes() const { return m_sleepMinutes; }
    int padIdleMinutes() const { return m_padIdleMinutes; }
    int performanceIntervalMs() const { return m_performanceIntervalMs; }
    bool pauseGamesInHub() const { return m_pauseGamesInHub; }
    QVariantMap performanceOverlayProfiles() const { return m_overlayProfiles; }
    // A profile id of letters, digits, dots, dashes and underscores (at most 64); others are refused.
    static bool isValidProfileKey(const QString &id);
    Q_INVOKABLE bool performanceOverlay(const QString &profile) const;
    Q_INVOKABLE void setPerformanceOverlay(const QString &profile, bool on);
    QString soundTheme() const { return m_soundTheme; }
    bool ambientSound() const { return m_ambientSound; }

    // Invalid values are rejected (warning logged) and leave the old value.
    void setReducedMotion(bool value);
    void setEffectsQuality(const QString &value);
    void setThermalLimited(bool limited);
    void setOverscan(qreal value);
    void setLanguage(const QString &value);
    void setWallpaper(const QString &value);
    void setWallpaperDim(qreal value);
    void setTheme(const QString &value);
    void setSaverMinutes(int value);
    void setScreenOffMinutes(int value);
    void setSleepMinutes(int value);
    void setPadIdleMinutes(int value);
    void setPerformanceIntervalMs(int value);
    void setPauseGamesInHub(bool value);
    void setSoundTheme(const QString &value);
    void setAmbientSound(bool value);

    // Installs the translator for m_language and, when `retranslate`, refreshes the engine's bindings.
    void applyLanguage(bool retranslate);

    static bool isValidQuality(const QString &value);
    static bool isValidLanguage(const QString &value);
    // "", a lower-case id of letters, digits and dashes, or "user:" and a plain file name.
    Q_INVOKABLE static bool isValidWallpaper(const QString &value);
    static bool isValidTheme(const QString &value);
    // "dreamglass" (any lower-case id of letters, digits and dashes) or "user:" and a plain folder name.
    static bool isValidSoundTheme(const QString &value);
    // 0 (never) to a day.
    static bool isValidMinutes(int value);
    static constexpr int MinPerformanceIntervalMs = 500;
    static constexpr int MaxPerformanceIntervalMs = 5000;
    static bool isValidPerformanceInterval(int ms);

signals:
    void reducedMotionChanged();
    void effectsQualityChanged();
    void thermalLimitedChanged();
    void overscanChanged();
    void languageChanged();
    void wallpaperChanged();
    void wallpaperDimChanged();
    void themeChanged();
    void saverMinutesChanged();
    void screenOffMinutesChanged();
    void sleepMinutesChanged();
    void padIdleMinutesChanged();
    void performanceIntervalMsChanged();
    void pauseGamesInHubChanged();
    void performanceOverlayChanged();
    void soundThemeChanged();
    void ambientSoundChanged();

private:
    void init();   // reads the stored values (when there is a store) and the command-line overrides
    std::unique_ptr<QSettings> m_store; // null when ephemeral
    QPointer<QQmlEngine> m_engine;
    QTranslator m_translator;
    QTranslator m_kitTranslator;   // RuyaKit's catalogue (RuyaKit::loadTranslation)
    bool m_reducedMotion = false;
    QString m_quality = QStringLiteral("high");
    qreal m_overscan = 0.05;
    QString m_language = QStringLiteral("en");
    QString m_wallpaper;
    qreal m_wallpaperDim = 0.2;
    QString m_theme = QStringLiteral("dreamglass");
    int m_saverMinutes = 10;
    int m_screenOffMinutes = 30;
    int m_sleepMinutes = 60;
    int m_padIdleMinutes = 15;
    int m_performanceIntervalMs = 1000;
    bool m_pauseGamesInHub = true;
    QVariantMap m_overlayProfiles;
    QString m_soundTheme = QStringLiteral("dreamglass");
    bool m_ambientSound = true;
    std::optional<bool> m_forcedMotion;
    std::optional<QString> m_forcedQuality;
    bool m_thermalLimited = false;
};
