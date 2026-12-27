#include "../Sources/CWASAPI/PendingAudio.h"

int main() {
    PendingAudio audio;
    float packet[16]{};
    unsigned calls = 0;
    const auto render = [&](float *out, uint32_t) {
        ++calls;
        for (unsigned i = 0; i < 10; ++i) out[i] = static_cast<float>(i + 1);
        return 5u;
    };
    if (!audio.prepare(8, 2) || audio.fill(packet, 8, 2, render) != 5 || packet[10] != 0) return 1;
    // Abgelehnter Schlussblock, kleineres Ersatzgerät, erneuter Wechsel.
    if (!audio.prepare(3, 2) || audio.request(3) != 3 || audio.fill(packet, 3, 2, render) != 3
        || packet[0] != 1 || packet[5] != 6 || audio.accepted(3)) return 2;
    if (!audio.prepare(16, 2) || audio.request(16) != 2 || audio.fill(packet, 2, 2, render) != 2
        || packet[0] != 7 || packet[3] != 10 || calls != 1 || !audio.accepted(2)) return 3;
}
