#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Installs one tap using the selected input format. On failure, discard the engine;
/// no Swift frame is unwound by an AVFAudio Objective-C exception.
BOOL OpenHootInstallMicrophoneTap(AVAudioInputNode *input, AVAudioFormat *format, AVAudioFrameCount bufferSize,
                                  AVAudioNodeTapBlock block, NSError *_Nullable *_Nullable error);

NS_ASSUME_NONNULL_END
