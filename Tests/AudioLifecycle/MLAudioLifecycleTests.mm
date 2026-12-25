// Loaded only into the isolated Simulator validation app by test-audio-lifecycle.sh.
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "MLClient.h"
#include "../../Dependencies/libmumble/include/mumble/Opus.hpp"
#include <atomic>
#include <algorithm>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <thread>
#include <unistd.h>
// Exercise the legacy interruption compatibility path even on the iOS 27 test host.
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface MLAudio (LifecycleTests)
- (void)capture:(AVAudioPCMBuffer *)buffer;
- (void)setLocalMuted:(BOOL)muted deafened:(BOOL)deafened;
- (BOOL)startEngineWithSettings:(MLAudioSettings)settings;
- (void)prepareEngineWithSettings:(MLAudioSettings)settings;
- (BOOL)isSessionTransitioning;
- (BOOL)isRecoveringEngine;
- (BOOL)isChangingEngine;
- (AVAudioEngine *)makeAudioEngine;
- (void)interrupted:(NSNotification *)notification;
- (void)recoverStoppedEngine;
- (void)engineStartupFailed:(NSError *)error;
- (void)routeChanged:(NSNotification *)notification;
- (void)receiveOpus:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence terminator:(BOOL)terminator;
- (void)playOpusFrame:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence terminator:(BOOL)terminator;
- (BOOL)configureVoiceProcessingForInput:(AVAudioInputNode *)input settings:(MLAudioSettings)settings error:(NSError **)error;
- (void)prepareEncoderWithSettings:(MLAudioSettings)settings;
- (void)startCaptureMonitor;
- (void)checkCaptureHealth;
- (void)sessionBecameInactive:(NSNotification *)notification;
- (void)sessionMayResume:(NSNotification *)notification;
- (AVAudioPCMBuffer *)sidetoneBufferWithCapacity:(AVAudioFrameCount)capacity;
- (void)recycleSidetoneBuffer:(AVAudioPCMBuffer *)buffer;
- (void)systemInputMuteChanged:(NSNotification *)notification;
- (void)updateCaptureMonitorCadence;
- (NSDictionary *)copyAudioEncoderDebugInfo;
- (void)setBandwidthLimit:(uint32_t)bandwidth;
- (void)setNetworkPacketLossPercent:(int)percent;
- (void)setUserVolume:(float)volume session:(NSUInteger)session connection:(MLConnection *)connection;
- (void)setUserPositionX:(float)x y:(float)y z:(float)z active:(BOOL)active session:(NSUInteger)session connection:(MLConnection *)connection;
- (void)handleMutedSpeechActivityEvent:(AVAudioVoiceProcessingSpeechActivityEvent)event;
@end

@interface MLServerModel (SpeakingTests)
- (void)reset;
- (void)setTalkState:(MLTalkState)state forSession:(NSUInteger)session;
- (void)receivedVoiceForSession:(NSUInteger)session talkState:(MLTalkState)state hasAudio:(BOOL)hasAudio terminator:(BOOL)terminator;
@end

@interface NSObject (PlaybackBufferTests)
- (AVAudioPCMBuffer *)bufferWithFormat:(AVAudioFormat *)format;
- (void)recycleBuffer:(AVAudioPCMBuffer *)buffer;
- (instancetype)initWithServerModel:(MLServerModel *)model;
- (MLTalkState)talkStateForUser:(MLUser *)user;
@end

static NSMutableArray<NSString *> *results;
static NSString *lifecycleStep;
static __weak MLAudio *diagnosticAudio;
void MLVoiceIngressTests(void (^record)(NSString *));
static std::atomic<NSUInteger> engineStarts,startupFailuresRemaining,engineResumes;
static BOOL legacy;
static BOOL TestAsynchronousSessionAPI(id object, SEL command) { return !legacy; }
static AVAudioApplicationRecordPermission permissionValue=AVAudioApplicationRecordPermissionGranted;
static void (^permissionCompletion)(BOOL);
static NSUInteger permissionRequests;
static void Check(BOOL condition, NSString *message) {
    if (!condition) @throw [NSException exceptionWithName:@"AudioLifecycleTestFailure" reason:message userInfo:nil];
}
static void Wait(BOOL (^condition)(void)) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
    while (!condition() && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    if(!condition()){
        NSString *detail=lifecycleStep ? [NSString stringWithFormat:@"%@; graph=%@ session=%@ retries=%@ builds=%lu remaining=%lu",lifecycleStep,[diagnosticAudio valueForKey:@"_enginePhase"],[diagnosticAudio valueForKey:@"_sessionOperation"],[diagnosticAudio valueForKey:@"_engineRetryCount"],(unsigned long)engineStarts.load(),(unsigned long)startupFailuresRemaining.load()] : @"session transition";
        Check(NO,[@"Timed out waiting for " stringByAppendingString:detail]);
    }
}
static BOOL Flag(MLAudio *audio,NSString *key){
    if([key isEqual:@"_sessionTransition"])return [audio isSessionTransitioning];
    if([key isEqual:@"_engineRecoveryInFlight"])return [audio isRecoveringEngine];
    return [[audio valueForKey:key]boolValue];
}

@interface MLTestPort : NSObject
@property(nonatomic,copy) AVAudioSessionPort portType;
@property(nonatomic,copy) NSArray *dataSources;
@property(nonatomic,strong) id preferredDataSource;
@end
@implementation MLTestPort
- (BOOL)setPreferredDataSource:(id)source error:(NSError **)error { self.preferredDataSource=source; return YES; }
@end
@interface MLTestRoute : NSObject
@property(nonatomic,copy) NSArray<MLTestPort *> *inputs;
@property(nonatomic,copy) NSArray<MLTestPort *> *outputs;
@end
@implementation MLTestRoute @end

