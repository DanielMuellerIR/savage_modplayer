#include "WindowsGui.h"

#include <QCoreApplication>
#include <QDebug>
#include <QElapsedTimer>
#include <QProcess>
#include <cstdio>
#include <windows.h>

namespace {
constexpr auto roleVariable = "SAVAGE_ENGINE_JOB_TEST_ROLE";
constexpr auto timeout = 5000;

QProcessEnvironment environmentFor(const QString &role) {
    auto environment = QProcessEnvironment::systemEnvironment();
    environment.insert(roleVariable, role);
    return environment;
}

QByteArray readLine(QProcess &process) {
    QElapsedTimer clock;
    clock.start();
    while (!process.canReadLine()) {
        const auto remaining = timeout - clock.elapsed();
        if (remaining <= 0 || !process.waitForReadyRead(int(remaining))) return {};
    }
    return process.readLine().trimmed();
}

int runChild() {
    // Der Test muss den Prozess über seinen Elternprozess beenden können.
    return QCoreApplication::exec();
}

int runWorker(const QString &executable) {
    QProcess child;
    child.setProcessEnvironment(environmentFor("child"));
    child.start(executable, {});
    if (!child.waitForStarted(timeout)) {
        qCritical() << "Enkelprozess:" << child.errorString();
        return 2;
    }
    std::printf("%lld\n", static_cast<long long>(child.processId()));
    std::fflush(stdout);
    return QCoreApplication::exec();
}

int runOwner(const QString &executable) {
    savage::windows::EngineJob job;
    QProcess worker;
    worker.setProcessEnvironment(environmentFor("worker"));
    QString error;
    if (!job.start(worker, executable, error) || !worker.waitForStarted(timeout)) {
        qCritical() << "Job oder Worker:" << error << worker.errorString();
        return 2;
    }
    const auto child = readLine(worker);
    if (child.isEmpty()) {
        qCritical() << "Worker meldet keinen Enkelprozess:" << worker.readAllStandardError();
        return 2;
    }
    std::printf("%lld %s\n", static_cast<long long>(worker.processId()), child.constData());
    std::fflush(stdout);
    return QCoreApplication::exec();
}

int checkJob(const QString &executable) {
    QProcess owner;
    owner.setProcessEnvironment(environmentFor("owner"));
    owner.start(executable, {});
    if (!owner.waitForStarted(timeout)) {
        qCritical() << "Job-Owner:" << owner.errorString();
        return 1;
    }
    const auto identifiers = readLine(owner).split(' ');
    if (identifiers.size() != 2) {
        qCritical() << "Worker- und Enkel-PID fehlen:" << owner.readAllStandardError();
        return 1;
    }
    const auto worker = OpenProcess(SYNCHRONIZE | PROCESS_TERMINATE, FALSE, identifiers.at(0).toULong());
    const auto child = OpenProcess(SYNCHRONIZE | PROCESS_TERMINATE, FALSE, identifiers.at(1).toULong());
    owner.kill();
    const bool ownerTerminated = owner.waitForFinished(timeout);
    const HANDLE handles[] = {worker, child};
    const bool jobTerminated = worker && child && WaitForMultipleObjects(2, handles, TRUE, timeout) == WAIT_OBJECT_0;
    for (const auto process : handles) {
        if (!process) continue;
        if (!jobTerminated && WaitForSingleObject(process, 0) == WAIT_TIMEOUT)
            TerminateProcess(process, 1);
        CloseHandle(process);
    }
    if (!ownerTerminated || !jobTerminated) {
        qCritical() << "Harter Stopp des Owners hat die Prozessgruppe nicht beendet.";
        return 1;
    }
    return 0;
}
}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    const auto role = qEnvironmentVariable(roleVariable);
    const auto executable = QCoreApplication::applicationFilePath();
    if (role == "child") return runChild();
    if (role == "worker") return runWorker(executable);
    if (role == "owner") return runOwner(executable);
    return checkJob(executable);
}
