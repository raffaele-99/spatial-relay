#import "AudioCaptureBridge.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/semaphore.h>
#include <vector>

namespace {

// Storage is a hard memory limit, not a playback queue target. After a stall
// the consumer can skip expired descriptors without copying their samples.
constexpr UInt32 kFrames = 65536;
constexpr UInt32 kBlocks = 2048;
static_assert((kFrames & (kFrames - 1)) == 0 && (kBlocks & (kBlocks - 1)) == 0);
static_assert(std::atomic<UInt64>::is_always_lock_free &&
              std::atomic<UInt32>::is_always_lock_free &&
              std::atomic<bool>::is_always_lock_free);
NSString *const kCaptureErrorDomain = @"com.lucafuda.AbletonSpatial.AudioCapture";

struct CaptureStorage {
    std::vector<float> samples = std::vector<float>(kFrames * 2);
    std::vector<SRCaptureBlock> blocks = std::vector<SRCaptureBlock>(kBlocks);
    alignas(64) std::atomic<UInt64> readBlock{0}, readFrame{0};
    alignas(64) std::atomic<UInt64> writeBlock{0}, capturedFrames{0};
    std::atomic<UInt64> droppedFrames{0}, formatMismatches{0}, callbacks{0};
    std::atomic<UInt32> peakBits{0};
    std::atomic<bool> wakePending{false};
    semaphore_t signal = SEMAPHORE_NULL;
    bool nonInterleaved = false;
    UInt32 bytesPerFrame = 0;

    CaptureStorage() {
        if (semaphore_create(mach_task_self(), &signal, SYNC_POLICY_FIFO, 0) != KERN_SUCCESS) {
            signal = SEMAPHORE_NULL;
        }
    }

    ~CaptureStorage() {
        if (signal != SEMAPHORE_NULL) semaphore_destroy(mach_task_self(), signal);
    }

    void reset() noexcept {
        readBlock = 0;
        writeBlock = 0;
        readFrame = 0;
        capturedFrames = 0;
        droppedFrames = 0;
        formatMismatches = 0;
        callbacks = 0;
        peakBits = 0;
    }

    // No dispatch, allocation, or waiting in the HAL callback. All events
    // before the consumer clears wakePending share a single semaphore credit.
    void wake() noexcept {
        if (!wakePending.exchange(true, std::memory_order_acq_rel) && signal != SEMAPHORE_NULL) {
            semaphore_signal(signal);
        }
    }

    void wait() noexcept {
        if (semaphore_timedwait(signal, {0, 100000000}) == KERN_SUCCESS) {
            wakePending.exchange(false, std::memory_order_acq_rel);
        }
    }

    UInt32 available() const noexcept {
        const auto read = readFrame.load(std::memory_order_acquire);
        const auto write = capturedFrames.load(std::memory_order_acquire);
        return write > read ? static_cast<UInt32>(std::min<UInt64>(write - read, kFrames)) : 0;
    }

    float takePeak() noexcept {
        const UInt32 bits = peakBits.exchange(0, std::memory_order_relaxed);
        float value = 0;
        std::memcpy(&value, &bits, sizeof(value));
        return value;
    }

    // A null right pointer denotes interleaved stereo. The single producer
    // publishes the descriptor only after both channels have been copied.
    void write(const float *left, const float *right, UInt32 frames,
               const AudioTimeStamp *time, UInt64 callbackHostTime) noexcept {
        if (!frames) return;
        const UInt64 slot = writeBlock.load(std::memory_order_relaxed);
        const UInt64 write = capturedFrames.load(std::memory_order_relaxed);
        if (slot - readBlock.load(std::memory_order_acquire) >= kBlocks ||
            write - readFrame.load(std::memory_order_acquire) + frames > kFrames) {
            droppedFrames.fetch_add(frames, std::memory_order_relaxed);
            wake();
            return;
        }
        float peak = 0;
        const UInt32 offset = static_cast<UInt32>(write) & (kFrames - 1);
        if (right) {
            for (UInt32 i = 0; i < frames; ++i) {
                const UInt32 dst = ((offset + i) & (kFrames - 1)) * 2;
                samples[dst] = left[i];
                samples[dst + 1] = right[i];
                peak = std::max(peak, std::max(std::fabs(left[i]), std::fabs(right[i])));
            }
        } else {
            const UInt32 first = std::min(frames, kFrames - offset);
            std::memcpy(samples.data() + offset * 2, left, first * 2 * sizeof(float));
            if (first < frames) {
                std::memcpy(samples.data(), left + first * 2, (frames - first) * 2 * sizeof(float));
            }
            for (UInt32 i = 0; i < frames * 2; ++i) peak = std::max(peak, std::fabs(left[i]));
        }
        peak = std::min(peak, 1.0f);
        UInt32 bits = 0;
        static_assert(sizeof(peak) == sizeof(bits));
        std::memcpy(&bits, &peak, sizeof(bits));
        peakBits.store(bits, std::memory_order_relaxed);
        blocks[slot & (kBlocks - 1)] = {time ? *time : AudioTimeStamp{}, callbackHostTime, frames};
        capturedFrames.store(write + frames, std::memory_order_release);
        writeBlock.store(slot + 1, std::memory_order_release);
        wake();
    }

