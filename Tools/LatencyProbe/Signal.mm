// A separate process lets the probe tap its own renderer independently of this source.
#include <CoreAudio/CoreAudio.h>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <unistd.h>

namespace {
std::atomic<bool> active{false};
static_assert(std::atomic<bool>::is_always_lock_free);
UInt32 position = 0;

// Independent signs for the two channels. The level never exceeds -90 dBFS.
float pulse(UInt32 index) {
    index = index * 747796405u + 2891336453u;
    UInt32 value = ((index >> ((index >> 28) + 4)) ^ index) * 277803737u;
    return (value & 0x80000000) ? 0x1p-15f : -0x1p-15f;
}

OSStatus generate(AudioDeviceID, const AudioTimeStamp *, const AudioBufferList *,
                  const AudioTimeStamp *, AudioBufferList *output, const AudioTimeStamp *, void *) {
    if (!output || !output->mNumberBuffers) return noErr;
    const bool playing = active.load(std::memory_order_relaxed);
    UInt32 channel = 0, frames = 0;
    for (UInt32 i = 0; i < output->mNumberBuffers; ++i) {
        const auto &buffer = output->mBuffers[i];
        if (!buffer.mData || !buffer.mNumberChannels) continue;
        frames = buffer.mDataByteSize / (sizeof(float) * buffer.mNumberChannels);
        auto samples = static_cast<float *>(buffer.mData);
        for (UInt32 f = 0; f < frames; ++f) {
            for (UInt32 c = 0; c < buffer.mNumberChannels; ++c) {
                *samples++ = playing && channel + c < 2 ? pulse(2 * (position + f) + channel + c) : 0;
            }
        }
        channel += buffer.mNumberChannels;
    }
    if (playing) position += frames;
    return noErr;
}
}

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    const auto device = static_cast<AudioDeviceID>(strtoul(argv[1], nullptr, 10));
    AudioDeviceIOProcID proc = nullptr;
    if (AudioDeviceCreateIOProcID(device, generate, nullptr, &proc) ||
        AudioDeviceStart(device, proc)) return 2;
    puts("ready");
    fflush(stdout);
    // Closing the parent's pipe also stops the source if the test fails.
    char command;
    while (read(STDIN_FILENO, &command, 1) == 1 && command != 'q') {
        active.store(command == 'g', std::memory_order_relaxed);
    }
    AudioDeviceStop(device, proc);
    return AudioDeviceDestroyIOProcID(device, proc) == noErr ? 0 : 3;
}