@interface MLTestSession : NSObject
@property(atomic,copy) void (^activation)(BOOL,NSError *);
@property(atomic,copy) void (^deactivation)(BOOL,NSError *);
@property(atomic) NSUInteger activationCount, deactivationCount;
@property(atomic) BOOL failConfiguration;
@property(atomic,copy) NSString *category, *mode;
@property(atomic) AVAudioSessionCategoryOptions options;
@property(atomic) BOOL avoidsAlertInterruptions;
@property(atomic) NSTimeInterval preferredIOBufferDuration;
@property(atomic) BOOL echoCancelledInputAvailable, prefersEchoCancelledInput, echoCancelledInputEnabled;
@property(atomic,strong) MLTestRoute *currentRoute;
@property(atomic,copy) NSArray<MLTestPort *> *availableInputs;
@property(atomic,strong) MLTestPort *preferredInput;
@end
@implementation MLTestSession
- (BOOL)setPreferredInput:(id)inPort error:(NSError **)error { self.preferredInput=inPort; return YES; }
- (BOOL)setPreferredInputNumberOfChannels:(NSInteger)count error:(NSError **)error { return YES; }
- (BOOL)isEchoCancelledInputAvailable { return _echoCancelledInputAvailable; }
- (BOOL)isEchoCancelledInputEnabled { return _echoCancelledInputEnabled; }
- (BOOL)setPrefersEchoCancelledInput:(BOOL)value error:(NSError **)error {
    self.prefersEchoCancelledInput=value;
    self.echoCancelledInputEnabled=value && self.echoCancelledInputAvailable;
    return YES;
}
- (AVAudioSessionCategoryOptions)categoryOptions { return _options; }
- (BOOL)setCategory:(NSString *)category mode:(NSString *)mode options:(AVAudioSessionCategoryOptions)options error:(NSError **)error {
    Check(!NSThread.isMainThread,@"Session configuration blocked the main thread");
    self.category=category; self.mode=mode; self.options=options;
    return !self.failConfiguration;
}
- (BOOL)setPrefersNoInterruptionsFromSystemAlerts:(BOOL)value error:(NSError **)error {
    Check(!NSThread.isMainThread,@"Alert interruption preference configured on main thread");
    self.avoidsAlertInterruptions=value;return YES;
}
- (BOOL)setPreferredSampleRate:(double)rate error:(NSError **)error { Check(!NSThread.isMainThread,@"Sample rate configured on main thread"); return YES; }
- (BOOL)setPreferredIOBufferDuration:(NSTimeInterval)duration error:(NSError **)error { Check(!NSThread.isMainThread,@"Buffer configured on main thread"); self.preferredIOBufferDuration=duration; return YES; }
- (void)activateWithOptions:(AVAudioSessionActivationOptions)options completionHandler:(void (^)(BOOL,NSError *))handler {
    Check(!legacy,@"The compatibility build must use its background fallback");
    self.activationCount++; self.activation=handler;
}
- (void)deactivateWithOptions:(AVAudioSessionDeactivationOptions)options completionHandler:(void (^)(BOOL,NSError *))handler {
    Check(!legacy,@"The compatibility build must use its background fallback");
    Check(options==AVAudioSessionDeactivationOptionNotifyOthersOnDeactivation,@"Other audio must be allowed to resume");
    self.deactivationCount++; self.deactivation=handler;
}
- (BOOL)setActive:(BOOL)active error:(NSError **)error {
    Check(!NSThread.isMainThread,@"Synchronous activation called on main thread");
    Check(legacy,@"iOS 27 must use asynchronous activation");
    dispatch_semaphore_t signal=dispatch_semaphore_create(0);
    __block BOOL success=NO;
    self.activationCount++;
    self.activation=^(BOOL active,NSError *failure) { success=active; dispatch_semaphore_signal(signal); };
    Check(dispatch_semaphore_wait(signal,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,@"Blocked compatibility activation timed out");
    if (!success && error) *error=[NSError errorWithDomain:@"Test" code:1 userInfo:nil];
    return success;
}
- (BOOL)setActive:(BOOL)active withOptions:(AVAudioSessionSetActiveOptions)options error:(NSError **)error {
    Check(!NSThread.isMainThread,@"Synchronous deactivation called on main thread");
    Check(legacy,@"iOS 27 must use asynchronous deactivation");
    Check(options==AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation,@"Other audio must be allowed to resume");
    dispatch_semaphore_t signal=dispatch_semaphore_create(0);
    __block BOOL success=NO;
    self.deactivationCount++;
    self.deactivation=^(BOOL inactive,NSError *failure) { success=inactive; dispatch_semaphore_signal(signal); };
    Check(dispatch_semaphore_wait(signal,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,@"Blocked compatibility deactivation timed out");
    if (!success && error) *error=[NSError errorWithDomain:@"Test" code:1 userInfo:nil];
    return success;
}
@end
@interface MLTestMixer : NSObject
@property(nonatomic) float outputVolume;
@end
@implementation MLTestMixer
@end
@interface MLTestInputNode : NSObject
@property(nonatomic) NSUInteger removedTaps;
@property(nonatomic,getter=isVoiceProcessingEnabled) BOOL voiceProcessingEnabled;
@property(nonatomic,getter=isVoiceProcessingInputMuted) BOOL voiceProcessingInputMuted;
@end
@implementation MLTestInputNode
- (void)removeTapOnBus:(AVAudioNodeBus)bus { self.removedTaps++; }
@end
@interface MLTestEngine : NSObject
@property(nonatomic) BOOL running;
@property(nonatomic,strong) MLTestMixer *mainMixerNode;
@property(nonatomic) NSUInteger detachedNodes;
@property(nonatomic,strong) MLTestInputNode *inputNode;
@end
@implementation MLTestEngine
- (instancetype)init { if ((self=[super init])) { _mainMixerNode=[MLTestMixer new]; _inputNode=[MLTestInputNode new]; } return self; }
- (BOOL)isRunning { return self.running; }
- (void)prepare { Check(!NSThread.isMainThread,@"Engine recovery blocked the main thread"); }
- (BOOL)startAndReturnError:(NSError **)error { Check(!NSThread.isMainThread,@"Engine resumed on the main thread"); engineResumes++; self.running=YES; return YES; }
- (void)stop { self.running=NO; }
- (void)detachNode:(id)node { self.detachedNodes++; }
@end
static MLTestSession *session;
static id TestSharedSession(id self,SEL cmd) { return session; }
static AVAudioApplicationRecordPermission TestPermission(id self,SEL cmd) { return permissionValue; }
static void TestPermissionRequest(id self,SEL cmd,void (^completion)(BOOL)) { permissionRequests++; permissionCompletion=[completion copy]; }
static BOOL TestEngineStart(id self,SEL cmd,MLAudioSettings settings) {
    Check(!NSThread.isMainThread,@"Engine construction blocked the main thread");
    engineStarts++;
    if (startupFailuresRemaining) {
        startupFailuresRemaining--;
        [(MLAudio *)self engineStartupFailed:[NSError errorWithDomain:@"Test" code:3 userInfo:nil]];
        return NO;
    }
    MLTestEngine *engine=[MLTestEngine new]; engine.running=YES;
    [self setValue:engine forKey:@"_engine"];
    return YES;
}
static void FinishActivation(BOOL success) {
    Wait(^BOOL { return session.activation!=nil; });
    void (^completion)(BOOL,NSError *)=session.activation; session.activation=nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0), ^{ completion(success,success?nil:[NSError errorWithDomain:@"Test" code:1 userInfo:nil]); });
}
static void FinishDeactivation(void) {
    Wait(^BOOL { return session.deactivation!=nil; });
    void (^completion)(BOOL,NSError *)=session.deactivation; session.deactivation=nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0), ^{ completion(YES,nil); });
}
static void Record(NSString *name) { [results addObject:[@"PASS " stringByAppendingString:name]]; }
static void Cleanup(MLAudio *audio) {
    [audio stop];
    if (Flag(audio,@"_sessionActive")) FinishDeactivation();
    Wait(^BOOL { return !Flag(audio,@"_sessionTransition") && ![audio isChangingEngine]; });
}
static void Interrupt(MLAudio *audio,AVAudioSessionInterruptionType type,AVAudioSessionInterruptionOptions options) {
    [audio interrupted:[NSNotification notificationWithName:AVAudioSessionInterruptionNotification object:nil
        userInfo:@{AVAudioSessionInterruptionTypeKey:@(type),AVAudioSessionInterruptionOptionKey:@(options)}]];
}
static BOOL CaptureNeeded(MLAudio *audio) {
    Ivar field=class_getInstanceVariable(NSClassFromString(@"MLAudio"),"_captureNeeded");
    auto value=reinterpret_cast<std::atomic_bool *>(reinterpret_cast<uint8_t *>((__bridge void *)audio)+ivar_getOffset(field));
    return value->load();
}
@interface MLTestVoiceInput : NSObject
@property(nonatomic) BOOL enabled, failEnable, voiceProcessingBypassed, voiceProcessingAGCEnabled;
@property(nonatomic) AVAudioVoiceProcessingOtherAudioDuckingConfiguration voiceProcessingOtherAudioDuckingConfiguration;
@property(nonatomic,copy) void (^mutedSpeechListener)(AVAudioVoiceProcessingSpeechActivityEvent);
@end
@implementation MLTestVoiceInput
- (BOOL)setVoiceProcessingEnabled:(BOOL)enabled error:(NSError **)error {
    if (self.failEnable) { if (error) *error=[NSError errorWithDomain:@"Test" code:9 userInfo:nil]; return NO; }
    self.enabled=enabled; return YES;
}
- (BOOL)setMutedSpeechActivityEventListener:(void (^)(AVAudioVoiceProcessingSpeechActivityEvent))listenerBlock {
    self.mutedSpeechListener=[listenerBlock copy]; return YES;
}
@end
@interface MLTestCaptureConnection : NSObject
@property(nonatomic,strong) NSMutableArray<NSData *> *frames;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *sequences;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *terminators;
@end
@implementation MLTestCaptureConnection
- (instancetype)init { if ((self=[super init])) { _frames=[NSMutableArray array]; _sequences=[NSMutableArray array]; _terminators=[NSMutableArray array]; } return self; }
- (MLServerModel *)model { return nil; }
- (void)sendOpus:(NSData *)data sequence:(uint64_t)sequence terminator:(BOOL)terminator {
    [self.terminators addObject:@(terminator)];
    if (!terminator) {
        [self.frames addObject:[data copy]];
        [self.sequences addObject:@(sequence)];
    }
}
@end
@interface MLTestPlaybackPlayer : NSObject
@property(nonatomic,strong) NSMutableArray<NSNumber *> *callbackTypes;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *frameLengths;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *channelCounts;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *firstSamples;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *lastSamples;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *peakCh0;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *peakCh1;
@property(nonatomic,strong) NSMutableArray<NSNumber *> *maxChannelDiff;
@property(nonatomic) NSUInteger stopCount;
@property(nonatomic) NSUInteger playCount;
@end
@implementation MLTestPlaybackPlayer
- (instancetype)init {
    if ((self=[super init])) {
        _callbackTypes=[NSMutableArray array];
        _frameLengths=[NSMutableArray array];
        _channelCounts=[NSMutableArray array];
        _firstSamples=[NSMutableArray array];
        _lastSamples=[NSMutableArray array];
        _peakCh0=[NSMutableArray array];
        _peakCh1=[NSMutableArray array];
        _maxChannelDiff=[NSMutableArray array];
    }
    return self;
}
- (void)play { _playCount++; }
- (void)stop { _stopCount++; }
- (void)scheduleBuffer:(AVAudioPCMBuffer *)buffer completionCallbackType:(AVAudioPlayerNodeCompletionCallbackType)callbackType completionHandler:(AVAudioPlayerNodeCompletionHandler)completionHandler {
    (void)completionHandler;
    [_callbackTypes addObject:@((NSInteger)callbackType)];
    [_frameLengths addObject:@(buffer.frameLength)];
    [_channelCounts addObject:@(buffer.format.channelCount)];
    if (buffer.frameLength && buffer.floatChannelData && buffer.floatChannelData[0]) {
        [_firstSamples addObject:@(buffer.floatChannelData[0][0])];
        [_lastSamples addObject:@(buffer.floatChannelData[0][buffer.frameLength - 1])];
        float p0=0.f, p1=0.f, diff=0.f;
        BOOL hasCh1=buffer.format.channelCount>=2 && buffer.floatChannelData[1]!=NULL;
        for (AVAudioFrameCount i=0;i<buffer.frameLength;++i) {
            float l=buffer.floatChannelData[0][i];
            p0=std::max(p0,fabsf(l));
            if (hasCh1) {
                float r=buffer.floatChannelData[1][i];
                p1=std::max(p1,fabsf(r));
                diff=std::max(diff,fabsf(l-r));
            }
        }
        [_peakCh0 addObject:@(p0)];
        [_peakCh1 addObject:@(p1)];
        [_maxChannelDiff addObject:@(diff)];
    } else {
        [_firstSamples addObject:@0.0f];
        [_lastSamples addObject:@0.0f];
        [_peakCh0 addObject:@0.0f];
        [_peakCh1 addObject:@0.0f];
        [_maxChannelDiff addObject:@0.0f];
    }
}
@end
static void VoiceQualityTests(void) {
    MLAudio *audio=[NSClassFromString(@"MLAudio") new];
    MLAudioSettings settings; [audio readAudioSettings:&settings];
    settings.enablePreprocessor=YES; settings.enableEchoCancellation=NO; settings.micBoost=2;
    [audio updateAudioSettings:&settings]; [audio readAudioSettings:&settings];
    Check(settings.enableEchoCancellation && settings.micBoost==1,@"Native AGC still has extra software boost or a separate echo toggle");
    MLTestVoiceInput *input=[MLTestVoiceInput new]; input.voiceProcessingBypassed=YES;
    NSError *error=nil;
    Check([audio configureVoiceProcessingForInput:(AVAudioInputNode *)input settings:settings error:&error] && input.enabled && !input.voiceProcessingBypassed && input.voiceProcessingAGCEnabled,@"Native voice processing did not keep FaceTime-style AGC enabled");
    Check(input.voiceProcessingOtherAudioDuckingConfiguration.enableAdvancedDucking && input.voiceProcessingOtherAudioDuckingConfiguration.duckingLevel==AVAudioVoiceProcessingOtherAudioDuckingLevelMid,@"Voice chat does not reduce competing media when participants speak");
    input=[MLTestVoiceInput new]; input.failEnable=YES;
    Check(![audio configureVoiceProcessingForInput:(AVAudioInputNode *)input settings:settings error:&error] && error && !input.voiceProcessingAGCEnabled,@"Native voice processor failure silently fell back to unprocessed capture");
    Record(@"native VoiceIO owns echo/noise/AGC; software boost bypassed; processor failure reported");

    AVAudioFormat *format=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO];
    AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:4800]; buffer.frameLength=4800;
    for (UInt32 i=0;i<buffer.frameLength;++i) buffer.floatChannelData[0][i]=.25f*sin(2*M_PI*1000*i/48000)+.01f*sin(2*M_PI*60*i/48000);
    NSMutableArray *encoded=[NSMutableArray array];
    for (NSUInteger mode=0;mode<2;++mode) {
        MLAudio *capture=[NSClassFromString(@"MLAudio") new];
        MLTestCaptureConnection *connection=[MLTestCaptureConnection new];
        settings.transmitType=MLTransmitTypeContinuous; settings.audioPerPacket=2; settings.quality=40000; settings.opusForceCELTMode=NO;
        settings.vadKind=mode ? MLVADKindSignalToNoise : MLVADKindAmplitude;
        [capture updateAudioSettings:&settings]; [capture readAudioSettings:&settings];
        [capture setMainConnectionForAudio:(MLConnection *)connection]; [capture copyAudioOutputMixerDebugInfo];
        [capture setValue:format forKey:@"_format"]; [capture prepareEncoderWithSettings:settings];
        [capture capture:buffer];
        Check(connection.frames.count==5,@"Voice mode failed to encode all 20ms frames");
        [encoded addObject:[connection.frames copy]];
        Check(isfinite(capture.speechProbablity) && capture.speechProbablity>=0 && capture.speechProbablity<=1,@"SNR detector returned an invalid level");
        [capture stop];
    }
    Check([encoded[0] isEqual:encoded[1]],@"SNR detection modified the PCM/Opus output after native voice processing");
    Record(@"SNR analysis leaves native microphone Opus packets byte-for-byte unchanged");
    MLAudio *detector=[NSClassFromString(@"MLAudio") new];
    settings.vadKind=MLVADKindAmplitude; settings.transmitType=MLTransmitTypeVAD;
    [detector updateAudioSettings:&settings]; [detector copyAudioOutputMixerDebugInfo];
    [detector setValue:format forKey:@"_format"]; [detector prepareEncoderWithSettings:settings];
    [detector capture:buffer];
    uint64_t sequence=[[detector valueForKey:@"_sequence"] unsignedLongLongValue];
    settings.vadKind=MLVADKindSignalToNoise;
    [detector updateAudioSettings:&settings]; [detector copyAudioOutputMixerDebugInfo];
    uint32_t random=42;
    for (NSUInteger frame=0;frame<40;++frame) {
        for (UInt32 i=0;i<buffer.frameLength;++i) { random=random*1664525+1013904223; buffer.floatChannelData[0][i]=((int32_t)random/(float)INT32_MAX)*.0001f; }
        [detector capture:buffer];
    }
    float quiet=detector.speechProbablity;
    float speech=0;
    for (NSUInteger frame=0;frame<10;++frame) {
        for (UInt32 i=0;i<buffer.frameLength;++i) buffer.floatChannelData[0][i]=.2f*sin(2*M_PI*180*i/48000)+.08f*sin(2*M_PI*540*i/48000);
        [detector capture:buffer]; speech=std::max(speech,detector.speechProbablity);
    }
    Check(speech>quiet+.3f && speech>.5f,@"Live SNR switch has no response to voice above a quiet noise floor");
    Check([[detector valueForKey:@"_sequence"] unsignedLongLongValue]>sequence,@"Detection switch reset packet sequencing");
    // Above-floor (-42 dBFS) stationary broadband noise adaptation vs harmonic speech onset
    AVAudioPCMBuffer *snrFrame=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960]; snrFrame.frameLength=960;
    for (NSUInteger f=0;f<40;++f) {
        for (UInt32 i=0;i<960;++i) { random=random*1664525+1013904223; snrFrame.floatChannelData[0][i]=((int32_t)random/(float)INT32_MAX)*0.008f; }
        [detector capture:snrFrame];
    }
    float stationaryNoiseProb=detector.speechProbablity;
    float speechInNoiseProb=0.f;
    for (NSUInteger f=0;f<10;++f) {
        for (UInt32 i=0;i<960;++i) {
            random=random*1664525+1013904223;
            float n=((int32_t)random/(float)INT32_MAX)*0.008f;
            snrFrame.floatChannelData[0][i]=n+0.15f*sinf(2.f*(float)M_PI*180.f*i/48000.f)+0.08f*sinf(2.f*(float)M_PI*540.f*i/48000.f)+0.05f*sinf(2.f*(float)M_PI*1200.f*i/48000.f);
        }
        [detector capture:snrFrame]; speechInNoiseProb=std::max(speechInNoiseProb,detector.speechProbablity);
    }
    Check(stationaryNoiseProb<0.25f && speechInNoiseProb>0.75f,@"Accelerate vDSP SNR VAD failed to reject -42 dBFS broadband noise or detect speech over it");
    settings.vadKind=MLVADKindAmplitude; settings.vadMin=.2; settings.vadMax=.4;
    [detector updateAudioSettings:&settings]; [detector copyAudioOutputMixerDebugInfo];
    Check(detector.speechProbablity==0,@"Switching back to amplitude retained the SNR detector reading");
    [detector readAudioSettings:&settings];
    Check(settings.vadMin==.2f && settings.vadMax==.4f,@"Threshold updates did not reach the active detector");
    [detector stop];
    Record(@"live amplitude/SNR switching responds to noise/voice without resetting packet sequencing; thresholds apply immediately");
    settings.enablePreprocessor=NO; settings.micBoost=.5;
    [audio updateAudioSettings:&settings]; [audio readAudioSettings:&settings];
    input=[MLTestVoiceInput new];
    Check(!settings.enableEchoCancellation && settings.micBoost==.5 && [audio configureVoiceProcessingForInput:(AVAudioInputNode *)input settings:settings error:nil] && !input.enabled,@"Raw input does not preserve manual microphone controls");
    [audio stop];
    Record(@"raw input retains manual gain with native processing disabled");
}
static void DeafenTests(void) {
    MLAudio *audio=[NSClassFromString(@"MLAudio") new];
    MLTestEngine *engine=[MLTestEngine new]; engine.running=YES;
    [audio setValue:engine forKey:@"_engine"];
    MLAudioSettings settings; [audio readAudioSettings:&settings]; settings.transmitType=MLTransmitTypeVAD;
    [audio updateAudioSettings:&settings]; [audio copyAudioOutputMixerDebugInfo];
    MLTestEngine *player=[MLTestEngine new]; player.running=YES;
    id playback=[NSClassFromString(@"MLPlayback") new]; [playback setValue:player forKey:@"player"];
    NSMutableDictionary *players=[audio valueForKey:@"_players"]; players[@12]=playback;
    [audio setLocalMuted:YES deafened:YES]; [audio copyAudioOutputMixerDebugInfo];
    Check(engine.running && !CaptureNeeded(audio),@"Deafen stopped the engine or left microphone transmission processing active");
    Check(!player.running && !players.count && engine.detachedNodes==1,@"Deafen retained queued voice that could replay on undeafen");
    [audio receiveOpus:[NSData dataWithBytes:"x" length:1] session:12 sequence:0 terminator:NO];
    [audio copyAudioOutputMixerDebugInfo]; Check(!players.count,@"Deafened audio recreated a playback source");
    [audio setLocalMuted:NO deafened:NO]; [audio copyAudioOutputMixerDebugInfo];
    Check(engine.running && CaptureNeeded(audio),@"Undeafen did not restore capture processing");
    [audio stop]; Record(@"deafen stops queued playback and skips voice; undeafen preserves the live engine");
}
static void CaptureTests(void) {
    MLAudio *audio=[NSClassFromString(@"MLAudio") new];
    MLAudioSettings settings; [audio readAudioSettings:&settings];
    settings.transmitType=MLTransmitTypeVAD; settings.enablePreprocessor=NO; settings.audioPerPacket=2;
    settings.vadMin=settings.vadMax=1; settings.micBoost=1;
    [audio updateAudioSettings:&settings]; [audio copyAudioOutputMixerDebugInfo];
    AVAudioFormat *format=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO];
    [audio setValue:format forKey:@"_format"];
    AVAudioPCMBuffer *buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:4800];
    buffer.frameLength=480; for (UInt32 i=0;i<4800;++i) buffer.floatChannelData[0][i]=.25;
    [audio capture:buffer]; [audio capture:buffer];
    Check([[audio valueForKey:@"_sequence"] unsignedLongLongValue]==2,@"Half packets did not retain the pending samples");
    Check(fabs(audio.peakCleanMic+12.0412)<.1,@"Native-format fast path changed microphone levels");
    Check([audio valueForKey:@"_convertedInput"]==nil,@"Native 48kHz mono input performed redundant conversion");
    buffer.frameLength=4800; [audio capture:buffer];
    Check([[audio valueForKey:@"_sequence"] unsignedLongLongValue]==12,@"Batch capture lost or duplicated samples");
    Record(@"48kHz mono bypass, microphone levels and batched packet sequence");
    settings.transmitType=MLTransmitTypeToggle; [audio updateAudioSettings:&settings]; [audio copyAudioOutputMixerDebugInfo];
    Check(!CaptureNeeded(audio),@"Closed push-to-talk still processes microphone buffers");
    [audio capture:buffer]; Check([[audio valueForKey:@"_sequence"] unsignedLongLongValue]==12,@"Closed push-to-talk processed data");
    [audio beginMetering]; Check(CaptureNeeded(audio),@"Visible voice calibration cannot meter closed push-to-talk");
    [audio capture:buffer]; [audio endMetering]; Check(!CaptureNeeded(audio),@"Hidden calibration still requests processing");
    audio.forceTransmit=YES; Check(CaptureNeeded(audio),@"Push-to-talk does not resume processing");
    [audio setLocalMuted:YES deafened:NO]; [audio copyAudioOutputMixerDebugInfo]; Check(!CaptureNeeded(audio),@"Local mute keeps preprocessing active");
    [audio setLocalMuted:NO deafened:NO]; Check(CaptureNeeded(audio),@"Unmuting did not restore held push-to-talk");
    audio.forceTransmit=NO; [audio copyAudioOutputMixerDebugInfo];
    settings.transmitType=MLTransmitTypeVAD; [audio updateAudioSettings:&settings]; [audio copyAudioOutputMixerDebugInfo];
    Check(CaptureNeeded(audio),@"Idle VAD lost microphone processing");
    Record(@"PTT and mute skip DSP; visible metering and idle VAD preserve capture");
    AVAudioFormat *stereo=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:44100 channels:2 interleaved:NO];
    AVAudioConverter *converter=[[AVAudioConverter alloc] initFromFormat:stereo toFormat:format]; [audio setValue:converter forKey:@"_converter"];
    AVAudioPCMBuffer *other=[[AVAudioPCMBuffer alloc] initWithPCMFormat:stereo frameCapacity:4410]; other.frameLength=4410;
    for (UInt32 c=0;c<2;++c) for (UInt32 i=0;i<4410;++i) other.floatChannelData[c][i]=.1;
    [audio capture:other]; id converted=[audio valueForKey:@"_convertedInput"]; [audio capture:other];
    Check(converted && converted==[audio valueForKey:@"_convertedInput"],@"Resampling did not reuse its scratch buffer");
    Check(isfinite(audio.peakCleanMic),@"Resampled microphone levels invalid");
    [audio stop];Wait(^BOOL{return ![audio isChangingEngine];});
    Check([audio valueForKey:@"_convertedInput"]==nil,@"Stopped audio retained conversion buffers");
    Record(@"44.1kHz stereo conversion reuses buffers and stop releases them");

    // 48kHz multi-channel float non-interleaved bypasses converter and isolates channel 0 (ignoring aux/reference ch1..N)
    AVAudioFormat *multiCh48k=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:2 interleaved:NO];
    AVAudioPCMBuffer *multi48Buf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:multiCh48k frameCapacity:960];
    multi48Buf.frameLength=960;
    for (UInt32 i=0;i<960;++i) {
        multi48Buf.floatChannelData[0][i]=0.001f;
        multi48Buf.floatChannelData[1][i]=0.9f*sinf(2.f*(float)M_PI*3000.f*i/48000.f);
    }
    [audio setValue:format forKey:@"_format"];
    [audio capture:multi48Buf];
    Check([audio valueForKey:@"_convertedInput"]==nil && audio.peakCleanMic<-55.f,
          @"48kHz multi-channel capture either invoked converter or mixed auxiliary noise from channel 1 into channel 0");

    // Non-finite hardware/converter samples are sanitized instead of poisoning Opus DSP state
    MLTestCaptureConnection *nanConn=[MLTestCaptureConnection new];
    [audio setMainConnectionForAudio:(MLConnection *)nanConn]; [audio copyAudioOutputMixerDebugInfo];
    [audio prepareEncoderWithSettings:settings];
    settings.transmitType=MLTransmitTypeContinuous;
    [audio updateAudioSettings:&settings]; [audio copyAudioOutputMixerDebugInfo];
    AVAudioPCMBuffer *nanBuf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960];
    nanBuf.frameLength=960;
    for (UInt32 i=0;i<960;++i) nanBuf.floatChannelData[0][i]=0.25f*sinf(2.f*(float)M_PI*440.f*i/48000.f);
    nanBuf.floatChannelData[0][0]=NAN;
    nanBuf.floatChannelData[0][1]=INFINITY;
    nanBuf.floatChannelData[0][2]=-INFINITY;
    [audio capture:nanBuf];
    Check(isfinite(audio.peakCleanMic) && nanConn.frames.count==1,
          @"Non-finite input sample corrupted peak metering or stopped Opus packet output");
    for (UInt32 i=0;i<3;++i) nanBuf.floatChannelData[0][i]=0.25f*sinf(2.f*(float)M_PI*440.f*i/48000.f);
    [audio capture:nanBuf];
    Check(isfinite(audio.peakCleanMic) && nanConn.frames.count==2,
          @"Post-NaN clean buffer failed to encode cleanly");
    [audio stop]; Wait(^BOOL{return ![audio isChangingEngine];});
    Record(@"48kHz multi-channel direct channel-0 isolation and NaN/Inf sample sanitization");
}

