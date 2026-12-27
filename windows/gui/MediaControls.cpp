#include "MediaControls.h"

#include <QDebug>
#include <QElapsedTimer>
#include <QMetaObject>
#include <QWindow>
#include <cmath>
#include <mutex>
#include <optional>
#include <windows.h>
#include <roapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>

namespace {
using namespace winrt::Windows::Media;
using winrt::Windows::Foundation::TimeSpan;

struct Apartment {
    Apartment() { winrt::check_hresult(RoInitialize(RO_INIT_SINGLETHREADED)); }
    ~Apartment() { RoUninitialize(); }
};

// WinRT ruft die Handler auch außerhalb des Qt-Threads auf. Der Mutex
// schützt die Übergabe an Qt während der Abmeldung der Mediensteuerung.
struct Events {
    std::mutex lock;
    MediaControls *receiver = nullptr;

    template<typename Callback>
    void deliver(Callback callback) {
        std::lock_guard guard(lock);
        if (receiver) {
            QMetaObject::invokeMethod(receiver, [owner = receiver, callback] { callback(*owner); },
                                      Qt::QueuedConnection);
        }
    }
};

const char *mediaCommand(SystemMediaTransportControlsButton button) {
    switch (button) {
    case SystemMediaTransportControlsButton::Play: return "resume";
    case SystemMediaTransportControlsButton::Pause: return "pause";
    case SystemMediaTransportControlsButton::Stop: return "stop";
    case SystemMediaTransportControlsButton::Next: return "next";
    case SystemMediaTransportControlsButton::Previous: return "previous";
    default: return nullptr;
    }
}

bool hasTrack(const MediaControls &owner) {
    return owner.module.contains("revision");
}

double seconds(const QVariantMap &state, const char *key) {
    const double value = state.value(key).toDouble();
    // Der WinRT-Zeittyp zählt 100-ns-Schritte mit vorzeichenbehafteten 64 Bit.
    return std::isfinite(value) ? qBound(0., value, 9.0e11) : 0.;
}

TimeSpan timeSpan(double seconds) {
    return std::chrono::duration_cast<TimeSpan>(std::chrono::duration<double>(seconds));
}
}

struct MediaControls::WindowsState {
    Apartment apartment;
    SystemMediaTransportControls controls{nullptr};
    std::shared_ptr<Events> events = std::make_shared<Events>();
    SystemMediaTransportControls::ButtonPressed_revoker pressed;
    SystemMediaTransportControls::PlaybackPositionChangeRequested_revoker seek;
    std::optional<MediaPlaybackStatus> status;
    QString revision;
    QString title;
    SystemMediaTransportControlsTimelineProperties timeline;
    QElapsedTimer timelineClock;
    double duration = 0;
    double position = 0;

    WindowsState(QWindow &window, MediaControls &owner) {
        auto factory = winrt::get_activation_factory<SystemMediaTransportControls, ISystemMediaTransportControlsInterop>();
        winrt::check_hresult(factory->GetForWindow(reinterpret_cast<HWND>(window.winId()),
            winrt::guid_of<winrt::Windows::Media::ISystemMediaTransportControls>(), winrt::put_abi(controls)));
        controls.IsEnabled(false);
        events->receiver = &owner;
        pressed = controls.ButtonPressed(winrt::auto_revoke, [eventQueue = events](const auto &, const auto &args) {
            if (const auto name = mediaCommand(args.Button())) {
                eventQueue->deliver([name](MediaControls &receiver) {
                    if (hasTrack(receiver)) receiver.command(QString::fromLatin1(name), {});
                });
            }
        });
        seek = controls.PlaybackPositionChangeRequested(winrt::auto_revoke, [eventQueue = events](const auto &, const auto &args) {
            const double requested = std::chrono::duration<double>(args.RequestedPlaybackPosition()).count();
            eventQueue->deliver([requested](MediaControls &receiver) {
                const double duration = seconds(receiver.state, "duration");
                if (hasTrack(receiver) && duration > 0) {
                    const double target = qBound(0., requested, duration);
                    receiver.command("seekTime", {{"value", target}, {"revision", receiver.module.value("revision")}});
                }
            });
        });
    }

