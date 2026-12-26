#pragma once

#include <memory>
#include <QStringList>

class QProcess;
class QString;
class QWindow;

namespace savage::windows {

class EngineJob final {
public:
    EngineJob();
    ~EngineJob();
    bool start(QProcess &process, const QString &executable, QString &error, const QStringList &arguments = {});

private:
    struct State;
    std::unique_ptr<State> state;
};

void signalStartupReady();
void setTitleBarTheme(QWindow &window, bool dark);
bool revealInExplorer(const QString &path);

} // namespace savage::windows