    SRCaptureBlock head() const noexcept {
        const UInt64 slot = readBlock.load(std::memory_order_relaxed);
        if (slot == writeBlock.load(std::memory_order_acquire)) return {};
        return blocks[slot & (kBlocks - 1)];
    }

    bool consume(void *destination, size_t byteCount) noexcept {
        const UInt32 frames = head().frameCount;
        if (!frames) return false;
        const UInt64 read = readFrame.load(std::memory_order_relaxed);
        if (destination) {
            if (byteCount != frames * 2 * sizeof(float)) return false;
            const UInt32 offset = static_cast<UInt32>(read) & (kFrames - 1);
            const UInt32 first = std::min(frames, kFrames - offset);
            std::memcpy(destination, samples.data() + offset * 2, first * 2 * sizeof(float));
            if (first < frames) {
                std::memcpy(static_cast<char *>(destination) + first * 2 * sizeof(float),
                            samples.data(), (frames - first) * 2 * sizeof(float));
            }
        }
        readFrame.store(read + frames, std::memory_order_release);
        readBlock.store(readBlock.load(std::memory_order_relaxed) + 1, std::memory_order_release);
        return true;
    }
};

CaptureStorage *storage(SRAudioCaptureBridge *bridge) noexcept {
    return static_cast<CaptureStorage *>(bridge->_captureStorage);
}

bool isFloatAligned(const void *pointer) noexcept {
    return pointer != nullptr &&
        (reinterpret_cast<std::uintptr_t>(pointer) % alignof(float)) == 0;
}

OSStatus captureIOProc(AudioObjectID,
                       const AudioTimeStamp *,
                       const AudioBufferList *inputData,
                       const AudioTimeStamp *inputTime,
                       AudioBufferList *,
                       const AudioTimeStamp *,
                       void *clientData) noexcept {
    auto *state = static_cast<CaptureStorage *>(clientData);
    if (state == nullptr) {
        return noErr;
    }
    const UInt64 callbackHostTime = mach_absolute_time();
    state->callbacks.fetch_add(1, std::memory_order_relaxed);

    if (inputData == nullptr || inputData->mNumberBuffers == 0) return noErr;

    if (state->nonInterleaved) {
        if (inputData->mNumberBuffers != 2) {
            state->formatMismatches.fetch_add(1, std::memory_order_relaxed);
            return noErr;
        }

        const AudioBuffer &leftBuffer = inputData->mBuffers[0];
        const AudioBuffer &rightBuffer = inputData->mBuffers[1];
        if (leftBuffer.mDataByteSize == 0 && rightBuffer.mDataByteSize == 0) return noErr;
        if (leftBuffer.mNumberChannels != 1 ||
            rightBuffer.mNumberChannels != 1 ||
            !isFloatAligned(leftBuffer.mData) ||
            !isFloatAligned(rightBuffer.mData) ||
            leftBuffer.mDataByteSize != rightBuffer.mDataByteSize ||
            leftBuffer.mDataByteSize % sizeof(float) != 0) {
            state->formatMismatches.fetch_add(1, std::memory_order_relaxed);
            return noErr;
        }

        const UInt32 byteCount = leftBuffer.mDataByteSize;
        const UInt32 frameCount = byteCount / sizeof(float);
        state->write(static_cast<const float *>(leftBuffer.mData),
                     static_cast<const float *>(rightBuffer.mData),
                     frameCount, inputTime, callbackHostTime);
    } else {
        if (inputData->mNumberBuffers != 1) {
            state->formatMismatches.fetch_add(1, std::memory_order_relaxed);
            return noErr;
        }
        const AudioBuffer &buffer = inputData->mBuffers[0];
        if (buffer.mDataByteSize == 0) return noErr;
        if (buffer.mNumberChannels != 2 ||
            !isFloatAligned(buffer.mData) ||
            state->bytesPerFrame == 0 ||
            buffer.mDataByteSize % state->bytesPerFrame != 0) {
            state->formatMismatches.fetch_add(1, std::memory_order_relaxed);
            return noErr;
        }

        const UInt32 frameCount = buffer.mDataByteSize / state->bytesPerFrame;
        state->write(static_cast<const float *>(buffer.mData), nullptr, frameCount, inputTime, callbackHostTime);
    }

    return noErr;
}

NSError *captureError(NSString *operation, OSStatus status) {
    NSString *message = [NSString stringWithFormat:@"%@ failed with Core Audio status %d.",
                         operation,
                         static_cast<int>(status)];
    return [NSError errorWithDomain:kCaptureErrorDomain
                               code:status
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

} // namespace

@implementation SRAudioCaptureBridge

- (instancetype)init {
    self = [super init];
    if (self) {
        _captureStorage = new CaptureStorage();
        _deviceID = kAudioObjectUnknown;
        _ioProcID = nullptr;
        _ioProcMayBeRunning = NO;
    }
    return self;
}

- (void)dealloc {
    const BOOL stopped = [self stopWithError:nil];
    // A failed IOProc destruction is extremely rare, but freeing callback memory
    // would be unsafe. Leak the bounded storage until process exit instead.
    if (stopped) delete storage(self);
    _captureStorage = nullptr;
}

- (BOOL)isCapturing {
    return _ioProcID != nullptr;
}

- (UInt32)availableFrameCount {
    auto *state = storage(self);
    return state == nullptr ? 0 : state->available();
}

- (UInt64)droppedFrameCount {
    auto *state = storage(self);
    return state == nullptr ? 0 : state->droppedFrames.load(std::memory_order_relaxed);
}

- (UInt64)formatMismatchCount {
    auto *state = storage(self);
    return state == nullptr ? 0 : state->formatMismatches.load(std::memory_order_relaxed);
}

- (UInt64)callbackCount {
    auto *state = storage(self);
    return state == nullptr ? 0 : state->callbacks.load(std::memory_order_relaxed);
}

- (UInt64)capturedFrameCount {
    auto *state = storage(self);
    return state == nullptr ? 0 : state->capturedFrames.load(std::memory_order_relaxed);
}

- (float)peakLevel {
    auto *state = storage(self);
    return state == nullptr ? 0.0f : state->takePeak();
}

- (BOOL)startCapturingDevice:(AudioObjectID)deviceID
                      format:(AudioStreamBasicDescription)format
                       error:(NSError * _Nullable __autoreleasing *)error {
    if (error != nullptr) *error = nil;

    NSError *stopError = nil;
    if (![self stopWithError:&stopError]) {
        if (error != nullptr) *error = stopError;
        return NO;
    }

    const AudioFormatFlags allowedFlags = kAudioFormatFlagIsFloat |
        kAudioFormatFlagIsPacked |
        kAudioFormatFlagIsNonInterleaved |
        kAudioFormatFlagIsNonMixable;
    const bool hasOnlySupportedFlags = (format.mFormatFlags & ~allowedFlags) == 0;
    const bool isFloatPCM = format.mFormatID == kAudioFormatLinearPCM &&
        hasOnlySupportedFlags &&
        (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0 &&
        (format.mFormatFlags & kAudioFormatFlagIsPacked) != 0 &&
        (format.mFormatFlags & kAudioFormatFlagIsBigEndian) == 0;
    const bool nonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    const UInt32 expectedBytesPerFrame = nonInterleaved ? sizeof(float) : sizeof(float) * 2;
    const bool isStereoFloat32 = isFloatPCM &&
        format.mChannelsPerFrame == 2 &&
        format.mBitsPerChannel == 32 &&
        std::isfinite(format.mSampleRate) &&
        format.mSampleRate > 0 &&
        format.mFramesPerPacket == 1 &&
        format.mBytesPerFrame == expectedBytesPerFrame &&
        format.mBytesPerPacket == expectedBytesPerFrame &&
        format.mReserved == 0;
    if (!isStereoFloat32) {
        if (error != nullptr) {
            NSString *description = [NSString stringWithFormat:
                @"Expected packed native-endian stereo Float32 PCM; received format '%c%c%c%c', flags 0x%08x, %u channels, %u bits, %u bytes/frame, %u frames/packet at %.3f Hz.",
                static_cast<char>((format.mFormatID >> 24) & 0xff),
                static_cast<char>((format.mFormatID >> 16) & 0xff),
                static_cast<char>((format.mFormatID >> 8) & 0xff),
                static_cast<char>(format.mFormatID & 0xff),
                format.mFormatFlags,
                format.mChannelsPerFrame,
                format.mBitsPerChannel,
                format.mBytesPerFrame,
                format.mFramesPerPacket,
                format.mSampleRate];
            *error = [NSError errorWithDomain:kCaptureErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: description}];
        }
        return NO;
    }

    auto *state = storage(self);
    if (state->signal == SEMAPHORE_NULL) {
        if (error) *error = captureError(@"Creating the playback wake signal", kAudioHardwareUnspecifiedError);
        return NO;
    }
    state->reset();
    state->nonInterleaved = nonInterleaved;
    state->bytesPerFrame = expectedBytesPerFrame;

    AudioDeviceIOProcID ioProcID = nullptr;
    OSStatus status = AudioDeviceCreateIOProcID(deviceID,
                                                captureIOProc,
                                                state,
                                                &ioProcID);
    if (status != noErr) {
        if (error != nullptr) *error = captureError(@"Creating the tap callback", status);
        return NO;
    }

    _deviceID = deviceID;
    _ioProcID = ioProcID;
    // Set this before AudioDeviceStart. If start reports an error after doing
    // partial work, cleanup will still make a conservative stop attempt.
    _ioProcMayBeRunning = YES;

    status = AudioDeviceStart(deviceID, ioProcID);
    if (status != noErr) {
        NSError *cleanupError = nil;
        [self stopWithError:&cleanupError];
        if (error != nullptr) {
            NSError *startError = captureError(@"Starting the tap callback", status);
            if (cleanupError != nil) {
                NSString *message = [NSString stringWithFormat:@"%@ Cleanup also failed: %@",
                                     startError.localizedDescription,
                                     cleanupError.localizedDescription];
                *error = [NSError errorWithDomain:kCaptureErrorDomain
                                             code:status
                                         userInfo:@{NSLocalizedDescriptionKey: message}];
            } else {
                *error = startError;
            }
        }
        return NO;
    }

    return YES;
}

- (BOOL)stopWithError:(NSError * _Nullable __autoreleasing *)error {
    if (error != nullptr) *error = nil;
    if (_ioProcID == nullptr && _deviceID == kAudioObjectUnknown) {
        _ioProcMayBeRunning = NO;
        return YES;
    }
    if (_ioProcID == nullptr || _deviceID == kAudioObjectUnknown) {
        if (error != nullptr) {
            *error = [NSError errorWithDomain:kCaptureErrorDomain
                                         code:-2
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"The tap callback has inconsistent Core Audio ownership state."
            }];
        }
        return NO;
    }

    OSStatus stopStatus = noErr;
    if (_ioProcMayBeRunning) {
        stopStatus = AudioDeviceStop(_deviceID, _ioProcID);
        if (stopStatus == noErr || stopStatus == kAudioHardwareNotRunningError) {
            _ioProcMayBeRunning = NO;
        }
    }

    // Always attempt destruction. It is the authoritative ownership boundary:
    // once this succeeds, HAL can no longer call the clientData pointer even if
    // AudioDeviceStop returned an error.
    const OSStatus destroyStatus = AudioDeviceDestroyIOProcID(_deviceID, _ioProcID);
    if (destroyStatus == noErr) {
        _ioProcID = nullptr;
        _deviceID = kAudioObjectUnknown;
        _ioProcMayBeRunning = NO;
        return YES;
    }

    if (error != nullptr) {
        NSError *destroyError = captureError(@"Destroying the tap callback", destroyStatus);
        if (stopStatus != noErr && stopStatus != kAudioHardwareNotRunningError) {
            NSError *stopError = captureError(@"Stopping the tap callback", stopStatus);
            NSString *message = [NSString stringWithFormat:@"%@ %@",
                                 stopError.localizedDescription,
                                 destroyError.localizedDescription];
            *error = [NSError errorWithDomain:kCaptureErrorDomain
                                         code:destroyStatus
                                     userInfo:@{NSLocalizedDescriptionKey: message}];
        } else {
            *error = destroyError;
        }
    }
    return NO;
}

- (SRCaptureBlock)nextBlock {
    return storage(self)->head();
}

- (BOOL)consumeBlockInto:(void *)destination byteCount:(NSUInteger)byteCount {
    return destination && storage(self)->consume(destination, byteCount);
}

- (void)discardBlock {
    storage(self)->consume(nullptr, 0);
}

- (void)waitForAudio {
    storage(self)->wait();
}

- (void)wakeConsumer {
    storage(self)->wake();
}

#if DEBUG
- (void)debugEnqueue:(NSData *)data time:(AudioTimeStamp)time {
    if (_ioProcMayBeRunning || !isFloatAligned(data.bytes) || data.length % (2 * sizeof(float))) return;
    storage(self)->write(static_cast<const float *>(data.bytes), nullptr,
                         static_cast<UInt32>(data.length / (2 * sizeof(float))), &time, mach_absolute_time());
}

- (void)debugEnqueueLeft:(NSData *)left right:(NSData *)right time:(AudioTimeStamp)time {
    if (_ioProcMayBeRunning || !isFloatAligned(left.bytes) || !isFloatAligned(right.bytes) ||
        left.length != right.length || left.length % sizeof(float)) return;
    storage(self)->write(static_cast<const float *>(left.bytes), static_cast<const float *>(right.bytes),
                         static_cast<UInt32>(left.length / sizeof(float)), &time, mach_absolute_time());
}
#endif

@end
