#include "UpdateController.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QLocale>
#include <windows.h>

namespace {

QString text(const char *german, const char *english) {
    const auto language = qEnvironmentVariable("SAVAGE_DESKTOP_LANGUAGE");
    const bool useGerman = language.isEmpty() ? QLocale::system().language() == QLocale::German : language == "de";
    return QString::fromUtf8(useGerman ? german : english);
}

QString updateError(const QString &code) {
    if (code == "disabled")
        return text("Für diese Ausgabe ist kein Updatekanal eingerichtet.", "This build has no update channel configured.");
    if (code == "cancelled")
        return text("Aktualisierung abgebrochen.", "Update canceled.");
    if (code == "signature")
        return text("Die Update-Signatur konnte nicht bestätigt werden.", "The update signature could not be verified.");
    if (code == "offer_changed")
        return text("Das Angebot hat sich geändert. Suche erneut nach Updates.", "The offer has changed. Check for updates again.");
    if (code == "not_active" || code == "not_newer")
        return text("Das Angebot gilt nicht für die derzeit aktive Version.", "The offer does not apply to the currently active version.");
    if (code == "source")
        return text("Die Updatequelle ist nicht zugelassen.", "The update source is not allowed.");
    if (code == "self_test")
        return text("Die neue Version hat den Starttest nicht bestanden.", "The new version failed its startup check.");
    if (code == "installation_busy")
        return text("Die Installation wird gerade verwendet. Versuche es erneut.", "The installation is busy. Try again.");
    if (code.startsWith("network"))
        return text("Der Update-Dienst konnte das Angebot nicht übertragen.", "The update service could not transfer the offer.");
    if (code.startsWith("archive") || code.startsWith("package") || code.startsWith("manifest") ||
        code == "invalid_json" || code == "invalid_fields" || code == "bundle_version")
        return text("Die Updatebeschreibung oder das Paket ist ungültig.", "The update manifest or package is invalid.");
    return text("Windows konnte das Update nicht abschließen.", "Windows could not complete the update.");
}

QDir installationRoot(const QString &bundle) {
    return QFileInfo(QFileInfo(bundle).dir().absolutePath()).dir();
}

} // namespace

UpdateController::UpdateController(const QString &dataPath, QObject *parent, const QString &bundlePath)
    : QObject(parent), bundle(bundlePath.isEmpty() ? QCoreApplication::applicationDirPath() : bundlePath),
      settings(dataPath + "/updates.ini", QSettings::IniFormat) {
    message = tr("Installiert: %1").arg(QCoreApplication::applicationVersion());
    worker.setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *arguments) {
        arguments->flags |= CREATE_NO_WINDOW;
    });
    connect(&worker, &QProcess::readyReadStandardOutput, this, &UpdateController::consumeOutput);
    connect(&worker, &QProcess::readyReadStandardError, this, [this] { errorTail.read(worker); });
    connect(&worker, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            running = false;
            message = text("Windows konnte das Updateprogramm nicht starten.", "Windows could not start the update program.");
            emit changed();
        }
    });
    connect(&worker, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
        [this](int code, QProcess::ExitStatus status) {
            consumeOutput();
            if (status == QProcess::CrashExit || code != 0 || !receivedResult)
                errorTail.report(worker, "Update-Prozess:");
            running = false;
            if (!receivedResult)
                message = text("Die Aktualisierung konnte nicht abgeschlossen werden.", "The update could not be completed.");
            emit changed();
        });
    if (!qEnvironmentVariableIsSet("SAVAGE_UPDATE_SKIP_AUTOMATIC")) {
        daily.setInterval(60 * 60 * 1000);
        connect(&daily, &QTimer::timeout, this, &UpdateController::automaticCheck);
        daily.start();
        QTimer::singleShot(3000, this, &UpdateController::automaticCheck);
    }
}

UpdateController::~UpdateController() {
    if (worker.state() == QProcess::NotRunning) return;
    worker.write("cancel\n");
    worker.closeWriteChannel();
    if (!worker.waitForFinished(1500)) {
        worker.kill();
        worker.waitForFinished(1000);
    }
}

bool UpdateController::automaticallyChecks() const { return settings.value("automatic", true).toBool(); }

void UpdateController::setAutomaticallyChecks(bool enabled) {
    settings.setValue("automatic", enabled);
    emit changed();
}

