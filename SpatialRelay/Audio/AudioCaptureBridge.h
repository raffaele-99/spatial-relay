#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A descriptor and its PCM are published together, once per complete HAL block.
/// Both host times are in mach_absolute_time units.
typedef struct {
    AudioTimeStamp inputTime;
    UInt64 callbackHostTime;
    UInt32 frameCount;
} SRCaptureBlock;

@interface SRAudioCaptureBridge : NSObject {
@public
    void *_captureStorage;
@private
    AudioDeviceID _deviceID;
    AudioDeviceIOProcID _ioProcID;
    BOOL _ioProcMayBeRunning;
}

@property(nonatomic, readonly, getter=isCapturing) BOOL capturing;
@property(nonatomic, readonly) UInt32 availableFrameCount;
@property(nonatomic, readonly) UInt64 droppedFrameCount;
@property(nonatomic, readonly) UInt64 formatMismatchCount;
@property(nonatomic, readonly) UInt64 callbackCount;
@property(nonatomic, readonly) UInt64 capturedFrameCount;
@property(nonatomic, readonly) float peakLevel;

- (BOOL)startCapturingDevice:(AudioObjectID)deviceID
                      format:(AudioStreamBasicDescription)format
                       error:(NSError * _Nullable * _Nullable)error;
- (BOOL)stopWithError:(NSError * _Nullable * _Nullable)error;

/// Single consumer only. The head remains valid until consumed or discarded.
/// A frame count of zero means there is no published block.
@property(nonatomic, readonly) SRCaptureBlock nextBlock;
- (BOOL)consumeBlockInto:(void *)destination byteCount:(NSUInteger)byteCount;
- (void)discardBlock;

/// Coalesces producer signals. The timeout is a watchdog for a stopped device.
- (void)waitForAudio;
- (void)wakeConsumer;

#if DEBUG
- (void)debugEnqueue:(NSData *)data time:(AudioTimeStamp)time;
- (void)debugEnqueueLeft:(NSData *)left right:(NSData *)right time:(AudioTimeStamp)time;
#endif

@end

NS_ASSUME_NONNULL_END