    ~WindowsState() {
        {
            std::lock_guard guard(events->lock);
            events->receiver = nullptr;
        }
        seek.revoke();
        pressed.revoke();
        try {
            controls.IsEnabled(false);
        } catch (const winrt::hresult_error &) {
            // Die Shell kann bereits beendet sein, wenn Qt das Fenster schließt.
        }
    }

    void publish(const MediaControls &owner, bool updateTimeline) {
        const bool available = hasTrack(owner);
        const auto nextRevision = owner.module.value("revision").toString();
        const auto nextTitle = owner.module.value("title").toString();
        const bool trackChanged = revision != nextRevision || title != nextTitle;
        if (trackChanged) {
            auto metadata = controls.DisplayUpdater();
            metadata.ClearAll();
            if (available) {
                metadata.Type(MediaPlaybackType::Music);
                metadata.MusicProperties().Title(winrt::hstring{nextTitle.toStdWString()});
            }
            metadata.Update();
            controls.IsPlayEnabled(available);
            controls.IsPauseEnabled(available);
            controls.IsStopEnabled(available);
            controls.IsNextEnabled(available);
            controls.IsPreviousEnabled(available);
            controls.IsEnabled(available);
            revision = nextRevision;
            title = nextTitle;
            timelineClock.invalidate();
        }
        const auto nextStatus = !available ? MediaPlaybackStatus::Closed
            : !owner.state.value("playing").toBool() ? MediaPlaybackStatus::Stopped
            : owner.state.value("paused").toBool() ? MediaPlaybackStatus::Paused
                                                   : MediaPlaybackStatus::Playing;
        const bool statusChanged = status != nextStatus;
        if (statusChanged) {
            controls.PlaybackStatus(nextStatus);
            status = nextStatus;
        }
        if (!available || !updateTimeline) return;

        const auto nextDuration = seconds(owner.state, "duration");
        const auto nextPosition = qMin(nextDuration, seconds(owner.state, "elapsed"));
        const bool running = nextStatus == MediaPlaybackStatus::Playing;
        const auto sinceUpdate = timelineClock.isValid() ? timelineClock.elapsed() : 0;
        const double expected = position + (running ? sinceUpdate / 1000. : 0.);
        if (!timelineClock.isValid() || statusChanged || nextDuration != duration || sinceUpdate >= 5000
            || std::abs(nextPosition - expected) > (running ? 0.25 : 0.0001)) {
            timeline.StartTime(TimeSpan{});
            timeline.MinSeekTime(TimeSpan{});
            timeline.MaxSeekTime(timeSpan(nextDuration));
            timeline.EndTime(timeSpan(nextDuration));
            timeline.Position(timeSpan(nextPosition));
            controls.UpdateTimelineProperties(timeline);
            duration = nextDuration;
            position = nextPosition;
            timelineClock.start();
        }
    }
};

MediaControls::MediaControls(std::function<void(QString,QVariantMap)> action, QObject *parent)
    : QObject(parent), command(std::move(action)) {}
MediaControls::~MediaControls() = default;

void MediaControls::attachWindow(QWindow &window) {
    try {
        windowsState = std::make_unique<WindowsState>(window, *this);
        windowsState->publish(*this, true);
    } catch (const winrt::hresult_error &error) {
        qWarning() << "Windows-Mediensteuerung konnte nicht gestartet werden:" << QString::fromStdWString(error.message().c_str());
        windowsState.reset();
    }
}

void MediaControls::update(const QString &event, const QVariantMap &values) {
    if (event == "disconnected") {
        windowsState.reset();
        return;
    }
    if (event == "state") state = values;
    else if (event == "module") module = values;
    else if (event == "preferences") preferences = values;
    else if (event == "ready") preferences = values.value("preferences").toMap();
    if (!windowsState || (event != "state" && event != "module")) return;
    try {
        windowsState->publish(*this, event == "state");
    } catch (const winrt::hresult_error &error) {
        qWarning() << "Windows-Mediensteuerung konnte nicht aktualisiert werden:" << QString::fromStdWString(error.message().c_str());
        windowsState.reset();
    }
}
