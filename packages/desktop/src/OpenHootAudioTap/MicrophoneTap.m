#import "OpenHootAudioTap.h"

BOOL OpenHootInstallMicrophoneTap(AVAudioInputNode *input, AVAudioFormat *format, AVAudioFrameCount bufferSize,
                                  AVAudioNodeTapBlock block, NSError **error) {
    @try {
        [input installTapOnBus:0 bufferSize:bufferSize format:format block:block];
        return YES;
    } @catch (NSException *exception) {
        // Device negotiation can invalidate the format between the Swift read and
        // installTap. Keep the exception inside Objective-C; the caller rebuilds.
        if (error != NULL) {
            *error = [NSError
                errorWithDomain:@"OpenHootAudioTap"
                           code:1
                       userInfo:@{NSLocalizedDescriptionKey : @"The microphone audio tap could not be installed."}];
        }
        return NO;
    }
}