bool UpdateController::canInstall() const {
    const auto root = installationRoot(bundle);
    const auto localAppData = qEnvironmentVariable("LOCALAPPDATA");
    if (activated || localAppData.isEmpty() ||
        root.absolutePath().compare(QDir(localAppData).absoluteFilePath("Programs/SavageModPlayer"),
            Qt::CaseInsensitive) != 0 ||
        QFileInfo(bundle).dir().dirName().compare("versions", Qt::CaseInsensitive) != 0 ||
        !QFileInfo(root.filePath("savage-update.exe")).isFile()) return false;
    QFile state(root.filePath("active.json"));
    if (!state.open(QIODevice::ReadOnly) || state.size() > 4096) return false;
    const auto current = QJsonDocument::fromJson(state.readAll()).object();
    const auto directoryVersion = QFileInfo(bundle).fileName();
    return current.value("active").toString() == directoryVersion &&
        !current.value("pending").toBool(true) && directoryVersion == QCoreApplication::applicationVersion();
}

void UpdateController::automaticCheck() {
    const auto now = QDateTime::currentSecsSinceEpoch();
    if (!running && canInstall() && automaticallyChecks() &&
        now - settings.value("lastCheck", 0).toLongLong() >= 24 * 60 * 60) start("check", true);
}

void UpdateController::check() {
    emit showDialog();
    if (!running && !activated) start("check", false);
}

void UpdateController::install() {
    if (!running && canInstall() && !offer.isEmpty()) start("install", false);
}

void UpdateController::cancel() {
    if (!running) return;
    message = text("Aktualisierung wird abgebrochen …", "Canceling update …");
    if (!offer.isEmpty()) {
        worker.write("cancel\n");
        worker.closeWriteChannel();
    } else {
        worker.kill();
        receivedResult = true;
        message = updateError("cancelled");
    }
    emit changed();
}

void UpdateController::start(const QString &action, bool isAutomatic) {
    if (!canInstall()) {
        message = text("Updates sind für die aktive Benutzerinstallation verfügbar.",
            "Updates are available for the active per-user installation.");
        emit changed();
        return;
    }
    automatic = isAutomatic;
    receivedResult = false;
    buffered.clear();
    errorTail.clear();
    fraction = 0;
    running = true;
    if (action == "check") {
        offer = {};
        settings.setValue("lastCheck", QDateTime::currentSecsSinceEpoch());
        message = tr("Signierte Updatebeschreibung wird geprüft …");
    } else {
        message = tr("Update wird geladen und geprüft. Die Wiedergabe läuft weiter …");
    }
    emit changed();
    const auto helper = installationRoot(bundle).filePath("savage-update.exe");
    worker.start(helper, {"--bundle", QDir::toNativeSeparators(bundle), "--action", action});
    if (action == "install") {
        worker.write(QJsonDocument(offer).toJson(QJsonDocument::Compact) + '\n');
    } else {
        worker.closeWriteChannel();
    }
}

void UpdateController::consumeOutput() {
    buffered += worker.readAllStandardOutput();
    if (buffered.size() > 1024 * 1024) { worker.kill(); return; }
    while (true) {
        const auto newline = buffered.indexOf('\n');
        if (newline < 0) break;
        const auto line = buffered.left(newline);
        buffered.remove(0, newline + 1);
        if (line.size() > 65536) { worker.kill(); return; }
        const auto value = QJsonDocument::fromJson(line).object();
        const auto event = value.value("event").toString();
        if (event == "progress") {
            fraction = qBound(0., value.value("value").toDouble(), 1.);
        } else if (event == "offer") {
            receivedResult = true;
            offer = value.value("offer").toObject();
            const auto bytes = offer.value("size").toInteger();
            message = offer.isEmpty() ? tr("Diese Version ist aktuell.") :
                text("Version %1 (%2 MiB) ist verfügbar.", "Version %1 (%2 MiB) is available.")
                    .arg(offeredVersion(), QLocale().toString(static_cast<double>(bytes) / (1024 * 1024), 'f', 1));
            if (automatic && !offer.isEmpty()) emit showDialog();
        } else if (event == "installed") {
            receivedResult = true;
            activated = true;
            fraction = 1;
            message = tr("Version %1 ist installiert. Sie wird beim nächsten Start verwendet. Die Wiedergabe kann weiterlaufen.")
                .arg(value.value("version").toString());
        } else if (event == "error") {
            receivedResult = true;
            message = updateError(value.value("code").toString());
        }
        emit changed();
    }
}