static void AdvanceCaptureCounter(MLAudio *audio,const char *key) {
    Ivar field=class_getInstanceVariable(NSClassFromString(@"MLAudio"),key);
    auto value=reinterpret_cast<std::atomic_uint64_t *>(reinterpret_cast<uint8_t *>((__bridge void *)audio)+ivar_getOffset(field));
    ++*value;
}
static void SetupCaptureMonitor(MLAudio *audio) {
    [audio setValue:@YES forKey:@"_tapInstalled"]; [audio startCaptureMonitor];
    NSTimer *timer=[audio valueForKey:@"_captureMonitorTimer"];
    Check(timer.valid && timer.timeInterval==2 && timer.tolerance>=.5,@"Capture monitor has no tolerance or polls too frequently");
    // Drive health checks deterministically; the production timer uses this same path.
    [timer invalidate];
}
static void MakeCaptureStale(MLAudio *audio,BOOL tap,BOOL processing) {
    NSNumber *past=@(NSProcessInfo.processInfo.systemUptime-6);
    if(tap)[audio setValue:past forKey:@"_tapChangedAt"];
    if(processing)[audio setValue:past forKey:@"_processedChangedAt"];
}
static void CaptureHealthTests(Class audioClass) {
    session=[MLTestSession new];MLAudio *audio=[audioClass new];NSUInteger baseline=engineStarts;
    [audio start];FinishActivation(YES);Wait(^BOOL{return (engineStarts==baseline+1) && ![audio isChangingEngine];});SetupCaptureMonitor(audio);
    // Real silence still delivers valid PCM and must not cycle the session.
    AVAudioFormat *format=[[AVAudioFormat alloc]initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO];
    AVAudioPCMBuffer *silence=[[AVAudioPCMBuffer alloc]initWithPCMFormat:format frameCapacity:960];silence.frameLength=960;
    memset(silence.floatChannelData[0],0,960*sizeof(float));[audio setValue:format forKey:@"_format"];
    MLAudioSettings initial;[audio readAudioSettings:&initial];[audio prepareEncoderWithSettings:initial];
    MakeCaptureStale(audio,YES,YES);AdvanceCaptureCounter(audio,"_tapCount");[audio capture:silence];
    Check(audio.peakCleanMic==-96,@"Silent PCM is not the quiet capture case");
    [audio checkCaptureHealth];Check(!Flag(audio,@"_engineRecoveryInFlight") && !session.deactivation,@"Quiet microphone data was treated as a stall");
    [audio setLocalMuted:YES deafened:NO];[audio copyAudioOutputMixerDebugInfo];
    MakeCaptureStale(audio,NO,YES);AdvanceCaptureCounter(audio,"_tapCount");[audio checkCaptureHealth];
    Check(!session.deactivation,@"Intentional mute rebuilt a healthy input graph");
    [audio setLocalMuted:NO deafened:NO];[audio copyAudioOutputMixerDebugInfo];[audio checkCaptureHealth];
    Check(!session.deactivation,@"Unmute has no processing startup grace");
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    Record(@"quiet PCM, mute and unmute do not cause false capture recovery");
    [audio setValue:@900 forKey:@"_sequence"];
    MLAudioSettings settings;[audio readAudioSettings:&settings];[audio prepareEncoderWithSettings:settings];
    Check([[audio valueForKey:@"_sequence"] unsignedLongLongValue]==900,@"Graph rebuild reset a live voice sequence");
    MakeCaptureStale(audio,YES,YES);[audio checkCaptureHealth];[audio checkCaptureHealth];
    FinishDeactivation();FinishActivation(YES);Wait(^BOOL{return (engineStarts==baseline+2) && ![audio isChangingEngine];});
    Check([[audio valueForKey:@"_sequence"] unsignedLongLongValue]==900 && Flag(audio,@"_wantRunning"),@"Stall recovery lost voice sequencing or capture intent");
    Record(@"running engine with no microphone callbacks rebuilds its session once and preserves sequencing");
    SetupCaptureMonitor(audio);MakeCaptureStale(audio,NO,YES);AdvanceCaptureCounter(audio,"_tapCount");
    [audio checkCaptureHealth];FinishDeactivation();FinishActivation(YES);Wait(^BOOL{return (engineStarts==baseline+3) && ![audio isChangingEngine];});
    Record(@"callbacks without successful PCM conversion also trigger recovery");
    SetupCaptureMonitor(audio);MakeCaptureStale(audio,YES,YES);[audio checkCaptureHealth];
    FinishDeactivation();FinishActivation(YES);Wait(^BOOL{return (engineStarts==baseline+4) && ![audio isChangingEngine];});
    SetupCaptureMonitor(audio);MakeCaptureStale(audio,YES,YES);[audio checkCaptureHealth];
    Check(!Flag(audio,@"_engineRecoveryInFlight") && !session.deactivation,@"Stalled input created an unlimited recovery loop");
    Cleanup(audio);Check([audio valueForKey:@"_captureMonitorTimer"]==nil,@"Disconnect left the capture monitor active");
    Record(@"capture stall recovery is bounded and disconnect stops monitoring");
    session=[MLTestSession new];audio=[audioClass new];baseline=engineStarts;
    [audio start];FinishActivation(YES);Wait(^BOOL{return (engineStarts==baseline+1) && ![audio isChangingEngine];});SetupCaptureMonitor(audio);
    MakeCaptureStale(audio,YES,YES);[audio checkCaptureHealth];Cleanup(audio);
    Check(!Flag(audio,@"_wantRunning") && engineStarts==baseline+1 && !session.activation,@"Queued stall recovery reopened a disconnected microphone");
    Record(@"disconnect cancels a queued capture stall recovery");
    session=[MLTestSession new];audio=[audioClass new];baseline=engineStarts;
    [audio beginMetering];FinishActivation(YES);Wait(^BOOL{return (engineStarts==baseline+1) && ![audio isChangingEngine];});
    [audio stop];FinishDeactivation();Wait(^BOOL{return !Flag(audio,@"_sessionTransition");});
    [audio resumeIfNeeded];FinishActivation(YES);Wait(^BOOL{return (engineStarts==baseline+2) && ![audio isChangingEngine];});
    Check(Flag(audio,@"_wantRunning"),@"Visible calibration could not resume without a server connection");
    [audio endMetering];Wait(^BOOL{return !Flag(audio,@"_wantRunning");});FinishDeactivation();
    Wait(^BOOL{return !Flag(audio,@"_sessionTransition");});
    Check([audio valueForKey:@"_captureMonitorTimer"]==nil,@"Hidden standalone calibration keeps capture active");
    [audio beginMetering];FinishActivation(YES);Wait(^BOOL{return (engineStarts==baseline+3) && ![audio isChangingEngine];});
    MLTestCaptureConnection *connection=[MLTestCaptureConnection new];
    [audio setMainConnectionForAudio:(MLConnection *)connection];[audio copyAudioOutputMixerDebugInfo];
    [audio endMetering];[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    Check(Flag(audio,@"_wantRunning") && !session.deactivation,@"Closing calibration stopped the server's microphone");
    Cleanup(audio);NSUInteger activations=session.activationCount;
    [audio beginMetering];[audio endMetering];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
    Check(session.activationCount==activations && !Flag(audio,@"_wantRunning"),@"A disappearing calibration meter reopened the microphone");
    Record(@"visible calibration resumes after foreground return; disappearing meter cancels a pending start");
}

@interface MLTestDeactivationContext : NSObject
@property(nonatomic) AVAudioSessionDeactivationSource source;
@property(nonatomic,strong) id interruptionContext;
@end
@implementation MLTestDeactivationContext @end
@interface MLTestResumptionContext : NSObject
@property(nonatomic) AVAudioSessionResumptionRecommendation recommendation;
@end
@implementation MLTestResumptionContext @end
@interface MLTestAudioDelegate : NSObject <MLAudioDelegate>
@property(nonatomic) BOOL permitted;
@end
@implementation MLTestAudioDelegate
- (BOOL)audioShouldBeRunning:(MLAudio *)audio { return self.permitted; }
@end
static BOOL TestHealthyEngineStart(id self,SEL command,MLAudioSettings settings) {
    if(!TestEngineStart(self,command,settings))return NO;
    Ivar running=class_getInstanceVariable(NSClassFromString(@"MLAudio"),"_running");
    auto flag=reinterpret_cast<std::atomic_bool *>(reinterpret_cast<uint8_t *>((__bridge void *)self)+ivar_getOffset(running));
    flag->store(true);
    return YES;
}
static void NativeInactive(MLAudio *audio,AVAudioSessionDeactivationSource source) {
    MLTestDeactivationContext *context=[MLTestDeactivationContext new];context.source=source;
    [audio sessionBecameInactive:[NSNotification notificationWithName:AVAudioSessionDidBecomeInactiveNotification object:nil userInfo:@{AVAudioSessionDeactivationContextKey:context}]];
}
static void NativeResume(MLAudio *audio,AVAudioSessionResumptionRecommendation recommendation) {
    MLTestResumptionContext *context=[MLTestResumptionContext new];context.recommendation=recommendation;
    [audio sessionMayResume:[NSNotification notificationWithName:AVAudioSessionResumptionRecommendationNotification object:nil userInfo:@{AVAudioSessionResumptionContextKey:context}]];
}
static void ConnectedInterruptionTests(Class test) {
    Method engine=class_getInstanceMethod(test,@selector(startEngineWithSettings:));
    IMP previous=method_setImplementation(engine,(IMP)TestHealthyEngineStart);
    @try {
        session=[MLTestSession new];MLAudio *audio=[test new];
        MLAudioSettings settings;[audio readAudioSettings:&settings];settings.enablePreprocessor=YES;settings.transmitType=MLTransmitTypeToggle;[audio updateAudioSettings:&settings];
        MLTestCaptureConnection *connection=[MLTestCaptureConnection new];[audio setMainConnectionForAudio:(MLConnection *)connection];[audio copyAudioOutputMixerDebugInfo];
        [audio start];FinishActivation(YES);Wait(^BOOL { return audio.isRunning; });
        Check([session.category isEqual:AVAudioSessionCategoryPlayAndRecord] && [session.mode isEqual:AVAudioSessionModeVoiceChat] && (session.options&AVAudioSessionCategoryOptionMixWithOthers) && session.avoidsAlertInterruptions,@"Speakerphone voice processing did not use VoiceChat mode with media coexistence and alert protection");
        Record(@"voice chat permits media coexistence and avoids alert-only interruptions");

        audio.forceTransmit=YES;Interrupt(audio,AVAudioSessionInterruptionTypeBegan,0);Wait(^BOOL { return Flag(audio,@"_interrupted"); });
        Check(!audio.forceTransmit,@"Interrupted push-to-talk retains a pressed microphone");FinishDeactivation();Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        NSUInteger activations=session.activationCount;
        Interrupt(audio,AVAudioSessionInterruptionTypeEnded,0);FinishActivation(YES);Wait(^BOOL { return audio.isRunning; });
        Check(session.activationCount==activations+1 && !audio.forceTransmit && !CaptureNeeded(audio),@"Connected interruption without media ShouldResume does not restore listening safely");
        Record(@"connected conversation resumes without media hint; interrupted PTT stays released");

        if (!legacy) {
            NSUInteger deactivations=session.deactivationCount;
            NativeInactive(audio,AVAudioSessionDeactivationSourceApp);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
            Check(audio.isRunning && !Flag(audio,@"_interrupted") && session.deactivationCount==deactivations,@"App deactivation notification was mistaken for a system interruption");
            NativeInactive(audio,AVAudioSessionDeactivationSourceSystem);Wait(^BOOL { return Flag(audio,@"_interrupted"); });
            Check(!audio.isRunning && !Flag(audio,@"_sessionActive") && session.deactivationCount==deactivations,@"System-inactive audio was redundantly deactivated");
            activations=session.activationCount;
            NativeResume(audio,AVAudioSessionResumptionRecommendationShouldNotResume);NativeResume(audio,AVAudioSessionResumptionRecommendationShouldNotResume);
            FinishActivation(YES);Wait(^BOOL { return audio.isRunning; });
            Check(session.activationCount==activations+1,@"Modern resumption duplicated activation of a connected conversation");
            NativeResume(audio,AVAudioSessionResumptionRecommendationShouldResume);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
            Check(audio.isRunning && session.activationCount==activations+1,@"Late recommendation restarted healthy audio");
            Record(@"modern lifecycle ignores app deactivation, restores system interruption and coalesces recommendations");

            NativeInactive(audio,AVAudioSessionDeactivationSourceSystem);Wait(^BOOL { return Flag(audio,@"_interrupted"); });
            NativeResume(audio,AVAudioSessionResumptionRecommendationShouldResume);FinishActivation(NO);Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
            activations=session.activationCount;
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
            Check(!audio.isRunning && session.activationCount==activations,@"Rejected background activation created an automatic retry loop");
            NativeResume(audio,AVAudioSessionResumptionRecommendationShouldResume);NativeResume(audio,AVAudioSessionResumptionRecommendationShouldResume);
            FinishActivation(YES);Wait(^BOOL { return audio.isRunning; });
            Check(session.activationCount==activations+1,@"System availability did not permit one retry after rejected activation");
            Record(@"rejected activation waits for system recommendation; later availability restores conversation once");

            NativeInactive(audio,AVAudioSessionDeactivationSourceSystem);Wait(^BOOL { return Flag(audio,@"_interrupted"); });
            [audio setMainConnectionForAudio:nil];[audio stop];activations=session.activationCount;
            NativeResume(audio,AVAudioSessionResumptionRecommendationShouldResume);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
            Check(!audio.isRunning && !Flag(audio,@"_wantRunning") && session.activationCount==activations,@"Resumption reopened a disconnected conversation");
            Record(@"disconnect prevents modern resumption from reopening the microphone");
            [audio setMainConnectionForAudio:(MLConnection *)connection];[audio copyAudioOutputMixerDebugInfo];[audio start];FinishActivation(YES);Wait(^BOOL { return audio.isRunning; });
            MLTestAudioDelegate *delegate=[MLTestAudioDelegate new];delegate.permitted=NO;audio.delegate=delegate;
            NativeInactive(audio,AVAudioSessionDeactivationSourceSystem);Wait(^BOOL { return Flag(audio,@"_interrupted"); });activations=session.activationCount;
            NativeResume(audio,AVAudioSessionResumptionRecommendationShouldResume);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
            Check(!Flag(audio,@"_wantRunning") && session.activationCount==activations,@"Resumption ignored the delegate's cancelled capture intent");
            audio.delegate=nil;Record(@"delegate can veto restoration of an interrupted conversation");
        }
        Cleanup(audio);
    } @finally { method_setImplementation(engine,previous); }
}
static BOOL delayCaptureRunningSnapshot=NO;
@interface MLCaptureTestInput : NSObject
@property(nonatomic,strong) AVAudioFormat *format;
@property(nonatomic,copy) AVAudioNodeTapBlock tap;
@end
@implementation MLCaptureTestInput
- (AVAudioFormat *)outputFormatForBus:(AVAudioNodeBus)bus { return _format; }
- (void)installTapOnBus:(AVAudioNodeBus)bus bufferSize:(AVAudioFrameCount)size format:(AVAudioFormat *)format block:(AVAudioNodeTapBlock)block { self.tap=block; }
- (void)removeTapOnBus:(AVAudioNodeBus)bus { self.tap=nil; }
@end
@interface MLCaptureTestEngine : NSObject
@property(nonatomic,strong) MLCaptureTestInput *inputNode;
@property(nonatomic,strong) MLTestMixer *mainMixerNode;
@property(nonatomic) BOOL autoShutdownEnabled;
@property(nonatomic,getter=isRunning) BOOL running;
@end
@implementation MLCaptureTestEngine
- (void)prepare {}
- (BOOL)startAndReturnError:(NSError **)error { _running=!delayCaptureRunningSnapshot; return YES; }
- (void)stop { _running=NO; }
@end
static AVAudioFormat *testInputFormat;
static id MakeCaptureTestEngine(id self, SEL selector) {
    MLCaptureTestEngine *engine=[MLCaptureTestEngine new]; engine.inputNode=[MLCaptureTestInput new];
    engine.inputNode.format=testInputFormat; engine.mainMixerNode=[MLTestMixer new]; return engine;
}
static uint64_t ReadCaptureCounter(MLAudio *audio, const char *name) {
    Ivar field=class_getInstanceVariable(NSClassFromString(@"MLAudio"),name);
    auto *counter=reinterpret_cast<std::atomic_uint64_t *>(reinterpret_cast<char *>((__bridge void *)audio)+ivar_getOffset(field));
    return counter->load();
}
static void CaptureQueueTests(void) {
    Class base=NSClassFromString(@"MLAudio"); Class test=objc_allocateClassPair(base,"MLCaptureQueueTestAudio",0);
    class_addMethod(test,@selector(makeAudioEngine),(IMP)MakeCaptureTestEngine,method_getTypeEncoding(class_getInstanceMethod(base,@selector(makeAudioEngine))));
    objc_registerClassPair(test);
    MLAudio *audio=[test new]; MLAudioSettings settings; [audio readAudioSettings:&settings];
    settings.transmitType=MLTransmitTypeContinuous; settings.enablePreprocessor=NO;
    [audio updateAudioSettings:&settings];
    MLTestCaptureConnection *connection=[MLTestCaptureConnection new];
    [audio setMainConnectionForAudio:(MLConnection *)connection]; [audio copyAudioOutputMixerDebugInfo];
    AVAudioFormat *mono=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO];
    testInputFormat=mono;delayCaptureRunningSnapshot=YES; [audio setValue:@YES forKey:@"_wantRunning"];[audio prepareEngineWithSettings:settings];Wait(^BOOL{return ![audio isChangingEngine];});
    MLCaptureTestEngine *engine=[audio valueForKey:@"_engine"];
    AVAudioNodeTapBlock oldTap=engine.inputNode.tap;
    AVAudioPCMBuffer *input=[[AVAudioPCMBuffer alloc] initWithPCMFormat:mono frameCapacity:960]; input.frameLength=960;
    for (NSUInteger i=0;i<960;++i) input.floatChannelData[0][i]=.2;
    AVAudioTime *time=[AVAudioTime timeWithSampleTime:0 atRate:48000];
    oldTap(input,time);
    Wait(^BOOL { return ReadCaptureCounter(audio,"_processedCount")>0; }); [audio copyAudioOutputMixerDebugInfo];
    Check(connection.frames.count==1,@"Pooled tap did not deliver its PCM to the encoder");
    Check(!engine.isRunning && ![audio isChangingEngine],@"Delayed native running snapshot tears down successful capture");
    engine.running=YES;delayCaptureRunningSnapshot=NO;
    Record(@"successful start with a delayed running snapshot still captures PCM and sends Opus");
    [audio setLocalMuted:YES deafened:NO]; [audio copyAudioOutputMixerDebugInfo];
    uint64_t processed=ReadCaptureCounter(audio,"_processedCount"), taps=ReadCaptureCounter(audio,"_tapCount");
    oldTap(input,time); [audio copyAudioOutputMixerDebugInfo];
    Check(ReadCaptureCounter(audio,"_tapCount")==taps+1 && ReadCaptureCounter(audio,"_processedCount")==processed,@"Muted capture stopped callbacks or retained DSP work");
    [audio stop];Wait(^BOOL{return ![audio isChangingEngine];});[audio copyAudioOutputMixerDebugInfo];
    Check(!engine.inputNode.tap && [audio valueForKey:@"_captureSource"]==nil,@"Stop retained its input tap or pending capture source");
    oldTap(input,time);
    Check(ReadCaptureCounter(audio,"_tapCount")==taps+1,@"A retired tap processed input after stop");
    [audio setLocalMuted:NO deafened:NO]; [audio copyAudioOutputMixerDebugInfo];
    NSUInteger previousPackets=connection.frames.count;
    testInputFormat=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:44100 channels:2 interleaved:NO];
    [audio setValue:@YES forKey:@"_wantRunning"];[audio prepareEngineWithSettings:settings];Wait(^BOOL{return audio.isRunning;});
    MLCaptureTestEngine *replacement=[audio valueForKey:@"_engine"];
    oldTap(input,time);
    Check(ReadCaptureCounter(audio,"_tapCount")==taps+1,@"A retired tap entered the replacement input queue");
    AVAudioPCMBuffer *stereo=[[AVAudioPCMBuffer alloc] initWithPCMFormat:testInputFormat frameCapacity:882]; stereo.frameLength=882;
    for (NSUInteger c=0;c<2;++c) for (NSUInteger i=0;i<882;++i) stereo.floatChannelData[c][i]=.2;
    time=[AVAudioTime timeWithSampleTime:0 atRate:44100];
    replacement.inputNode.tap(stereo,time);
    replacement.inputNode.tap(stereo,time);
    Wait(^BOOL { return ReadCaptureCounter(audio,"_processedCount")>=processed+2; }); [audio copyAudioOutputMixerDebugInfo];
    Check(audio.isRunning && connection.frames.count>previousPackets,@"Input-format change failed to rebuild capture buffers and resume encoding");
    [audio stop];Wait(^BOOL{return ![audio isChangingEngine];});testInputFormat=nil;
    Record(@"pooled input reaches Opus; mute skips DSP; old taps cannot enter restarted or changed-format capture");

    id playback=[NSClassFromString(@"MLPlayback") new];
    AVAudioPCMBuffer *first=[playback bufferWithFormat:mono], *inUse=[playback bufferWithFormat:mono];
    Check(first!=inUse,@"Playback reused a buffer while the player still owns it");
    [playback recycleBuffer:first];
    Check([playback bufferWithFormat:mono]==first,@"Completed playback buffers are not reused");
    Record(@"playback buffers are reused only after returning to the free pool");
}
@interface MLSinkTestEngine : MLCaptureTestEngine
@property(nonatomic,strong) NSMutableArray *attachedNodes;
@property(nonatomic) NSUInteger disconnectedNodes, detachedNodes;
@end
@implementation MLSinkTestEngine
- (instancetype)init { if ((self=[super init])) _attachedNodes=[NSMutableArray array]; return self; }
- (void)attachNode:(id)node { [self.attachedNodes addObject:node]; }
- (void)connect:(id)source to:(id)dest format:(AVAudioFormat *)format {}
- (void)disconnectNodeInput:(id)node { self.disconnectedNodes++; }
- (void)detachNode:(id)node { [self.attachedNodes removeObject:node]; self.detachedNodes++; }
@end
static id MakeSinkTestEngine(id self, SEL selector) {
    MLSinkTestEngine *engine=[MLSinkTestEngine new]; engine.inputNode=[MLCaptureTestInput new];
    engine.inputNode.format=testInputFormat; engine.mainMixerNode=[MLTestMixer new]; return engine;
}
static void StudioQualityTests(Class lifecycleTestClass) {
    AVAudioFormat *format=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO];
    AVAudioPCMBuffer *loud=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960]; loud.frameLength=960;
    for (UInt32 i=0;i<960;++i) loud.floatChannelData[0][i]=0.25f*sinf(2.f*(float)M_PI*880.f*i/48000.f);
    AVAudioPCMBuffer *quiet=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960]; quiet.frameLength=960;
    for (UInt32 i=0;i<960;++i) quiet.floatChannelData[0][i]=0.005f*sinf(2.f*(float)M_PI*200.f*i/48000.f);

    // 1. Studio libopus encoder settings, Original Sound Audio mode linkage, bandwidth clamp & dynamic FEC
    MLAudio *audio=[NSClassFromString(@"MLAudio") new];
    MLTestCaptureConnection *connection=[MLTestCaptureConnection new];
    MLAudioSettings settings; [audio readAudioSettings:&settings];
    settings.quality=96000; settings.audioPerPacket=2; settings.enablePreprocessor=NO; settings.opusForceCELTMode=NO; settings.transmitType=MLTransmitTypeContinuous;
    [audio updateAudioSettings:&settings];
    [audio setMainConnectionForAudio:(MLConnection *)connection]; [audio copyAudioOutputMixerDebugInfo];
    [audio setValue:format forKey:@"_format"]; [audio prepareEncoderWithSettings:settings];
    NSDictionary *info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"complexity"] intValue]==10 && [info[@"vbr"] intValue]==1 && [info[@"inbandFEC"] intValue]==1 &&
          [info[@"maxBandwidth"] intValue]==1105 && [info[@"bitrate"] unsignedIntValue]==96000 &&
          [info[@"application"] intValue]==2049 && [info[@"signal"] intValue]==-1000 &&
          [info[@"packetLossPerc"] intValue]==0,
          @"Original Sound 96k/20ms encoder did not enable AUDIO mode, Fullband, 96k bitrate, and 0% idle FEC");

    [audio setBandwidthLimit:72000];
    [audio capture:loud];
    info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"bitrate"] unsignedIntValue]>=50000 && [info[@"application"] intValue]==2048 && [info[@"signal"] intValue]==3001,
          @"72k server clamp did not maintain >=50k bitrate and switch cleanly to VOIP/VOICE mode");

    [audio setBandwidthLimit:55800];
    [audio capture:loud];
    info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"bitrate"] unsignedIntValue]>=36000,@"High quality (96k/20ms) collapsed under 55.8k server bandwidth limit");

    [audio setBandwidthLimit:0];
    settings.enablePreprocessor=YES;
    [audio updateAudioSettings:&settings];
    info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"bitrate"] unsignedIntValue]==96000 && [info[@"application"] intValue]==2048 && [info[@"signal"] intValue]==3001,
          @"Voice Processing mode at 96k did not stay in VOIP/VOICE mode");

    settings.enablePreprocessor=NO;
    [audio updateAudioSettings:&settings];
    [audio setNetworkPacketLossPercent:8];
    info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"packetLossPerc"] intValue]==8,@"8% network loss did not propagate to dynamic Opus FEC");
    [audio setNetworkPacketLossPercent:25];
    info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"packetLossPerc"] intValue]==15,@"25% network loss did not clamp dynamic Opus FEC to 15%");
    [audio setNetworkPacketLossPercent:1];
    info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"packetLossPerc"] intValue]==2,@"1% network loss did not floor active dynamic Opus FEC to 2%");
    [audio setNetworkPacketLossPercent:0];
    info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"packetLossPerc"] intValue]==0,@"0% network loss did not return Opus FEC overhead to 0%");

    settings.quality=24000; settings.audioPerPacket=4;
    [audio updateAudioSettings:&settings];
    [audio setNetworkPacketLossPercent:6];
    info=[audio copyAudioEncoderDebugInfo];
    Check([info[@"bitrate"] unsignedIntValue]==24000 && [info[@"packetLossPerc"] intValue]==6 &&
          [info[@"application"] intValue]==2048 && [info[@"signal"] intValue]==3001,
          @"Low preset (24k/40ms) did not support dynamic FEC and VOIP/VOICE mode");
    [audio setNetworkPacketLossPercent:0];
    [audio setBandwidthLimit:0];
    [audio stop]; Wait(^BOOL{return ![audio isChangingEngine];});

    // 2. VAD 40 ms pre-roll preserves word onsets without losing monotonic sequences
    MLAudio *vadAudio=[NSClassFromString(@"MLAudio") new];
    MLTestCaptureConnection *vadConn=[MLTestCaptureConnection new];
    MLAudioSettings vadSettings; [vadAudio readAudioSettings:&vadSettings];
    vadSettings.transmitType=MLTransmitTypeVAD; vadSettings.vadKind=MLVADKindAmplitude;
    vadSettings.vadMin=0.40f; vadSettings.vadMax=0.60f; vadSettings.audioPerPacket=2; vadSettings.enablePreprocessor=NO; vadSettings.micBoost=1.0f;
    [vadAudio updateAudioSettings:&vadSettings];
    [vadAudio setMainConnectionForAudio:(MLConnection *)vadConn]; [vadAudio copyAudioOutputMixerDebugInfo];
    [vadAudio setValue:format forKey:@"_format"]; [vadAudio prepareEncoderWithSettings:vadSettings];
    [vadAudio capture:quiet];
    [vadAudio capture:quiet];
    Check(vadConn.frames.count==0,@"Sub-threshold quiet frames triggered premature VAD transmission");
    [vadAudio capture:loud];
    Check(vadConn.frames.count==3,@"VAD did not flush the 40ms (2-packet) pre-roll word onset when speech crossed threshold");
    Check([vadConn.sequences isEqualToArray:@[@0, @2, @4]],@"VAD pre-roll sequence numbers are not strictly monotonic");
    [vadAudio stop]; Wait(^BOOL{return ![vadAudio isChangingEngine];});

    // 3. Bluetooth A2DP default vs opt-in HFP
    session=[MLTestSession new];
    MLAudio *btAudio=[lifecycleTestClass new];
    MLAudioSettings btSettings; [btAudio readAudioSettings:&btSettings];
    Check(!btSettings.preferBluetoothHFP,@"Bluetooth HFP should default to NO so A2DP Hi-Fi playback stays active");
    [btAudio start]; FinishActivation(YES); Wait(^BOOL{return btAudio.isRunning;});
    Check((session.options & AVAudioSessionCategoryOptionAllowBluetoothA2DP) && !(session.options & AVAudioSessionCategoryOptionAllowBluetoothHFP),
          @"Default session forced Bluetooth HFP instead of Hi-Fi A2DP");
    btSettings.preferBluetoothHFP=YES;
    [btAudio updateAudioSettings:&btSettings];
    FinishDeactivation(); FinishActivation(YES); Wait(^BOOL{return btAudio.isRunning;});
    Check((session.options & AVAudioSessionCategoryOptionAllowBluetoothHFP) && !(session.options & AVAudioSessionCategoryOptionAllowBluetoothA2DP),
          @"Bluetooth HFP toggle did not switch audio session options");
    Cleanup(btAudio);

    // 4. Real-time AVAudioSinkNode attachment & teardown + 44.1kHz multi-channel converter configuration & channel-0 isolation
    Class base=NSClassFromString(@"MLAudio");
    Class sinkTest=objc_allocateClassPair(base,"MLSinkNodeTestAudio",0);
    class_addMethod(sinkTest,@selector(makeAudioEngine),(IMP)MakeSinkTestEngine,method_getTypeEncoding(class_getInstanceMethod(base,@selector(makeAudioEngine))));
    objc_registerClassPair(sinkTest);
    MLAudio *sinkAudio=[sinkTest new];
    MLAudioSettings sinkSettings; [sinkAudio readAudioSettings:&sinkSettings];
    sinkSettings.enablePreprocessor=NO;
    sinkSettings.transmitType=MLTransmitTypeContinuous;
    [sinkAudio updateAudioSettings:&sinkSettings];
    AVAudioFormat *stereo44k=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:44100 channels:2 interleaved:NO];
    testInputFormat=stereo44k;
    [sinkAudio setValue:@YES forKey:@"_wantRunning"];
    [sinkAudio prepareEngineWithSettings:sinkSettings];
    Wait(^BOOL{return sinkAudio.isRunning;});
    MLSinkTestEngine *sinkEngine=[sinkAudio valueForKey:@"_engine"];
    Check(sinkEngine.attachedNodes.count==1 && [sinkEngine.attachedNodes.firstObject isKindOfClass:AVAudioSinkNode.class] && sinkEngine.inputNode.tap==nil,
          @"Audio engine fell back to installTapOnBus instead of attaching real-time AVAudioSinkNode");
    AVAudioConverter *sinkConv=[sinkAudio valueForKey:@"_converter"];
    Check(sinkConv && !sinkConv.downmix && [sinkConv.channelMap isEqualToArray:@[@0]] &&
          (!sinkConv.sampleRateConverterAlgorithm || [sinkConv.sampleRateConverterAlgorithm isEqualToString:AVSampleRateConverterAlgorithm_Normal]),
          @"Resampling converter used downmix or non-realtime mastering algorithm");
    AVAudioPCMBuffer *stereoNoise=[[AVAudioPCMBuffer alloc] initWithPCMFormat:stereo44k frameCapacity:882];
    stereoNoise.frameLength=882;
    for (UInt32 i=0;i<882;++i) {
        stereoNoise.floatChannelData[0][i]=0.0f;
        stereoNoise.floatChannelData[1][i]=0.8f*sinf(2.f*(float)M_PI*2500.f*i/44100.f);
    }
    [sinkAudio setValue:@YES forKey:@"_captureNeeded"];
    [sinkAudio capture:stereoNoise];
    Check(sinkAudio.peakCleanMic<-50.f,
          @"44.1kHz multi-channel converter leaked auxiliary channel 1 noise into channel 0");
    [sinkAudio stop];
    Wait(^BOOL{return ![sinkAudio isChangingEngine];});
    Check(sinkEngine.detachedNodes==1 && [sinkAudio valueForKey:@"_captureSink"]==nil,
          @"Stopping audio engine did not detach and clear AVAudioSinkNode");
    testInputFormat=nil;
    Record(@"studio libopus Fullband/FEC/bitrate clamp, 40ms VAD pre-roll, Bluetooth A2DP default, real-time AVAudioSinkNode, and channel-0 Normal SRC");

    // 5. iOS 18.2+ Hardware Wide-Band Echo Cancellation in Original Sound & VoiceChat VPIO modes
    session=[MLTestSession new];
    session.echoCancelledInputAvailable=YES;
    MLAudio *aecAudio=[lifecycleTestClass new];
    MLAudioSettings aecSettings; [aecAudio readAudioSettings:&aecSettings];
    aecSettings.enablePreprocessor=NO; aecSettings.preferReceiverOverSpeaker=NO;
    [aecAudio updateAudioSettings:&aecSettings];
    [aecAudio start]; FinishActivation(YES); Wait(^BOOL{return aecAudio.isRunning;});
    Check(session.prefersEchoCancelledInput && [session.mode isEqual:AVAudioSessionModeDefault] &&
          !(session.options & AVAudioSessionCategoryOptionMixWithOthers) && [aecAudio isHardwareEchoCancellationActive],
          @"Original Sound did not enable isolated hardware echo-cancelled input cleanly");
    aecSettings.enablePreprocessor=YES;
    [aecAudio updateAudioSettings:&aecSettings];
    FinishDeactivation(); FinishActivation(YES); Wait(^BOOL{return aecAudio.isRunning;});
    Check(!session.prefersEchoCancelledInput && [session.mode isEqual:AVAudioSessionModeVoiceChat] &&
          (session.options & AVAudioSessionCategoryOptionMixWithOthers) && ![aecAudio isHardwareEchoCancellationActive],
          @"Speakerphone Voice Processing did not switch to VoiceChat mode and clear hardware AEC state");
    aecSettings.preferReceiverOverSpeaker=YES;
    [aecAudio updateAudioSettings:&aecSettings];
    FinishDeactivation(); FinishActivation(YES); Wait(^BOOL{return aecAudio.isRunning;});
    Check([session.mode isEqual:AVAudioSessionModeVoiceChat] && ![aecAudio isHardwareEchoCancellationActive],
          @"Receiver Voice Processing did not switch to VoiceChat earpiece mode");

    // 6. Sync AVAudioInputNode.voiceProcessingInputMuted with local mute (keeping metering active)
    MLTestEngine *vpEngine=[aecAudio valueForKey:@"_engine"];
    vpEngine.inputNode.voiceProcessingEnabled=YES;
    [aecAudio setLocalMuted:YES deafened:NO];
    [aecAudio copyAudioOutputMixerDebugInfo];
    Check(vpEngine.inputNode.isVoiceProcessingInputMuted,
          @"Local mute did not mute VoiceProcessingIO uplink so AGC stays quiet");
    [aecAudio beginMetering];
    [aecAudio copyAudioOutputMixerDebugInfo];
    Check(!vpEngine.inputNode.isVoiceProcessingInputMuted,
          @"Active voice calibration metering kept VoiceProcessingIO uplink muted");
    [aecAudio endMetering];
    [aecAudio copyAudioOutputMixerDebugInfo];
    Check(vpEngine.inputNode.isVoiceProcessingInputMuted,
          @"Ending calibration metering did not restore VoiceProcessingIO uplink mute");
    [aecAudio setLocalMuted:NO deafened:NO];
    [aecAudio copyAudioOutputMixerDebugInfo];
    Check(!vpEngine.inputNode.isVoiceProcessingInputMuted,
          @"Unmuting did not restore VoiceProcessingIO uplink");
    Cleanup(aecAudio);
    Record(@"iOS 18.2+ hardware wideband echo cancellation and VPIO uplink mute synchronization");

    // 7. SNR VAD -55 dBFS absolute floor gate prevents silent room flutter from opening mic
    MLAudio *snrFloorAudio=[NSClassFromString(@"MLAudio") new];
    MLTestCaptureConnection *snrConn=[MLTestCaptureConnection new];
    MLAudioSettings snrSettings; [snrFloorAudio readAudioSettings:&snrSettings];
    snrSettings.enablePreprocessor=YES; snrSettings.vadKind=MLVADKindSignalToNoise; snrSettings.transmitType=MLTransmitTypeVAD;
    snrSettings.vadMin=0.20f; snrSettings.vadMax=0.35f; snrSettings.audioPerPacket=2;
    [snrFloorAudio updateAudioSettings:&snrSettings];
    [snrFloorAudio setMainConnectionForAudio:(MLConnection *)snrConn]; [snrFloorAudio copyAudioOutputMixerDebugInfo];
    [snrFloorAudio setValue:format forKey:@"_format"]; [snrFloorAudio prepareEncoderWithSettings:snrSettings];
    AVAudioPCMBuffer *snrBuf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960];
    snrBuf.frameLength=960;
    uint32_t snrRng=123;
    for (NSUInteger f=0;f<40;++f) {
        for (UInt32 i=0;i<960;++i) { snrRng=snrRng*1664525u+1013904223u; snrBuf.floatChannelData[0][i]=((int32_t)snrRng/(float)INT32_MAX)*0.0001f; }
        [snrFloorAudio capture:snrBuf];
    }
    for (NSUInteger f=0;f<10;++f) {
        for (UInt32 i=0;i<960;++i) { snrRng=snrRng*1664525u+1013904223u; snrBuf.floatChannelData[0][i]=((int32_t)snrRng/(float)INT32_MAX)*0.0004f; }
        [snrFloorAudio capture:snrBuf];
    }
    Check(snrFloorAudio.speechProbablity==0.f && snrConn.frames.count==0,
          @"Quiet room noise below -55 dBFS triggered SNR VAD transmission");
    for (NSUInteger f=0;f<10;++f) {
        for (UInt32 i=0;i<960;++i) snrBuf.floatChannelData[0][i]=0.2f*sinf(2.f*(float)M_PI*200.f*i/48000.f)+0.1f*sinf(2.f*(float)M_PI*600.f*i/48000.f);
        [snrFloorAudio capture:snrBuf];
    }
    Check(snrFloorAudio.speechProbablity>0.5f && snrConn.frames.count>0,
          @"Normal speech above -55 dBFS failed to open SNR VAD");
    [snrFloorAudio stop]; Wait(^BOOL{return ![snrFloorAudio isChangingEngine];});
    Record(@"SNR VAD -55 dBFS floor gate ignores silent noise flutter while opening for speech");

    // 8. Bluetooth headphones preserve Hi-Fi A2DP output + iPhone mic unless HFP is opted in, with hot-plug switching
    session=[MLTestSession new];
    MLTestPort *builtInMic=[MLTestPort new]; builtInMic.portType=AVAudioSessionPortBuiltInMic;
    MLTestPort *btA2DPOut=[MLTestPort new]; btA2DPOut.portType=AVAudioSessionPortBluetoothA2DP;
    MLTestPort *btHFPOut=[MLTestPort new]; btHFPOut.portType=AVAudioSessionPortBluetoothHFP;
    MLTestPort *speakerOut=[MLTestPort new]; speakerOut.portType=AVAudioSessionPortBuiltInSpeaker;
    MLTestRoute *btRoute=[MLTestRoute new]; btRoute.inputs=@[builtInMic]; btRoute.outputs=@[btA2DPOut];
    session.availableInputs=@[builtInMic];
    session.currentRoute=btRoute;

    MLAudio *btSplit=[lifecycleTestClass new];
    MLAudioSettings btSplitSettings; [btSplit readAudioSettings:&btSplitSettings];
    btSplitSettings.enablePreprocessor=YES; btSplitSettings.preferBluetoothHFP=NO; btSplitSettings.preferReceiverOverSpeaker=NO;
    [btSplit updateAudioSettings:&btSplitSettings];
    [btSplit start]; FinishActivation(YES); Wait(^BOOL{return btSplit.isRunning;});
    Check([session.mode isEqual:AVAudioSessionModeDefault] &&
          (session.options & AVAudioSessionCategoryOptionAllowBluetoothA2DP) &&
          !(session.options & AVAudioSessionCategoryOptionAllowBluetoothHFP) &&
          session.preferredInput==builtInMic,
          @"Bluetooth headphones forced HFP VoiceChat instead of Hi-Fi A2DP + built-in mic split routing");
    MLTestVoiceInput *btInput=[MLTestVoiceInput new];
    Check([btSplit configureVoiceProcessingForInput:(AVAudioInputNode *)btInput settings:btSplitSettings error:nil] && !btInput.enabled,
          @"VPIO stayed enabled during Bluetooth A2DP split routing");

    btSplitSettings.preferBluetoothHFP=YES;
    [btSplit updateAudioSettings:&btSplitSettings];
    FinishDeactivation(); FinishActivation(YES); Wait(^BOOL{return btSplit.isRunning;});
    Check([session.mode isEqual:AVAudioSessionModeVoiceChat] &&
          (session.options & AVAudioSessionCategoryOptionAllowBluetoothHFP) &&
          session.preferredInput==nil,
          @"Opting into Bluetooth Microphone did not switch back to VoiceChat HFP mode");

    btSplitSettings.preferBluetoothHFP=NO;
    [btSplit updateAudioSettings:&btSplitSettings];
    FinishDeactivation(); FinishActivation(YES); Wait(^BOOL{return btSplit.isRunning;});
    Check([session.mode isEqual:AVAudioSessionModeDefault] && session.preferredInput==builtInMic,
          @"Disabling Bluetooth Microphone did not restore A2DP split routing");

    // Simulate unplugging Bluetooth headphones -> automatically switches back to VoiceChat VPIO
    btRoute.outputs=@[speakerOut];
    [btSplit routeChanged:[NSNotification notificationWithName:AVAudioSessionRouteChangeNotification object:nil userInfo:@{AVAudioSessionRouteChangeReasonKey:@(AVAudioSessionRouteChangeReasonOldDeviceUnavailable)}]];
    FinishDeactivation(); FinishActivation(YES); Wait(^BOOL{return btSplit.isRunning;});
    Check([session.mode isEqual:AVAudioSessionModeVoiceChat] && session.preferredInput==nil,
          @"Disconnecting Bluetooth headphones did not restore speakerphone VoiceChat mode");

    // Simulate connecting Bluetooth headphones while already in call -> automatically switches to A2DP split routing
    btRoute.outputs=@[btHFPOut];
    [btSplit routeChanged:[NSNotification notificationWithName:AVAudioSessionRouteChangeNotification object:nil userInfo:@{AVAudioSessionRouteChangeReasonKey:@(AVAudioSessionRouteChangeReasonNewDeviceAvailable)}]];
    FinishDeactivation(); FinishActivation(YES); Wait(^BOOL{return btSplit.isRunning;});
    Check([session.mode isEqual:AVAudioSessionModeDefault] &&
          (session.options & AVAudioSessionCategoryOptionAllowBluetoothA2DP) &&
          !(session.options & AVAudioSessionCategoryOptionAllowBluetoothHFP) &&
          session.preferredInput==builtInMic,
          @"Hot-plugging Bluetooth headphones did not switch from VoiceChat HFP into Hi-Fi A2DP + built-in mic");
    Cleanup(btSplit);
    Record(@"Bluetooth headphones preserve Hi-Fi A2DP + built-in mic with VoiceChat/HFP hot-plug transitions");

    // 9. Anti-pop protection: soft-knee capture limiter, Bluetooth A2DP 80 Hz HPF,
    // DataRendered scheduling (no 180 ms reset loop), 30 ms preroll cushion, and terminator fade transitions
    MLAudio *limitAudio=[NSClassFromString(@"MLAudio") new];
    MLAudioSettings limitSettings; [limitAudio readAudioSettings:&limitSettings];
    limitSettings.enablePreprocessor=NO; limitSettings.transmitType=MLTransmitTypeVAD;
    limitSettings.vadKind=MLVADKindAmplitude; limitSettings.micBoost=1.0f; limitSettings.audioPerPacket=2;
    [limitAudio updateAudioSettings:&limitSettings];
    [limitAudio setValue:format forKey:@"_format"];
    [limitAudio prepareEncoderWithSettings:limitSettings];
    AVAudioPCMBuffer *midBuf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960];
    midBuf.frameLength=960;
    for (UInt32 i=0;i<960;++i) midBuf.floatChannelData[0][i]=0.5f;
    [limitAudio capture:midBuf];
    Check(fabsf(limitAudio.peakCleanMic - 20.f*log10f(0.5f)) < 0.05f,
          @"Soft-knee limiter altered sub-threshold capture levels below 0.85");
    AVAudioPCMBuffer *clipBuf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960];
    clipBuf.frameLength=960;
    for (UInt32 i=0;i<960;++i) clipBuf.floatChannelData[0][i]=(i % 2 == 0) ? 1.8f : -2.5f;
    [limitAudio capture:clipBuf];
    Check(limitAudio.peakCleanMic > 20.f*log10f(0.95f) && limitAudio.peakCleanMic < 20.f*log10f(0.991f),
          @"Soft-knee limiter failed to compress overdrive peaks below hard clipping (1.0)");
    [limitAudio stop]; Wait(^BOOL{return ![limitAudio isChangingEngine];});

    MLAudio *hpfAudio=[NSClassFromString(@"MLAudio") new];
    MLAudioSettings hpfSettings; [hpfAudio readAudioSettings:&hpfSettings];
    hpfSettings.enablePreprocessor=YES; hpfSettings.transmitType=MLTransmitTypeVAD;
    hpfSettings.vadKind=MLVADKindAmplitude; hpfSettings.audioPerPacket=2;
    [hpfAudio updateAudioSettings:&hpfSettings];
    [hpfAudio setValue:format forKey:@"_format"];
    [hpfAudio prepareEncoderWithSettings:hpfSettings];
    Ivar bypassIvar=class_getInstanceVariable(NSClassFromString(@"MLAudio"),"_bluetoothA2DPBypass");
    auto bypassFlag=reinterpret_cast<std::atomic_bool *>(reinterpret_cast<uint8_t *>((__bridge void *)hpfAudio)+ivar_getOffset(bypassIvar));
    bypassFlag->store(true);
    AVAudioPCMBuffer *plosiveBuf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960];
    plosiveBuf.frameLength=960;
    for (int f=0;f<8;++f) {
        for (UInt32 i=0;i<960;++i) plosiveBuf.floatChannelData[0][i]=0.8f*sinf(2.f*(float)M_PI*25.f*(float)(f*960+i)/48000.f);
        [hpfAudio capture:plosiveBuf];
    }
    Check(hpfAudio.peakCleanMic < -17.f,
          @"Bluetooth A2DP 80 Hz high-pass filter did not attenuate 25 Hz plosive rumble by >15 dB");
    for (int f=0;f<4;++f) {
        for (UInt32 i=0;i<960;++i) plosiveBuf.floatChannelData[0][i]=0.25f*sinf(2.f*(float)M_PI*1000.f*(float)(f*960+i)/48000.f);
        [hpfAudio capture:plosiveBuf];
    }
    Check(fabsf(hpfAudio.peakCleanMic - 20.f*log10f(0.25f)) < 0.5f,
          @"Bluetooth A2DP 80 Hz high-pass filter over-attenuated 1 kHz speech");
    [hpfAudio stop]; Wait(^BOOL{return ![hpfAudio isChangingEngine];});

    // Generate valid 48 kHz Opus packets via MLAudio encoder, then drive playOpusFrame directly.
    MLAudio *srcAudio=[NSClassFromString(@"MLAudio") new];
    MLTestCaptureConnection *srcConn=[MLTestCaptureConnection new];
    MLAudioSettings srcSettings; [srcAudio readAudioSettings:&srcSettings];
    srcSettings.transmitType=MLTransmitTypeContinuous; srcSettings.enablePreprocessor=NO;
    srcSettings.quality=96000; srcSettings.audioPerPacket=2;
    [srcAudio updateAudioSettings:&srcSettings];
    [srcAudio setMainConnectionForAudio:(MLConnection *)srcConn]; [srcAudio copyAudioOutputMixerDebugInfo];
    [srcAudio setValue:format forKey:@"_format"]; [srcAudio prepareEncoderWithSettings:srcSettings];
    AVAudioPCMBuffer *toneBuf=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:960];
    toneBuf.frameLength=960;
    for (int p=0;p<12;++p) {
        for (UInt32 i=0;i<960;++i) toneBuf.floatChannelData[0][i]=0.5f*sinf(2.f*(float)M_PI*440.f*(float)(p*960+i)/48000.f);
        [srcAudio capture:toneBuf];
    }
    Check(srcConn.frames.count==12,@"Test Opus encoder fixture did not produce 12 packets");
    [srcAudio stop]; Wait(^BOOL{return ![srcAudio isChangingEngine];});

    MLAudio *playAudio=[NSClassFromString(@"MLAudio") new];
    [playAudio setValue:format forKey:@"_format"];
    id pb=[NSClassFromString(@"MLPlayback") new];
    MLTestPlaybackPlayer *mockPlayer=[MLTestPlaybackPlayer new];
    [pb setValue:mockPlayer forKey:@"player"];
    [playAudio valueForKey:@"_players"][@7]=pb;
    for (int p=0;p<10;++p) {
        [playAudio playOpusFrame:srcConn.frames[(NSUInteger)p] session:7 sequence:(uint64_t)(p*2) terminator:NO];
    }
    // Expect 1 preroll buffer (1920 frames) + 10 decoded 20 ms buffers (960 frames) = 11 total scheduled.
    Check(mockPlayer.callbackTypes.count==11 && mockPlayer.stopCount==0,
          @"Continuous 240ms playback unexpectedly triggered stop/reset loop or dropped buffers");
    for (NSNumber *cbType in mockPlayer.callbackTypes) {
        Check(cbType.integerValue==AVAudioPlayerNodeCompletionDataRendered,
              @"Playback scheduling did not use AVAudioPlayerNodeCompletionDataRendered");
    }
    Check(mockPlayer.frameLengths.firstObject.unsignedIntValue==1920 &&
          fabsf(mockPlayer.firstSamples.firstObject.floatValue)<1e-6f &&
          fabsf(mockPlayer.lastSamples.firstObject.floatValue)<1e-6f,
          @"Idle playout did not prepend a 40ms (2-quantum) zero-filled preroll cushion");
    Check(fabsf(mockPlayer.firstSamples[1].floatValue)<0.05f,
          @"Utterance start did not apply a smooth cosine fade-in");

    // Empty terminator closes utterance with ramp-to-zero tail and avoids bogus PLC on resumed packet after short gap.
    [playAudio playOpusFrame:[NSData data] session:7 sequence:20 terminator:YES];
    Check(mockPlayer.frameLengths.count==12 && mockPlayer.frameLengths.lastObject.unsignedIntValue==240 &&
          fabsf(mockPlayer.lastSamples.lastObject.floatValue)<0.05f,
          @"Empty terminator did not append a smooth fade-out tail to zero");
    NSUInteger countBeforeResume=mockPlayer.frameLengths.count;
    [playAudio playOpusFrame:srcConn.frames[10] session:7 sequence:26 terminator:NO];
    Check(mockPlayer.frameLengths.count==countBeforeResume+1,
          @"Resuming speech after terminator triggered bogus PLC buffers or re-triggered preroll");
    Check(fabsf(mockPlayer.firstSamples.lastObject.floatValue)<0.05f,
          @"Resumed utterance after terminator did not fade in smoothly");

    // Cross-ramp continuity: a sequence jump (>10 ticks) while audio is still queued must
    // blend smoothly from the previous buffer's lastSample rather than snapping to 0.0f.
    float prevEndSample=mockPlayer.lastSamples.lastObject.floatValue;
    Check(fabsf(prevEndSample)>0.02f, @"Expected non-zero end sample before mid-stream sequence jump");
    [playAudio playOpusFrame:srcConn.frames[11] session:7 sequence:50 terminator:NO];
    Check(fabsf(mockPlayer.firstSamples.lastObject.floatValue - prevEndSample)<0.05f,
          @"Sequence jump while queued snapped to 0 instead of cross-ramping from lastSample");

    // Underrun recovery when DataRendered callbacks lag behind real-time mixer consumption:
    // once wall-clock playoutEndUptime expires, the next packet must re-insert preroll and fade in from 0.
    Ivar endUptimeIvar=class_getInstanceVariable(NSClassFromString(@"MLPlayback"),"playoutEndUptime");
    double *endUptimePtr=reinterpret_cast<double *>(reinterpret_cast<uint8_t *>((__bridge void *)pb)+ivar_getOffset(endUptimeIvar));
    *endUptimePtr=NSProcessInfo.processInfo.systemUptime - 0.010;
    NSUInteger countBeforeUnderrunRecovery=mockPlayer.frameLengths.count;
    [playAudio playOpusFrame:srcConn.frames[5] session:7 sequence:52 terminator:NO];
    Check(mockPlayer.frameLengths.count==countBeforeUnderrunRecovery+2 &&
          mockPlayer.frameLengths[countBeforeUnderrunRecovery].unsignedIntValue==1920 &&
          fabsf(mockPlayer.firstSamples.lastObject.floatValue)<0.05f,
          @"Late second packet after mixer underrun failed to re-insert preroll and fade in cleanly");
    [playAudio stop]; Wait(^BOOL{return ![playAudio isChangingEngine];});
    Record(@"anti-pop soft limiter, Bluetooth A2DP 80 Hz HPF, DataRendered preroll, and click-free terminator transitions");

    // 10. libopus rejects OPUS_SET_APPLICATION after the first frame; the switch must be
    // retried after the next utterance reset instead of being recorded as applied.
    MLAudio *appAudio=[NSClassFromString(@"MLAudio") new];
    MLTestCaptureConnection *appConn=[MLTestCaptureConnection new];
    MLAudioSettings appSettings; [appAudio readAudioSettings:&appSettings];
    appSettings.quality=96000; appSettings.audioPerPacket=2; appSettings.enablePreprocessor=NO;
    appSettings.opusForceCELTMode=NO; appSettings.transmitType=MLTransmitTypeContinuous;
    [appAudio updateAudioSettings:&appSettings];
    [appAudio setMainConnectionForAudio:(MLConnection *)appConn]; [appAudio copyAudioOutputMixerDebugInfo];
    [appAudio setValue:format forKey:@"_format"]; [appAudio prepareEncoderWithSettings:appSettings];
    [appAudio capture:loud];
    Check([[appAudio copyAudioEncoderDebugInfo][@"application"] intValue]==2049,@"Original Sound 96k did not start in Opus AUDIO mode");
    [appAudio setBandwidthLimit:72000];
    [appAudio capture:loud];
    Check([[appAudio valueForKey:@"_appliedApplication"] intValue]==[[appAudio copyAudioEncoderDebugInfo][@"application"] intValue],
          @"Encoder bookkeeping recorded an Opus application switch that libopus rejected mid-stream");
    [appAudio setLocalMuted:YES deafened:NO]; [appAudio copyAudioOutputMixerDebugInfo];
    [appAudio setLocalMuted:NO deafened:NO]; [appAudio copyAudioOutputMixerDebugInfo];
    [appAudio capture:loud];
    Check([[appAudio copyAudioEncoderDebugInfo][@"application"] intValue]==2048,
          @"Server bandwidth clamp never switched Opus to VOIP after the utterance-boundary reset");
    [appAudio stop]; Wait(^BOOL{return ![appAudio isChangingEngine];});
    Record(@"Opus application switches deferred to the next encoder reset instead of being silently lost");

    // 11. Stereo 2-channel Opus music decoding, per-user 0%-200% volume with soft limiting,
    // 3D positional audio state, and native muted-speech reminder notification with debounce.
    mumble::Opus::Encoder stereoEnc(2);
    Check(stereoEnc.init(48000, mumble::Opus::Encoder::Preset::Audio) == mumble::Code::Success,@"Failed to create 2-channel test Opus encoder");
    NSMutableArray<NSData *> *stereoFrames=[NSMutableArray array];
    float interleaved[960*2]; std::byte encoded[4000];
    for (int p=0;p<6;++p) {
        for (int i=0;i<960;++i) {
            float t=(float)(p*960+i)/48000.f;
            interleaved[i*2]=0.45f*sinf(2.f*(float)M_PI*440.f*t);
            interleaved[i*2+1]=-0.25f*cosf(2.f*(float)M_PI*880.f*t);
        }
        auto packet=stereoEnc(mumble::BufView(encoded,sizeof(encoded)),mumble::Opus::FloatViewConst(interleaved,960*2));
        Check(!packet.empty(),@"Failed to encode stereo Opus test frame");
        [stereoFrames addObject:[NSData dataWithBytes:packet.data() length:packet.size()]];
    }

    MLAudio *spAudio=[NSClassFromString(@"MLAudio") new];
    MLConnection *spConn=[MLConnection new];
    [spAudio setMainConnectionForAudio:spConn]; [spAudio copyAudioOutputMixerDebugInfo];
    [spAudio setValue:format forKey:@"_format"];
    id spPB=[NSClassFromString(@"MLPlayback") new];
    MLTestPlaybackPlayer *spPlayer=[MLTestPlaybackPlayer new];
    [spPB setValue:spPlayer forKey:@"player"];
    [spAudio valueForKey:@"_players"][@8]=spPB;
    for (NSUInteger p=0;p<4;++p) [spAudio playOpusFrame:stereoFrames[p] session:8 sequence:p*2 terminator:NO];
    Check(spPlayer.channelCounts.lastObject.unsignedIntValue==2 &&
          spPlayer.peakCh0.lastObject.floatValue>0.2f &&
          spPlayer.peakCh1.lastObject.floatValue>0.1f &&
          spPlayer.maxChannelDiff.lastObject.floatValue>0.2f,
          @"Stereo Opus packets did not decode into distinct 2-channel L/R buffers");

    // Per-user volume 0%-200% (soft-limited) and 3D positional audio update
    [spAudio setUserVolume:0.5f session:8 connection:spConn];
    [spAudio setUserPositionX:1.5f y:0.2f z:3.0f active:YES session:8 connection:spConn];
    [spAudio playOpusFrame:stereoFrames[4] session:8 sequence:8 terminator:NO];
    float halfPeak=spPlayer.peakCh0.lastObject.floatValue;
    [spAudio setUserVolume:2.0f session:8 connection:spConn];
    [spAudio playOpusFrame:stereoFrames[5] session:8 sequence:10 terminator:NO];
    float boostPeak=spPlayer.peakCh0.lastObject.floatValue;
    Check(halfPeak<0.30f && boostPeak>halfPeak*2.0f && boostPeak<0.995f,
          @"Per-user 0%-200% volume scaling or soft limiter failed");

    // Auto-switch back to mono when a 1-channel Opus packet arrives
    [spAudio playOpusFrame:srcConn.frames[0] session:8 sequence:12 terminator:NO];
    Check(spPlayer.channelCounts.lastObject.unsignedIntValue==1,@"Playback failed to switch back to 1-channel mono Opus");

    // Native muted speech activity listener registration, notification & debounce reset
    MLTestVoiceInput *muteInput=[MLTestVoiceInput new];
    MLAudioSettings vpioSettings; [spAudio readAudioSettings:&vpioSettings];
    vpioSettings.enablePreprocessor=YES;
    Check([spAudio configureVoiceProcessingForInput:(AVAudioInputNode *)muteInput settings:vpioSettings error:nil] && muteInput.mutedSpeechListener!=nil,
          @"Voice processing setup did not register native muted speech activity listener");
    __block NSUInteger mutedSpeechNotices=0;
    id noticeTok=[NSNotificationCenter.defaultCenter addObserverForName:MLAudioMutedSpeechDetectedNotification object:spAudio queue:nil usingBlock:^(NSNotification *n){ ++mutedSpeechNotices; }];
    Ivar runIvar=class_getInstanceVariable(MLAudio.class,"_running");
    reinterpret_cast<std::atomic_bool *>(reinterpret_cast<uint8_t *>((__bridge void *)spAudio)+ivar_getOffset(runIvar))->store(true);
    [spAudio setLocalMuted:YES deafened:NO];
    muteInput.mutedSpeechListener(AVAudioVoiceProcessingSpeechActivityStarted);
    muteInput.mutedSpeechListener(AVAudioVoiceProcessingSpeechActivityStarted); // Debounced within 15s
    Wait(^BOOL{return mutedSpeechNotices==1;});
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    Check(mutedSpeechNotices==1,@"Muted speech reminder fired multiple times within debounce window");
    [spAudio setLocalMuted:NO deafened:NO];
    [spAudio setLocalMuted:YES deafened:NO];
    muteInput.mutedSpeechListener(AVAudioVoiceProcessingSpeechActivityStarted); // Re-armed after unmute/re-mute
    Wait(^BOOL{return mutedSpeechNotices==2;});
    [NSNotificationCenter.defaultCenter removeObserver:noticeTok];
    reinterpret_cast<std::atomic_bool *>(reinterpret_cast<uint8_t *>((__bridge void *)spAudio)+ivar_getOffset(runIvar))->store(false);
    [spAudio stop]; Wait(^BOOL{return ![spAudio isChangingEngine];});
    Record(@"stereo Opus decoding, per-user 0%-200% volume, 3D positional audio, and native muted speech detection");
}
static void SpeakingIndicatorTests(void) {
    MLServerModel *model=[[MLServerModel alloc] initWithConnection:nil];
    MLUser *user=[MLUser new]; user.session=2;
    [(NSMutableDictionary *)[model valueForKey:@"_users"] setObject:user forKey:@2];
    [model setTalkState:MLTalkStateTalking forSession:2];
    Check(user.talkState==MLTalkStateTalking,@"Local speech did not light its indicator immediately");
    [model setTalkState:MLTalkStatePassive forSession:2];
    [model setValue:user forKey:@"_connectedUser"];
    MLAudioSettings original, ptt; [MLAudio.sharedAudio readAudioSettings:&original]; ptt=original; ptt.transmitType=MLTransmitTypeToggle;
    [MLAudio.sharedAudio updateAudioSettings:&ptt]; MLAudio.sharedAudio.forceTransmit=NO;
    id server=[[NSClassFromString(@"MUServerViewController") alloc] initWithServerModel:model];
    Check([server talkStateForUser:user]==MLTalkStateTalking && !MLAudio.sharedAudio.forceTransmit,@"PTT release bypassed the visual hold or delayed actual transmission release");
    [MLAudio.sharedAudio updateAudioSettings:&original];
    NSDate *pause=[NSDate dateWithTimeIntervalSinceNow:.15];
    while (pause.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    Check(user.talkState==MLTalkStateTalking,@"A brief local speech gap immediately cleared the indicator");
    [model setTalkState:MLTalkStateTalking forSession:2];
    pause=[NSDate dateWithTimeIntervalSinceNow:.2];
    while (pause.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    Check(user.talkState==MLTalkStateTalking,@"The previous pause timer cleared resumed speech");
    [model setTalkState:MLTalkStatePassive forSession:2];
    Wait(^BOOL { return user.talkState==MLTalkStatePassive; });
    [model receivedVoiceForSession:2 talkState:MLTalkStateTalking hasAudio:YES terminator:YES];
    Check(user.talkState==MLTalkStateTalking,@"A short remote utterance was never displayed");
    [model receivedVoiceForSession:2 talkState:MLTalkStateTalking hasAudio:NO terminator:YES];
    pause=[NSDate dateWithTimeIntervalSinceNow:.15];
    while (pause.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    Check(user.talkState==MLTalkStateTalking,@"Remote stop bypassed the speaking hold interval");
    [model receivedVoiceForSession:2 talkState:MLTalkStateShouting hasAudio:YES terminator:NO];
    pause=[NSDate dateWithTimeIntervalSinceNow:.2];
    while (pause.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    Check(user.talkState==MLTalkStateShouting,@"An old remote stop timer cleared resumed speech");
    [model receivedVoiceForSession:2 talkState:MLTalkStateShouting hasAudio:NO terminator:YES];
    Wait(^BOOL { return user.talkState==MLTalkStatePassive; });
    [model setTalkState:MLTalkStateTalking forSession:2]; user.selfMuted=YES;
    [model setTalkState:MLTalkStatePassive forSession:2];
    Check(user.talkState==MLTalkStatePassive,@"Mute left the speaking indicator active");
    user.selfMuted=NO;
    [model receivedVoiceForSession:2 talkState:MLTalkStateTalking hasAudio:YES terminator:NO];
    Wait(^BOOL { return user.talkState==MLTalkStatePassive; });
    [model setTalkState:MLTalkStateTalking forSession:2]; [model setTalkState:MLTalkStatePassive forSession:2];
    [model reset];
    Check(![model userWithSession:2] && ![(NSDictionary *)[model valueForKey:@"_talkTimers"] count],@"Disconnect retained speaking state or timers");
    Record(@"speaking starts immediately, bridges short pauses, clears after silence/mute and cancels on reset");
}
static dispatch_semaphore_t slowBuildEntered,slowBuildRelease;
static MLTestEngine *retiredBuildEngine;
static BOOL SlowEngineStart(id object,SEL command,MLAudioSettings settings){
    dispatch_semaphore_signal(slowBuildEntered);
    dispatch_semaphore_wait(slowBuildRelease,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC));
    BOOL ready=TestEngineStart(object,command,settings);retiredBuildEngine=[object valueForKey:@"_engine"];return ready;
}
static void NonBlockingEngineTests(Class test){
    session=[MLTestSession new];MLAudio *audio=[test new];NSUInteger before=engineStarts;
    dispatch_queue_t queue=(dispatch_queue_t)[audio valueForKey:@"_queue"];
    dispatch_semaphore_t entered=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
    dispatch_async(queue,^{dispatch_semaphore_signal(entered);dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC));});
    Check(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0,@"Busy audio queue fixture did not start");
    @try{
        [audio start];FinishActivation(YES);Wait(^BOOL{return [audio isChangingEngine] && ![audio isSessionTransitioning];});
        NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;[audio stop];[audio start];
        Check(NSProcessInfo.processInfo.systemUptime-start<.5,@"Stop/start waits for a busy audio queue on main");
        __block BOOL heartbeat=NO;dispatch_async(dispatch_get_main_queue(),^{heartbeat=YES;});Wait(^BOOL{return heartbeat;});
        Check(engineStarts==before && session.deactivation==nil,@"A pending graph is built or its session released before teardown");
        dispatch_semaphore_signal(release);FinishDeactivation();FinishActivation(YES);Wait(^BOOL{return audio.isRunning;});
        Check(engineStarts==before+1,@"Cancelled graph preparation builds a stale engine");Cleanup(audio);
    }@finally{dispatch_semaphore_signal(release);}
    Record(@"busy DSP cannot block main; cancelled preparation drains before session release and a fresh start");

    session=[MLTestSession new];audio=[test new];before=engineStarts;
    slowBuildEntered=dispatch_semaphore_create(0);slowBuildRelease=dispatch_semaphore_create(0);retiredBuildEngine=nil;
    Method build=class_getInstanceMethod(test,@selector(startEngineWithSettings:));IMP original=method_setImplementation(build,(IMP)SlowEngineStart);
    @try{
        [audio start];FinishActivation(YES);
        __block BOOL entered=NO;Wait(^BOOL{if(!entered)entered=dispatch_semaphore_wait(slowBuildEntered,DISPATCH_TIME_NOW)==0;return entered;});
        NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;[audio stop];[audio start];
        Check(NSProcessInfo.processInfo.systemUptime-start<.5 && !audio.isRunning,@"Stopping during engine construction blocks main or publishes a stale running state");
        method_setImplementation(build,original);dispatch_semaphore_signal(slowBuildRelease);
        FinishDeactivation();FinishActivation(YES);Wait(^BOOL{return audio.isRunning;});
        Check(engineStarts==before+2 && retiredBuildEngine && !retiredBuildEngine.running,@"Retired engine survives replacement or a stale startup becomes current");Cleanup(audio);
    }@finally{method_setImplementation(build,original);dispatch_semaphore_signal(slowBuildRelease);retiredBuildEngine=nil;}
    Record(@"stop during graph construction remains responsive, rejects stale completion and retires the old graph");
    session=[MLTestSession new];audio=[test new];before=engineStarts;startupFailuresRemaining=6;
    [audio start];
    diagnosticAudio=audio;
    for(NSUInteger attempt=0;attempt<6;++attempt){lifecycleStep=[NSString stringWithFormat:@"bounded startup attempt %lu (expected build %lu)",(unsigned long)attempt,(unsigned long)(before+attempt+1)];FinishActivation(YES);Wait(^BOOL{return engineStarts==before+attempt+1 && ![audio isChangingEngine];});}
    Check(!audio.isRunning && [audio valueForKey:@"_engineRetryTimer"]==nil,@"Failed hardware remains in an automatic retry loop");
    NSUInteger activations=session.activationCount;
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.6]];
    Check(session.activationCount==activations && engineStarts==before+6,@"Exhausted graph retries silently restart");
    lifecycleStep=@"explicit start after exhausted budget";
    [audio start];FinishActivation(YES);Wait(^BOOL{return audio.isRunning;});Cleanup(audio);lifecycleStep=nil;diagnosticAudio=nil;
    Record(@"exhausted graph retries stay stopped; a later explicit start gets a fresh bounded attempt");
}
static void ConfigurationReconciliationTests(Class test){
    session=[MLTestSession new];MLAudio *audio=[test new];[audio start];FinishActivation(YES);Wait(^BOOL{return audio.isRunning;});
    NSUInteger before=engineStarts,activations=session.activationCount;
    MLAudioSettings settings;[audio readAudioSettings:&settings];
    settings.volume=.5;settings.quality=72000;settings.audioPerPacket=4;settings.transmitType=MLTransmitTypeToggle;
    [audio updateAudioSettings:&settings];
    settings.preferReceiverOverSpeaker=YES;[audio updateAudioSettings:&settings];
    settings.preferReceiverOverSpeaker=NO;[audio updateAudioSettings:&settings];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.15]];
    Check(audio.isRunning && engineStarts==before && session.activationCount==activations,@"Live preferences or a cancelled configuration change rebuild the microphone");Cleanup(audio);
    Record(@"volume, bitrate, packet duration and transmission update live; coalesced changes avoid needless graph rebuilds");

    session=[MLTestSession new];audio=[test new];before=engineStarts;
    dispatch_queue_t queue=(dispatch_queue_t)[audio valueForKey:@"_queue"];
    dispatch_semaphore_t entered=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
    dispatch_async(queue,^{dispatch_semaphore_signal(entered);dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC));});
    Check(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0,@"Pending configuration fixture did not enter DSP");
    @try{
        [audio start];FinishActivation(YES);Wait(^BOOL{return [audio isChangingEngine] && ![audio isSessionTransitioning];});
        [audio readAudioSettings:&settings];settings.preferReceiverOverSpeaker=YES;[audio updateAudioSettings:&settings];
        dispatch_semaphore_signal(release);FinishDeactivation();
        Check(!audio.isRunning,@"A graph using obsolete preferences becomes running");
        FinishActivation(YES);Wait(^BOOL{return audio.isRunning;});
        Check(engineStarts==before+2 && !(session.options&AVAudioSessionCategoryOptionDefaultToSpeaker),@"A preference changed during graph construction is not reconciled");Cleanup(audio);
    }@finally{dispatch_semaphore_signal(release);}
    session=[MLTestSession new];audio=[test new];before=engineStarts;
    [audio start];Wait(^BOOL{return session.activation!=nil;});
    [audio readAudioSettings:&settings];settings.preferReceiverOverSpeaker=YES;[audio updateAudioSettings:&settings];
    FinishActivation(YES);FinishDeactivation();FinishActivation(YES);Wait(^BOOL{return audio.isRunning;});
    Check(engineStarts==before+1 && !(session.options&AVAudioSessionCategoryOptionDefaultToSpeaker),@"Settings changed during activation construct an obsolete graph");Cleanup(audio);
    Record(@"configuration changes during activation and graph construction settle on the latest route before publishing running");
}
@interface MLTestPingerDelegate : NSObject <MLServerPingerDelegate>
@property(nonatomic) NSUInteger count;
@property(nonatomic) BOOL onMainThread;
@property(nonatomic) MLServerPingerResult last;
@end
@implementation MLTestPingerDelegate
- (void)serverPingerResult:(MLServerPingerResult *)result {
    self.onMainThread=NSThread.isMainThread;
    if (result) self.last=*result;
    ++self.count;
}
@end
static void RunTests(void) {
    results=[NSMutableArray array];
    legacy=getenv("ML_AUDIO_TEST_LEGACY")!=nullptr;
    Method sessionAPI=class_getInstanceMethod(MLAudio.class,NSSelectorFromString(@"usesAsynchronousSessionAPI"));
    IMP originalSessionAPI=method_setImplementation(sessionAPI,(IMP)TestAsynchronousSessionAPI);
    Method shared=class_getClassMethod(AVAudioSession.class,@selector(sharedInstance));
    IMP originalShared=method_setImplementation(shared,(IMP)TestSharedSession);
    Method permission=class_getInstanceMethod(object_getClass(AVAudioApplication.sharedInstance),@selector(recordPermission));
    IMP originalPermission=method_setImplementation(permission,(IMP)TestPermission);
    Method request=class_getClassMethod(AVAudioApplication.class,@selector(requestRecordPermissionWithCompletionHandler:));
    IMP originalRequest=method_setImplementation(request,(IMP)TestPermissionRequest);
    Class base=NSClassFromString(@"MLAudio");
    Class test=objc_allocateClassPair(base,"MLLifecycleTestAudio",0);
    Method engine=class_getInstanceMethod(base,@selector(startEngineWithSettings:));
    class_addMethod(test,@selector(startEngineWithSettings:),(IMP)TestEngineStart,method_getTypeEncoding(engine));
    objc_registerClassPair(test);
    @try {
        if(getenv("ML_AUDIO_TEST_ENGINE_ONLY")){NonBlockingEngineTests(test);ConfigurationReconciliationTests(test);}
        else {
        Check(AVAudioApplication.sharedInstance.recordPermission==AVAudioApplicationRecordPermissionGranted,@"Permission test shim failed");
        session=[MLTestSession new]; engineStarts=0;
        MLAudio *audio=[test new];
        [audio start]; [audio start]; [audio start];
        Wait(^BOOL { return session.activation!=nil; });
        Check(session.activationCount==1,@"Repeated start created overlapping activations");
        [audio stop]; FinishActivation(YES); FinishDeactivation();
        Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        Check(engineStarts==0 && !Flag(audio,@"_sessionActive"),@"A cancelled start reopened audio");
        Record(@"stop while activation is pending; duplicate starts coalesce");

        [audio start]; Wait(^BOOL { return session.activation!=nil; });
        [audio restart]; FinishActivation(YES); FinishDeactivation();
        Wait(^BOOL { return session.activation!=nil; });
        Check(engineStarts==0,@"Restart reused a stale activation");
        FinishActivation(YES); Wait(^BOOL{return (engineStarts==1) && ![audio isChangingEngine];}); Cleanup(audio);
        Record(@"restart waits for cancelled activation and deactivation");

        NSUInteger count=session.activationCount;
        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==2) && ![audio isChangingEngine];});
        [audio stop]; [audio start]; [audio start];
        Wait(^BOOL { return session.deactivation!=nil; });
        Check(session.activationCount==count+1,@"Started before deactivation completed");
        FinishDeactivation(); FinishActivation(YES); Wait(^BOOL{return (engineStarts==3) && ![audio isChangingEngine];}); Cleanup(audio);
        Record(@"start waits for pending deactivation");

        [audio start]; Wait(^BOOL { return session.activation!=nil; });
        Interrupt(audio,AVAudioSessionInterruptionTypeBegan,0);
        Wait(^BOOL { return Flag(audio,@"_interrupted"); });
        FinishActivation(YES); FinishDeactivation();
        Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        Check(engineStarts==3 && session.activation==nil,@"Audio restarted during an interruption");
        Interrupt(audio,AVAudioSessionInterruptionTypeEnded,AVAudioSessionInterruptionOptionShouldResume);
        FinishActivation(YES); Wait(^BOOL{return (engineStarts==4) && ![audio isChangingEngine];}); Cleanup(audio);
        Record(@"interruption blocks pending start and resumes only after it ends");

        [audio start]; Wait(^BOOL { return session.activation!=nil; });
        Interrupt(audio,AVAudioSessionInterruptionTypeBegan,0); Wait(^BOOL { return Flag(audio,@"_interrupted"); });
        FinishActivation(YES); FinishDeactivation(); Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        Interrupt(audio,AVAudioSessionInterruptionTypeEnded,0); Wait(^BOOL { return !Flag(audio,@"_interrupted"); });
        Check(Flag(audio,@"_wantRunning") && session.activation==nil,@"Automatic resume ignored system guidance or discarded capture intent");
        Cleanup(audio); Record(@"interruption without ShouldResume stays stopped");

        [audio start]; FinishActivation(NO); Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        Check(engineStarts==4,@"Failed activation started the engine");
        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==5) && ![audio isChangingEngine];}); Cleanup(audio);
        Record(@"activation failure permits a later retry");

        session.failConfiguration=YES; [audio start]; Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        Check(session.activation==nil && engineStarts==5,@"Configuration failure activated audio");
        session.failConfiguration=NO; Cleanup(audio); Record(@"configuration failure does not start audio");
        NSUInteger previous=session.activationCount;
        permissionValue=AVAudioApplicationRecordPermissionUndetermined;
        [audio start]; [audio start];
        Check(permissionRequests==1 && permissionCompletion!=nil,@"Repeated start duplicated the permission prompt");
        [audio stop]; permissionValue=AVAudioApplicationRecordPermissionGranted;
        void (^granted)(BOOL)=permissionCompletion; permissionCompletion=nil;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{ granted(YES); });
        Wait(^BOOL { return !Flag(audio,@"_permissionRequested"); });
        Check(session.activationCount==previous,@"Late microphone permission restarted cancelled audio");
        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==6) && ![audio isChangingEngine];}); Cleanup(audio);
        Record(@"permission prompt coalesces and a late grant respects stop");

        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==7) && ![audio isChangingEngine];});
        [audio stop]; Wait(^BOOL { return session.deactivation!=nil; });
        void (^failed)(BOOL,NSError *)=session.deactivation; session.deactivation=nil;
        failed(NO,[NSError errorWithDomain:@"Test" code:2 userInfo:nil]);
        Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        Check(Flag(audio,@"_sessionActive") && session.activation==nil,@"Deactivation failure restarted audio");
        Record(@"deactivation failure remains stopped and can be retried");
        [audio start]; FinishActivation(NO); Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        Check(Flag(audio,@"_sessionActive") && engineStarts==7,@"Failed activation lost ownership of an unreleased session");
        Cleanup(audio); Record(@"activation failure after failed deactivation still releases the session on stop");
        NSUInteger baseline=engineStarts;
        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+1) && ![audio isChangingEngine];});
        MLTestEngine *stopped=[audio valueForKey:@"_engine"]; stopped.running=NO;
        NSUInteger resumed=engineResumes, activations=session.activationCount, deactivations=session.deactivationCount;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0), ^{
            for (int i=0;i<3;i++) [NSNotificationCenter.defaultCenter postNotificationName:AVAudioEngineConfigurationChangeNotification object:stopped];
        });
        Wait(^BOOL { return stopped.running && !Flag(audio,@"_engineRecoveryInFlight"); });
        Check(engineResumes==resumed+1 && session.activationCount==activations && session.deactivationCount==deactivations && engineStarts==baseline+1,@"Recovery recreated the graph or toggled the audio session");
        Record(@"configuration recovery resumes existing graph off main; duplicate events coalesce");

        NSDate *continuousDeadline=[NSDate dateWithTimeIntervalSinceNow:2];
        while (continuousDeadline.timeIntervalSinceNow>0) {
            [audio recoverStoppedEngine];
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        }
        Check(engineResumes==resumed+1 && session.activationCount==activations && session.deactivationCount==deactivations,@"Healthy idle engine caused wakeups or session churn");
        Record(@"healthy idle engine does not cycle the session");

        for (NSUInteger attempt=0;attempt<2;attempt++) {
            stopped.running=NO; [audio recoverStoppedEngine];
            Wait(^BOOL { return stopped.running && !Flag(audio,@"_engineRecoveryInFlight"); });
        }
        stopped.running=NO; [audio recoverStoppedEngine];
        Check(engineResumes==resumed+3 && !Flag(audio,@"_engineRecoveryInFlight"),@"Repeated engine failures created an unlimited restart loop");
        Record(@"repeated successful starts followed by stops have a bounded recovery budget");

        [NSNotificationCenter.defaultCenter postNotificationName:AVAudioEngineConfigurationChangeNotification object:stopped];
        Cleanup(audio); activations=session.activationCount;
        [audio recoverStoppedEngine];
        Check(!Flag(audio,@"_wantRunning") && session.activationCount==activations,@"Late recovery reopened a disconnected microphone");
        Record(@"explicit stop cancels queued engine recovery");

        // Simulate a notification emitted while an old engine is being torn down.
        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+2) && ![audio isChangingEngine];});
        MLTestEngine *current=[audio valueForKey:@"_engine"];
        [NSNotificationCenter.defaultCenter postNotificationName:AVAudioEngineConfigurationChangeNotification object:stopped];
        NSDate *staleDeadline=[NSDate dateWithTimeIntervalSinceNow:.1];
        while (staleDeadline.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
        Check([audio valueForKey:@"_engine"]==current && engineResumes==resumed+3,@"Old-engine notification disturbed the new engine");
        Cleanup(audio); Record(@"stale engine teardown notifications are ignored");
        __weak MLTestEngine *releasedEngine;
        @autoreleasepool {
            MLTestEngine *old=[MLTestEngine new]; releasedEngine=old;
            [NSNotificationCenter.defaultCenter postNotificationName:AVAudioEngineConfigurationChangeNotification object:old];
        }
        Check(releasedEngine==nil,@"Queued configuration callback retained an engine during teardown");
        Record(@"configuration callback does not retain a retiring engine");
        baseline=engineStarts; startupFailuresRemaining=1;
        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+1) && ![audio isChangingEngine];});
        Check(Flag(audio,@"_wantRunning") && [audio valueForKey:@"_engineRetryTimer"]!=nil,@"Transient input failure abandoned the connected microphone");
        FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+2) && ![audio isChangingEngine];}); Cleanup(audio);
        Record(@"transient input format failure preserves capture intent and retries");

        baseline=engineStarts; startupFailuresRemaining=1;
        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+1) && ![audio isChangingEngine];}); Cleanup(audio);
        activations=session.activationCount;
        NSDate *retryDeadline=[NSDate dateWithTimeIntervalSinceNow:.7];
        while (retryDeadline.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
        Check(engineStarts==baseline+1 && session.activationCount==activations && [audio valueForKey:@"_engineRetryTimer"]==nil,@"Disconnect did not cancel the input retry");
        Record(@"disconnect cancels a pending microphone startup retry");
        baseline=engineStarts;
        [audio start]; FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+1) && ![audio isChangingEngine];});
        void (^interruptWithoutEnd)(void)=^{
            Interrupt(audio,AVAudioSessionInterruptionTypeBegan,0);
            Wait(^BOOL { return Flag(audio,@"_interrupted"); });
            FinishDeactivation(); Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        };
        interruptWithoutEnd();
        activations=session.activationCount;
        [audio resumeIfNeeded]; [audio resumeIfNeeded]; [audio resumeIfNeeded];
        FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+2) && ![audio isChangingEngine];});
        Check(session.activationCount==activations+1 && !Flag(audio,@"_interrupted"),@"Foreground recovery duplicated activation or kept a stale interruption");
        Interrupt(audio,AVAudioSessionInterruptionTypeEnded,0);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        Check(Flag(audio,@"_wantRunning"),@"Late interruption end cancelled explicit recovery");
        Record(@"foreground recovery works without interruption end; duplicate requests and late end coalesce");

        interruptWithoutEnd();
        Interrupt(audio,AVAudioSessionInterruptionTypeEnded,0);
        Wait(^BOOL { return !Flag(audio,@"_interrupted"); });
        Check(Flag(audio,@"_wantRunning") && session.activation==nil,@"Nonresumable interruption discarded the next explicit capture action");
        [audio setLocalMuted:YES deafened:NO]; [audio setLocalMuted:NO deafened:NO];
        FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+3) && ![audio isChangingEngine];});
        Record(@"unmute restores interrupted capture without reconnecting");

        interruptWithoutEnd(); [audio resumeIfNeeded]; FinishActivation(NO);
        Wait(^BOOL { return !Flag(audio,@"_sessionTransition"); });
        activations=session.activationCount;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
        Check(session.activationCount==activations && engineStarts==baseline+3,@"Denied recovery started a retry loop or engine");
        audio.forceTransmit=YES; FinishActivation(YES); Wait(^BOOL{return (engineStarts==baseline+4) && ![audio isChangingEngine];});
        audio.forceTransmit=NO;
        Record(@"higher-priority audio can deny recovery; a later PTT press retries once");

        interruptWithoutEnd(); activations=session.activationCount;
        [audio setLocalMuted:YES deafened:NO]; [audio setLocalMuted:NO deafened:NO]; [audio stop];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
        [audio resumeIfNeeded];
        Check(session.activationCount==activations && !Flag(audio,@"_wantRunning"),@"Queued user action reopened capture after disconnect");
        Record(@"disconnect cancels queued unmute and foreground recovery");
        CaptureTests();
        VoiceQualityTests();
        StudioQualityTests(test);
        DeafenTests();
        CaptureHealthTests(test);
        ConnectedInterruptionTests(test);
        CaptureQueueTests();
        SpeakingIndicatorTests();
        NonBlockingEngineTests(test);
        ConfigurationReconciliationTests(test);
        MLVoiceIngressTests(^(NSString *name){Record(name);});
        {
            session=[MLTestSession new];
            MLAudio *audio=[test new];
            [audio start]; FinishActivation(YES);
            Wait(^BOOL{return ![audio isChangingEngine];});
            Check(fabs(session.preferredIOBufferDuration - 0.02) < 0.001, @"Default 20ms packet cadence should prefer 20ms IO buffer duration");
            [audio setLocalMuted:YES deafened:NO];
            Wait(^BOOL{
                NSTimer *timer=[audio valueForKey:@"_captureMonitorTimer"];
                return timer && timer.timeInterval >= 9.0;
            });
            [audio setLocalMuted:NO deafened:NO];
            Wait(^BOOL{
                NSTimer *timer=[audio valueForKey:@"_captureMonitorTimer"];
                return timer && timer.timeInterval <= 2.5;
            });

            AVAudioFormat *format=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO];
            [audio setValue:format forKey:@"_format"];
            AVAudioPCMBuffer *b1=[audio sidetoneBufferWithCapacity:960];
            [audio recycleSidetoneBuffer:b1];
            AVAudioPCMBuffer *b2=[audio sidetoneBufferWithCapacity:960];
            Check(b1 == b2 && b1.frameCapacity >= 2880, @"Sidetone buffer pool did not reuse recycled PCM buffer");

            __block NSUInteger muteNotifications=0;
            __block BOOL lastSystemMute=NO;
            id observer=[NSNotificationCenter.defaultCenter addObserverForName:MLAudioSystemInputMuteDidChangeNotification object:audio queue:nil usingBlock:^(NSNotification *note) {
                ++muteNotifications;
                lastSystemMute=[note.userInfo[MLAudioSystemInputMutedKey] boolValue];
            }];
            @try {
                [audio systemInputMuteChanged:[NSNotification notificationWithName:AVAudioApplicationInputMuteStateChangeNotification object:nil userInfo:@{AVAudioApplicationMuteStateKey:@YES}]];
                Wait(^BOOL{return muteNotifications == 1;});
                Check(lastSystemMute == YES, @"System input mute change notification did not forward muted state");
                [audio setLocalMuted:YES deafened:NO];
                [audio systemInputMuteChanged:[NSNotification notificationWithName:AVAudioApplicationInputMuteStateChangeNotification object:nil userInfo:@{AVAudioApplicationMuteStateKey:@YES}]];
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
                Check(muteNotifications == 1, @"Matching local mute state echoed redundant system mute notification");
            } @finally {
                [NSNotificationCenter.defaultCenter removeObserver:observer];
            }
            Cleanup(audio);
            Record(@"dynamic IO buffer duration, idle monitor cadence, sidetone buffer pool reuse and system mute sync");
        }
        {
            MLVersion *clientVersion=MLVersion.sharedVersion;
            NSString *origRelease=[clientVersion.releaseString copy];
            NSString *origOS=[clientVersion.osName copy];
            NSString *origOSVer=[clientVersion.osVersion copy];
            @try {
                NSString *expectedOS=UIDevice.currentDevice.userInterfaceIdiom==UIUserInterfaceIdiomPad ? @"iPadOS" : @"iOS";
                NSString *shortVer=[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
                NSString *buildVer=[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
                Check([clientVersion.osName isEqualToString:expectedOS],@"Client Version did not distinguish iOS/iPadOS");
                Check(clientVersion.osVersion.length>0 && [clientVersion.osVersion isEqualToString:UIDevice.currentDevice.systemVersion],@"Client Version did not populate OS version");
                Check([clientVersion.releaseString containsString:expectedOS] &&
                      [clientVersion.releaseString containsString:shortVer] &&
                      [clientVersion.releaseString containsString:buildVer],
                      @"Client Version release string missing OS name, marketing version, or internal build number");
                [clientVersion setOverrideOSName:@"iPadOS"];
                [clientVersion setOverrideOSVersion:@"27.2"];
                Check([clientVersion.osName isEqualToString:@"iPadOS"] && [clientVersion.osVersion isEqualToString:@"27.2"],
                      @"MLVersion override methods failed");
                Record(@"distinct iOS/iPadOS reporting, system os_version, and release with internal build number");
            } @finally {
                [clientVersion setOverrideReleaseString:origRelease];
                [clientVersion setOverrideOSName:origOS];
                [clientVersion setOverrideOSVersion:origOSVer];
            }
        }
        {
            // Local UDP loopback test for Network.framework MLServerPinger (IPv4 + dealloc cycle check)
            int fd=socket(AF_INET,SOCK_DGRAM,0);
            Check(fd>=0,@"Failed to open loopback UDP probe socket");
            sockaddr_in addr{}; addr.sin_family=AF_INET; addr.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
            Check(bind(fd,(sockaddr *)&addr,sizeof(addr))==0,@"Failed to bind loopback UDP probe socket");
            socklen_t len=sizeof(addr); getsockname(fd,(sockaddr *)&addr,&len);
            uint16_t port=ntohs(addr.sin_port);
            timeval tv{3,0}; setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&tv,sizeof(tv));
            std::atomic_bool reqOK{false};
            std::thread server([fd,&reqOK]{
                uint8_t buf[24]{}; sockaddr_storage sender{}; socklen_t slen=sizeof(sender);
                ssize_t n=recvfrom(fd,buf,sizeof(buf),0,(sockaddr *)&sender,&slen);
                if (n==12) {
                    reqOK.store(true);
                    uint32_t ver=htonl(0x10500), cur=htonl(4), maxU=htonl(16), bw=htonl(96000);
                    memcpy(buf+0,&ver,4); memcpy(buf+12,&cur,4); memcpy(buf+16,&maxU,4); memcpy(buf+20,&bw,4);
                    sendto(fd,buf,24,0,(sockaddr *)&sender,slen);
                }
                close(fd);
            });
            MLTestPingerDelegate *del=[MLTestPingerDelegate new];
            __weak MLServerPinger *weakPinger=nil;
            @autoreleasepool {
                MLServerPinger *pinger=[[MLServerPinger alloc] initWithHostname:@"127.0.0.1" port:[NSString stringWithFormat:@"%u",port]];
                pinger.delegate=del;
                weakPinger=pinger;
                Wait(^BOOL{return del.count==1;});
                pinger.delegate=nil;
                pinger=nil;
            }
            server.join();
            Check(reqOK.load() && del.count==1 && del.onMainThread && del.last.version==0x10500 && del.last.cur_users==4 && del.last.max_users==16 && del.last.bandwidth==96000 && del.last.ping>=0.0 && del.last.ping<2.0,
                  @"Network.framework MLServerPinger failed loopback UDP ping roundtrip");
            Check(weakPinger==nil,@"Network.framework MLServerPinger leaked via a retain cycle on dealloc");
            @autoreleasepool {
                MLServerPinger *bad0=[[MLServerPinger alloc] initWithHostname:@"127.0.0.1" port:@"0"];
                MLServerPinger *badHi=[[MLServerPinger alloc] initWithHostname:@"127.0.0.1" port:@"99999"];
                MLServerPinger *badEmpty=[[MLServerPinger alloc] initWithHostname:@"" port:@"64738"];
                Check(bad0 && badHi && badEmpty,@"Invalid MLServerPinger parameters crashed");
            }
            Record(@"Network.framework MLServerPinger loopback UDP roundtrip, main-thread delivery and zero-retain-cycle dealloc");
        }
        }
        [results addObject:@"ALL TESTS PASSED"];
    } @catch (NSException *error) {
        [results addObject:[NSString stringWithFormat:@"FAIL %@: %@",error.name,error.reason]];
    } @finally {
        method_setImplementation(sessionAPI,originalSessionAPI);
        method_setImplementation(shared,originalShared);
        method_setImplementation(permission,originalPermission);
        method_setImplementation(request,originalRequest);
    }
    NSString *path=[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject stringByAppendingPathComponent:@"audio-lifecycle-results.txt"];
    [[[results componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
__attribute__((constructor)) static void ScheduleTests(void) {
    dispatch_async(dispatch_get_main_queue(),^{
        // Run from the run loop, so Wait can deliver main-queue callbacks without reentering a GCD block.
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:NO block:^(NSTimer *timer) { RunTests(); }];
    });
}
