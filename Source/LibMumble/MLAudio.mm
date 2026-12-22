#import "MLInternal.hpp"
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#include <mumble/Opus.hpp>
#include <opus/opus.h>
#include <speex/speex_preprocess.h>
#include <deque>
#include <map>
#include <vector>
#include <mutex>
#include <atomic>
#include <array>
#include <cmath>
#include <unordered_map>
#include "MLCaptureBufferQueue.hpp"
#include "MLAdaptiveJitterBuffer.hpp"
#include "MLVoiceActivityHold.hpp"

NSString *MLAudioDidRestartNotification=@"MLAudioDidRestartNotification";
NSNotificationName const MLAudioSystemInputMuteDidChangeNotification=@"MLAudioSystemInputMuteDidChangeNotification";
NSString *const MLAudioSystemInputMutedKey=@"muted";
NSNotificationName const MLAudioHardwareEchoCancellationDidChangeNotification=@"MLAudioHardwareEchoCancellationDidChangeNotification";
struct MLUserPlaybackState { BOOL muted; uint64_t revision; };
struct MLVADPreRollFrame { uint64_t sequence; std::vector<float> samples; };
enum class MLAudioEnginePhase {Idle, Preparing, Running, Recovering, Stopping, Failed};
enum class MLAudioSessionOperation {None, Activating, Deactivating};
static NSTimeInterval MLPreferredIOBufferDuration(const MLAudioSettings &settings) {
    return settings.audioPerPacket <= 1 ? .01 : .02;
}
static constexpr int MLEncodedPayloadBudget = 960;
static int MLNormalizedAudioPerPacket(int audioPerPacket) {
    return audioPerPacket <= 1 ? 1 : audioPerPacket <= 2 ? 2 : audioPerPacket <= 4 ? 4 : 6;
}
static int MLMaximumTargetBitrate(int audioPerPacket) {
    return std::min(320000, MLEncodedPayloadBudget * 8 * 100 / MLNormalizedAudioPerPacket(audioPerPacket));
}
static uint32_t MLTargetOpusBitrate(uint32_t requestedBitrate, int audioPerPacket, uint32_t serverBandwidthLimit) {
    int frames = MLNormalizedAudioPerPacket(audioPerPacket);
    requestedBitrate = std::min(requestedBitrate, (uint32_t)MLMaximumTargetBitrate(frames));
    // Realistic IPv4/UDP/OCB2/Mumble voice packet overhead (~44 bytes per packet).
    uint32_t overhead = (uint32_t)(44 * 8 * 100 / frames);
    if (!serverBandwidthLimit) return requestedBitrate;
    uint32_t allowed = serverBandwidthLimit > overhead + 6000 ? serverBandwidthLimit - overhead : 6000;
    return std::min(requestedBitrate, allowed);
}
static int MLTargetOpusApplication(const MLAudioSettings &settings, uint32_t bitrate) {
    if (settings.opusForceCELTMode) return OPUS_APPLICATION_RESTRICTED_LOWDELAY;
    if (!settings.enablePreprocessor && bitrate >= 64000) return OPUS_APPLICATION_AUDIO;
    return OPUS_APPLICATION_VOIP;
}
static int MLTargetOpusSignal(const MLAudioSettings &settings, uint32_t bitrate) {
    if (settings.opusForceCELTMode) return OPUS_AUTO;
    if (!settings.enablePreprocessor && bitrate >= 64000) return OPUS_AUTO;
    return OPUS_SIGNAL_VOICE;
}
static int MLTargetOpusPacketLossPerc(const MLAudioSettings &settings, uint32_t bitrate, int networkLossPerc) {
    if (settings.opusForceCELTMode || bitrate < 20000 || networkLossPerc <= 0) return 0;
    return std::clamp(networkLossPerc, 2, 15);
}
static BOOL MLCanReadMonoFloat48kDirectly(AVAudioFormat *format) {
    return format &&
        format.sampleRate == 48000.0 &&
        format.commonFormat == AVAudioPCMFormatFloat32 &&
        !format.isInterleaved &&
        format.channelCount >= 1;
}
static BOOL MLIsBluetoothHeadphonePort(AVAudioSessionPort portType) {
    return [portType isEqualToString:AVAudioSessionPortBluetoothA2DP] ||
        [portType isEqualToString:AVAudioSessionPortBluetoothHFP] ||
        [portType isEqualToString:AVAudioSessionPortBluetoothLE];
}
static BOOL MLSessionHasBluetoothHeadphoneRoute(AVAudioSession *session) {
    if (![session respondsToSelector:@selector(currentRoute)]) return NO;
    AVAudioSessionRouteDescription *route = session.currentRoute;
    for (AVAudioSessionPortDescription *port in route.outputs) {
        if (MLIsBluetoothHeadphonePort(port.portType)) return YES;
    }
    for (AVAudioSessionPortDescription *port in route.inputs) {
        if (MLIsBluetoothHeadphonePort(port.portType)) return YES;
    }
    return NO;
}
static BOOL MLUsesBluetoothA2DPBypass(AVAudioSession *session, BOOL preferBluetoothHFP) {
    return !preferBluetoothHFP && MLSessionHasBluetoothHeadphoneRoute(session);
}
static BOOL MLShouldMixWithOthers(const MLAudioSettings &settings) {
    switch (settings.mixingPolicy) {
        case MLAudioMixingPolicyEnabled: return YES;
        case MLAudioMixingPolicyDisabled: return NO;
        default: return settings.enablePreprocessor;
    }
}
static AVAudioVoiceProcessingOtherAudioDuckingConfiguration MLVoiceDuckingConfiguration(const MLAudioSettings &settings) {
    switch (settings.voiceDuckingPolicy) {
        case MLAudioVoiceDuckingPolicyOff:
            return {NO, AVAudioVoiceProcessingOtherAudioDuckingLevelMin};
        case MLAudioVoiceDuckingPolicyLow:
            return {YES, AVAudioVoiceProcessingOtherAudioDuckingLevelMin};
        case MLAudioVoiceDuckingPolicyHigh:
            return {YES, AVAudioVoiceProcessingOtherAudioDuckingLevelMax};
        case MLAudioVoiceDuckingPolicyMedium:
        default:
            return {YES, AVAudioVoiceProcessingOtherAudioDuckingLevelMid};
    }
}
static BOOL MLRequiresGraphRebuild(const MLAudioSettings &previous,const MLAudioSettings &current){
    return previous.enablePreprocessor!=current.enablePreprocessor ||
        previous.preferReceiverOverSpeaker!=current.preferReceiverOverSpeaker ||
        previous.preferBluetoothHFP!=current.preferBluetoothHFP ||
        previous.opusForceCELTMode!=current.opusForceCELTMode ||
        previous.mixingPolicy!=current.mixingPolicy ||
        (previous.enableSideTone && previous.sidetoneVolume>0)!=(current.enableSideTone && current.sidetoneVolume>0);
}
static constexpr AVAudioFrameCount MLPlaybackPrerollFrames = 1920;
static constexpr AVAudioFrameCount MLPlaybackFadeFrames = 240;
static constexpr double MLPlaybackUnderrunGuardLead = 0.012;
struct MLHighPassFilter {
    double b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0;
    double z1 = 0.0, z2 = 0.0;
    MLHighPassFilter(double cutoffHz = 80.0, double sampleRate = 48000.0) {
        double w0 = 2.0 * M_PI * cutoffHz / sampleRate;
        double c = std::cos(w0);
        double s = std::sin(w0);
        double alpha = s / std::sqrt(2.0);
        double a0 = 1.0 + alpha;
        b0 = ((1.0 + c) * 0.5) / a0;
        b1 = -(1.0 + c) / a0;
        b2 = b0;
        a1 = (-2.0 * c) / a0;
        a2 = (1.0 - alpha) / a0;
    }
    void reset() { z1 = 0.0; z2 = 0.0; }
    float process(float x) {
        double in = (double)x;
        double out = b0 * in + z1;
        z1 = b1 * in - a1 * out + z2;
        z2 = b2 * in - a2 * out;
        return (float)out;
    }
};
static inline float MLSoftLimitSample(float x) {
    if (!std::isfinite(x)) return 0.f;
    float mag = std::fabs(x);
    if (mag <= 0.85f) return x;
    float limited = 0.85f + 0.14f * std::tanh((mag - 0.85f) / 0.14f);
    return std::copysign(limited, x);
}
static inline void MLSoftLimitBuffer(float *samples, AVAudioFrameCount count) {
    if (!samples || !count) return;
    for (AVAudioFrameCount i = 0; i < count; ++i) {
        samples[i] = MLSoftLimitSample(samples[i]);
    }
}
static inline void MLApplyTransitionRamp(float *samples, AVAudioFrameCount count, float startSample) {
    if (!samples || !count) return;
    AVAudioFrameCount n = std::min(count, MLPlaybackFadeFrames);
    for (AVAudioFrameCount i = 0; i < n; ++i) {
        float gain = 0.5f * (1.f - cosf((float)M_PI * ((float)i + 0.5f) / (float)n));
        samples[i] = startSample * (1.f - gain) + samples[i] * gain;
    }
}
static inline void MLApplyFadeIn(float *samples, AVAudioFrameCount count) {
    MLApplyTransitionRamp(samples, count, 0.f);
}
static inline void MLApplyFadeOut(float *samples, AVAudioFrameCount count) {
    if (!samples || !count) return;
    AVAudioFrameCount n = std::min(count, MLPlaybackFadeFrames);
    AVAudioFrameCount start = count - n;
    for (AVAudioFrameCount i = 0; i < n; ++i) {
        float gain = 0.5f * (1.f + cosf((float)M_PI * ((float)i + 0.5f) / (float)n));
        samples[start + i] *= gain;
    }
}

@interface MLPlayback : NSObject {
@public
    std::unique_ptr<mumble::Opus::Decoder> decoder;
    uint64_t nextSequence;
    NSUInteger generation;
    double playoutEndUptime;
    MLAdaptiveJitterBuffer jitter;
    dispatch_source_t jitterTimer;
    dispatch_source_t guardTimer;
    BOOL jitterTimerArmed;
    BOOL guardTimerArmed;
    BOOL needsFadeIn;
    BOOL utteranceEnded;
    BOOL idleResetDone;
    float lastSample;
}
@property(nonatomic,strong) AVAudioPlayerNode *player;
@property(nonatomic) NSTimeInterval lastPacket;
- (AVAudioPCMBuffer *)bufferWithFormat:(AVAudioFormat *)format;
- (void)recycleBuffer:(AVAudioPCMBuffer *)buffer;
- (void)disarmJitterTimer;
- (void)disarmGuardTimer;
- (void)cancelTimers;
@end
@implementation MLPlayback {
    NSMutableArray<AVAudioPCMBuffer *> *_freeBuffers;
}
- (instancetype)init {
    if ((self=[super init])) {
        decoder=std::make_unique<mumble::Opus::Decoder>(1);
        decoder->init();
        playoutEndUptime=0.0;
        needsFadeIn=YES;
        utteranceEnded=NO;
        idleResetDone=NO;
        lastSample=0.f;
        _freeBuffers=[NSMutableArray array];
    }
    return self;
}
- (void)dealloc { [self cancelTimers]; }
- (void)disarmJitterTimer {
    if (jitterTimer && jitterTimerArmed) {
        dispatch_source_set_timer(jitterTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        jitterTimerArmed=NO;
    }
}
- (void)disarmGuardTimer {
    if (guardTimer && guardTimerArmed) {
        dispatch_source_set_timer(guardTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        guardTimerArmed=NO;
    }
}
- (void)cancelTimers {
    if (jitterTimer) { dispatch_source_cancel(jitterTimer); jitterTimer=nil; jitterTimerArmed=NO; }
    if (guardTimer) { dispatch_source_cancel(guardTimer); guardTimer=nil; guardTimerArmed=NO; }
}
- (AVAudioPCMBuffer *)bufferWithFormat:(AVAudioFormat *)format {
    AVAudioPCMBuffer *buffer=_freeBuffers.lastObject;
    if (buffer) [_freeBuffers removeLastObject];
    else buffer=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:5760];
    return buffer;
}
- (void)recycleBuffer:(AVAudioPCMBuffer *)buffer {
    if (_freeBuffers.count<24) [_freeBuffers addObject:buffer];
}
@end

@implementation MLAudio {
    // Graph objects belong to _queue. Main may inspect a completed graph only
    // while its phase is Running; Preparing/Stopping keep those reads out.
    AVAudioEngine *_engine;
    AVAudioSinkNode *_captureSink;
    AVAudioConverter *_converter;
    AVAudioPCMBuffer *_convertedInput;
    AVAudioFormat *_format;
    AVAudioMixerNode *_playbackMixer;
    AVAudioPlayerNode *_sidetone;
    NSMutableArray<AVAudioPCMBuffer *> *_sidetoneFreeBuffers;
    NSUInteger _sidetoneInFlight;
    MLVoiceActivityHold _vadHold;
    dispatch_queue_t _queue, _sessionQueue;
    NSMutableDictionary<NSNumber *,MLPlayback *> *_players;
    __weak MLConnection *_connection;
    __weak MLConnection *_playbackConnection;
    std::mutex _playbackRoutingMutex;
    std::unordered_map<NSUInteger, MLUserPlaybackState> _userPlaybackStates;
    uint64_t _playbackConnectionRevision, _userPlaybackRevision;
    std::atomic_size_t _queuedPlaybackPackets;
    OpusEncoder *_opusEncoder;
    uint32_t _appliedBitrate;
    int _appliedApplication;
    int _appliedSignal;
    int _appliedPacketLossPerc;
    std::atomic_int _networkPacketLossPerc;
    SpeexPreprocessState *_preprocessor;
    MLHighPassFilter _captureHPF;
    std::vector<float> _pending;
    std::deque<MLVADPreRollFrame> _vadPreRoll;
    mumble::Buf _encodedBuffer;
    MLAudioSettings _settings, _appliedEngineSettings;
    std::atomic_uint64_t _configurationRevision;
    std::mutex _settingsMutex;
    std::atomic_bool _running, _forced, _localMuted, _localDeafened;
    std::atomic_bool _captureNeeded;
    std::atomic_size_t _meterUsers;
    std::atomic_uint64_t _tapCount, _processedCount;
    std::atomic_bool _captureWarmup;
    std::atomic_bool _meterOwnsCapture;
    std::atomic_bool _hardwareEchoCancellationActive;
    std::atomic_bool _bluetoothA2DPBypass;
    std::atomic<float> _peak, _speech;
    std::atomic_uint32_t _bandwidthLimit;
    uint64_t _sequence;
    BOOL _transmitting, _tapInstalled; // Audio queue only.
    // Lifecycle state is confined to the main thread. Only one session operation may be in flight.
    BOOL _wantRunning, _sessionActive, _permissionRequested, _interrupted, _notifyRestart, _inBackground;
    NSUInteger _lifecycleGeneration;
    std::atomic_size_t _generation;
    dispatch_source_t _cleanupTimer;
    dispatch_source_t _captureSource;
    NSTimer *_engineRetryTimer;
    NSTimer *_captureMonitorTimer;
    NSTimeInterval _captureMonitorInterval;
    uint64_t _lastTapSeen, _lastProcessedSeen;
    uint64_t _processingLogBaseline;
    NSTimeInterval _tapChangedAt, _processedChangedAt;
    NSUInteger _engineRetryCount;
    MLAudioEnginePhase _enginePhase;
    MLAudioSessionOperation _sessionOperation;
    NSMutableArray<dispatch_block_t> *_engineStopCompletions;
    NSUInteger _engineRecoveryCount;
    NSTimeInterval _engineRecoveryWindow;
}
+ (instancetype)sharedAudio { static MLAudio *audio; static dispatch_once_t once; dispatch_once(&once, ^{ audio=[self new]; }); return audio; }
- (instancetype)init {
    if ((self=[super init])) {
        dispatch_queue_attr_t audioAttr=dispatch_queue_attr_make_with_qos_class(
            dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL,DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM),
            QOS_CLASS_USER_INTERACTIVE,0);
        _queue=dispatch_queue_create("com.rubycore.mumble.libmumble.audio",audioAttr);
        _sessionQueue=dispatch_queue_create("com.rubycore.mumble.libmumble.audio-session",DISPATCH_QUEUE_SERIAL);
        _players=[NSMutableDictionary dictionary];
        _sidetoneFreeBuffers=[NSMutableArray array];
        _enginePhase=MLAudioEnginePhase::Idle;_sessionOperation=MLAudioSessionOperation::None;
        _engineStopCompletions=[NSMutableArray array];
        _playbackConnectionRevision=0; _userPlaybackRevision=0; _queuedPlaybackPackets=0;
        _opusEncoder=nullptr; _appliedBitrate=0; _appliedApplication=0; _appliedSignal=0; _appliedPacketLossPerc=-1; _networkPacketLossPerc=0;
        _settings={}; _settings.quality=48000; _settings.audioPerPacket=2;
        _settings.volume=1; _settings.micBoost=1; _settings.vadMin=.65; _settings.vadMax=.75;
        _settings.vadHoldTime=.35f; _peak=-96;
        _captureNeeded=true; _hardwareEchoCancellationActive=false; _bluetoothA2DPBypass=false; _pending.reserve(8192); _encodedBuffer.resize(MLEncodedPayloadBudget);
        NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
        if (@available(iOS 27.0, *)) {
            [center addObserver:self selector:@selector(sessionBecameInactive:) name:AVAudioSessionDidBecomeInactiveNotification object:nil];
            [center addObserver:self selector:@selector(sessionMayResume:) name:AVAudioSessionResumptionRecommendationNotification object:nil];
        } else
#endif
        [center addObserver:self selector:@selector(interrupted:) name:AVAudioSessionInterruptionNotification object:nil];
        [center addObserver:self selector:@selector(routeChanged:) name:AVAudioSessionRouteChangeNotification object:nil];
        [center addObserver:self selector:@selector(mediaReset:) name:AVAudioSessionMediaServicesWereResetNotification object:nil];
        [center addObserver:self selector:@selector(engineConfigurationChanged:) name:AVAudioEngineConfigurationChangeNotification object:nil];
        [center addObserver:self selector:@selector(systemInputMuteChanged:) name:AVAudioApplicationInputMuteStateChangeNotification object:nil];
        [center addObserver:self selector:@selector(appBackgroundStateChanged:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [center addObserver:self selector:@selector(appBackgroundStateChanged:) name:UIApplicationWillEnterForegroundNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_opusEncoder) { opus_encoder_destroy(_opusEncoder); _opusEncoder=nullptr; }
    if (_preprocessor) { speex_preprocess_state_destroy(_preprocessor); _preprocessor=nullptr; }
}
- (BOOL)isRunning {
    NSAssert(NSThread.isMainThread,@"Audio lifecycle snapshots belong to the main thread");
    return _enginePhase==MLAudioEnginePhase::Running && _running && _engine.isRunning;
}
- (BOOL)isSessionTransitioning {return _sessionOperation!=MLAudioSessionOperation::None;}
- (BOOL)isRecoveringEngine {return _enginePhase==MLAudioEnginePhase::Recovering;}
- (BOOL)isChangingEngine {return _enginePhase==MLAudioEnginePhase::Preparing || _enginePhase==MLAudioEnginePhase::Stopping;}

- (BOOL)usesAsynchronousSessionAPI {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
    if (@available(iOS 27.0, *)) return YES;
#endif
    return NO;
}
- (BOOL)forceTransmit { return _forced; }
- (void)setForceTransmit:(BOOL)value {
    BOOL wasForced=_forced.exchange(value); [self updateCaptureDemand];
    if (value && !wasForced) [self requestCaptureRecovery];
}
- (MLAudioSettings)settings { std::lock_guard guard(_settingsMutex); return _settings; }
- (MLTransmitType)transmitType { return self.settings.transmitType; }
- (void)readAudioSettings:(MLAudioSettings *)settings { if (settings) *settings=self.settings; }
+ (int)maximumTargetBitrateForAudioPerPacket:(int)audioPerPacket {
    return MLMaximumTargetBitrate(audioPerPacket);
}
+ (BOOL)usesBluetoothA2DPBypassForPreferredHFP:(BOOL)preferBluetoothHFP {
    return MLUsesBluetoothA2DPBypass(AVAudioSession.sharedInstance, preferBluetoothHFP);
}
- (void)updateAudioSettings:(MLAudioSettings *)settings {
    if (!settings) return;
    MLAudioSettings value=*settings;
    value.audioPerPacket=MLNormalizedAudioPerPacket(value.audioPerPacket);
    value.quality=std::clamp(value.quality,6000,MLMaximumTargetBitrate(value.audioPerPacket));
    value.volume=std::clamp(value.volume,0.f,2.f); value.micBoost=std::clamp(value.micBoost,0.f,2.f);
    value.vadHoldTime=std::clamp(value.vadHoldTime,0.f,1.5f);
    // Apple's voice processor owns echo cancellation, noise reduction and AGC.
    value.enableEchoCancellation=value.enablePreprocessor;
    if (value.enablePreprocessor) value.micBoost=1;
    BOOL rebuild, updateBufferDuration;
    { std::lock_guard guard(_settingsMutex);rebuild=MLRequiresGraphRebuild(_settings,value);updateBufferDuration=MLPreferredIOBufferDuration(_settings)!=MLPreferredIOBufferDuration(value);_settings=value; }
    if(rebuild){
        uint64_t revision=++_configurationRevision;
        dispatch_async(dispatch_get_main_queue(),^{
            if(revision==self->_configurationRevision && self->_wantRunning && self->_enginePhase==MLAudioEnginePhase::Running && MLRequiresGraphRebuild(self->_appliedEngineSettings,self.settings))[self restart];
        });
    } else if (updateBufferDuration) {
        NSTimeInterval duration = MLPreferredIOBufferDuration(value);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_sessionActive) return;
            dispatch_async(self->_sessionQueue, ^{
                NSError *error = nil;
                [AVAudioSession.sharedInstance setPreferredIOBufferDuration:duration error:&error];
            });
        });
    }
    dispatch_async(_queue, ^{
        MLAudioSettings current=self.settings;
        if(self->_opusEncoder || self->_engine)[self configureActivityDetectorWithSettings:current];
        if (self->_opusEncoder) [self syncEncoderControlsWithSettings:current];
        if (self->_engine) {
            self->_engine.mainMixerNode.outputVolume=current.volume;
            if (current.enablePreprocessor && !self->_bluetoothA2DPBypass.load()) {
                AVAudioInputNode *input=self->_engine.inputNode;
                if ([input respondsToSelector:@selector(isVoiceProcessingEnabled)] && input.isVoiceProcessingEnabled) {
                    [self applyVoiceDuckingConfigurationForInput:input settings:current];
                }
            }
        }
    });
    [self updateCaptureDemand];
}
- (float)peakCleanMic { return _peak; }
- (float)speechProbablity { return _speech; }
- (void)syncSystemInputMute:(BOOL)muted {
    dispatch_async(_sessionQueue, ^{
        AVAudioApplication *app = AVAudioApplication.sharedInstance;
        if (app.isInputMuted != muted) {
            NSError *error = nil;
            if (![app setInputMuted:muted error:&error] && error) {
                NSLog(@"System input mute sync failed: %@", error);
            }
        }
    });
}
- (void)systemInputMuteChanged:(NSNotification *)notification {
    NSNumber *value = notification.userInfo[AVAudioApplicationMuteStateKey];
    if (!value) return;
    BOOL muted = value.boolValue;
    if (muted == _localMuted.load()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:MLAudioSystemInputMuteDidChangeNotification object:self userInfo:@{MLAudioSystemInputMutedKey:@(muted)}];
    });
}
- (void)appBackgroundStateChanged:(NSNotification *)notification {
    BOOL inBackground = [notification.name isEqualToString:UIApplicationDidEnterBackgroundNotification];
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_inBackground = inBackground;
        [self updateCaptureMonitorCadence];
    });
}
- (void)syncVoiceProcessingInputMute {
    if (!_engine) return;
    AVAudioInputNode *input=_engine.inputNode;
    if ([input respondsToSelector:@selector(isVoiceProcessingEnabled)] &&
        [input respondsToSelector:@selector(setVoiceProcessingInputMuted:)] &&
        input.isVoiceProcessingEnabled) {
        BOOL muteUplink=_localMuted.load() && (_meterUsers.load()==0);
        if (input.isVoiceProcessingInputMuted!=muteUplink) {
            input.voiceProcessingInputMuted=muteUplink;
        }
    }
}
- (void)setLocalMuted:(BOOL)muted deafened:(BOOL)deafened {
    BOOL wasMuted=_localMuted.exchange(muted), wasDeafened=_localDeafened.exchange(deafened);
    if (muted != wasMuted) {
        [self syncSystemInputMute:muted];
        dispatch_async(_queue, ^{ [self syncVoiceProcessingInputMute]; });
    }
    [self updateCaptureDemand];
    if (deafened && !wasDeafened) dispatch_async(_queue, ^{
        if (!self->_localDeafened) return;
        for (MLPlayback *playback in self->_players.allValues) { [playback cancelTimers]; if(playback.player) { [playback.player stop]; [self->_engine detachNode:playback.player]; } }
        [self->_players removeAllObjects];
        if (self->_cleanupTimer) { dispatch_source_cancel(self->_cleanupTimer); self->_cleanupTimer=nil; }
    });
    if (wasMuted && !muted) [self requestCaptureRecovery];
}
- (void)requestCaptureRecovery {
    dispatch_async(dispatch_get_main_queue(), ^{ [self resumeIfNeeded]; });
}
- (void)resumeIfNeeded {
    NSAssert(NSThread.isMainThread,@"Audio lifecycle runs on the main thread");
    if(!_wantRunning && _meterUsers>0 && UIApplication.sharedApplication.applicationState!=UIApplicationStateBackground){_meterOwnsCapture=true;[self start];}
    if(!_wantRunning)return;
    BOOL stalled=[self captureHasStalled];
    if([self isRunning] && !stalled)return;
    if([self.delegate respondsToSelector:@selector(audioShouldBeRunning:)] && ![self.delegate audioShouldBeRunning:self])return;
    _interrupted=NO;_engineRetryCount=0;_engineRecoveryCount=0;
    if([self isChangingEngine])return; // Keep demand; the retiring graph will reconcile it.
    if(_enginePhase==MLAudioEnginePhase::Failed)_enginePhase=MLAudioEnginePhase::Idle;
    if(stalled)[self checkCaptureHealth];
    else if(_enginePhase==MLAudioEnginePhase::Running && ![self isSessionTransitioning])[self recoverStoppedEngine];
    else [self start];
}
- (void)beginMetering {
    ++_meterUsers;
    [self updateCaptureDemand];
    dispatch_async(_queue, ^{ [self syncVoiceProcessingInputMute]; });
    [self requestCaptureRecovery];
}
- (void)endMetering {
    size_t current = _meterUsers.load();
    while (current > 0 && !_meterUsers.compare_exchange_weak(current, current - 1)) {}
    [self updateCaptureDemand];
    dispatch_async(_queue, ^{ [self syncVoiceProcessingInputMute]; });
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_meterUsers && self->_meterOwnsCapture.exchange(false)) [self stop];
    });
}
- (void)updateCaptureDemand {
    MLAudioSettings settings=self.settings;
    BOOL mayTransmit=!_localMuted && (settings.transmitType!=MLTransmitTypeToggle || _forced);
    BOOL needed=mayTransmit || _meterUsers>0;
    BOOL previousNeeded=_captureNeeded.exchange(needed);
    if (!previousNeeded && needed) _captureWarmup=true;
    if (previousNeeded != needed) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self updateCaptureMonitorCadence]; });
    }
    if (!mayTransmit) dispatch_async(_queue, ^{
        MLAudioSettings current=self.settings;
        if (!self->_localMuted && (current.transmitType!=MLTransmitTypeToggle || self->_forced)) return;
        MLConnection *connection=self->_connection;
        if (self->_transmitting) {
            [connection sendOpus:[NSData data] sequence:self->_sequence terminator:YES];
            if (self->_opusEncoder) opus_encoder_ctl(self->_opusEncoder, OPUS_RESET_STATE);
            dispatch_async(dispatch_get_main_queue(), ^{
                MLUser *me=connection.model.connectedUser;
                if (me) [connection.model setTalkState:MLTalkStatePassive forSession:me.session];
            });
        }
        self->_transmitting=NO; self->_vadHold.reset(); self->_captureHPF.reset(); self->_pending.clear(); self->_vadPreRoll.clear(); self->_peak=-96; self->_speech=0;
    });
}
- (void)setBandwidthLimit:(uint32_t)bandwidth {
    _bandwidthLimit=bandwidth;
    dispatch_async(_queue, ^{
        if (self->_opusEncoder) [self syncEncoderControlsWithSettings:self.settings];
    });
}
- (void)setNetworkPacketLossPercent:(int)percent {
    _networkPacketLossPerc=std::clamp(percent,0,100);
    dispatch_async(_queue, ^{
        if (self->_opusEncoder) [self syncEncoderControlsWithSettings:self.settings];
    });
}
- (void)setMainConnectionForAudio:(MLConnection *)connection {
    if (connection) _meterOwnsCapture=false;
    {
        std::lock_guard guard(_playbackRoutingMutex);
        if (_playbackConnection!=connection) _networkPacketLossPerc=0;
        _playbackConnection=connection; ++_playbackConnectionRevision;
        _userPlaybackStates.clear();
    }
    dispatch_async(_queue, ^{ self->_connection=connection; self->_captureHPF.reset(); self->_pending.clear(); self->_vadPreRoll.clear(); self->_sequence=0; self->_transmitting=NO; self->_vadHold.reset(); self->_forced=false;
        if (self->_engine) self->_engine.mainMixerNode.outputVolume=self.settings.volume;
        for (MLPlayback *playback in self->_players.allValues) { [playback cancelTimers]; if(playback.player) { [playback.player stop]; [self->_engine detachNode:playback.player]; } }
        [self->_players removeAllObjects];
        [self updateCaptureDemand];
    });
}
- (void)setUserLocalMuted:(BOOL)muted session:(NSUInteger)session connection:(MLConnection *)connection {
    std::lock_guard guard(_playbackRoutingMutex);
    if (!connection || connection!=_playbackConnection) return;
    auto found=_userPlaybackStates.find(session);
    if (found!=_userPlaybackStates.end() && found->second.muted==muted) return;
    _userPlaybackStates[session]={muted,++_userPlaybackRevision};
    if (!muted) return;
    uint64_t revision=_playbackConnectionRevision;
    dispatch_async(_queue, ^{
        { std::lock_guard guard(self->_playbackRoutingMutex);
          if (revision!=self->_playbackConnectionRevision) return; }
        MLPlayback *playback=self->_players[@(session)];
        if (playback) { [playback cancelTimers]; if(playback.player){[playback.player stop];[self->_engine detachNode:playback.player];}[self->_players removeObjectForKey:@(session)]; }
    });
}
- (void)resetPreferredBuiltInMicrophoneForSession:(AVAudioSession *)session {
    if (![session respondsToSelector:@selector(availableInputs)]) return;
    for (AVAudioSessionPortDescription *port in session.availableInputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBuiltInMic]) {
            if (port.preferredDataSource) [port setPreferredDataSource:nil error:nil];
            break;
        }
    }
}
- (BOOL)isHardwareEchoCancellationAvailable {
    if (@available(iOS 18.2, *)) {
        AVAudioSession *session=AVAudioSession.sharedInstance;
        if ([session respondsToSelector:@selector(isEchoCancelledInputAvailable)]) {
            return session.isEchoCancelledInputAvailable;
        }
    }
    return NO;
}
- (BOOL)isHardwareEchoCancellationActive { return _hardwareEchoCancellationActive.load(); }
- (void)updateHardwareEchoCancellationActive:(BOOL)active {
    BOOL previous=_hardwareEchoCancellationActive.exchange(active);
    if (previous!=active) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:MLAudioHardwareEchoCancellationDidChangeNotification object:self];
        });
    }
}
- (void)refreshHardwareEchoCancellationState {
    BOOL enabled=NO;
    if (!self.settings.enablePreprocessor && _running.load()) {
        if (@available(iOS 18.2, *)) {
            AVAudioSession *session=AVAudioSession.sharedInstance;
            if ([session respondsToSelector:@selector(isEchoCancelledInputEnabled)]) {
                enabled=session.isEchoCancelledInputEnabled;
            }
        }
    }
    [self updateHardwareEchoCancellationActive:enabled];
}
- (void)selectPreferredInputForSession:(AVAudioSession *)session preferBuiltInMic:(BOOL)preferBuiltIn {
    if (![session respondsToSelector:@selector(setPreferredInput:error:)]) return;
    if (!preferBuiltIn) {
        [session setPreferredInput:nil error:nil];
        return;
    }
    if (![session respondsToSelector:@selector(availableInputs)]) return;
    for (AVAudioSessionPortDescription *port in session.availableInputs) {
        if ([port.portType isEqualToString:AVAudioSessionPortBuiltInMic]) {
            [session setPreferredInput:port error:nil];
            break;
        }
    }
}
- (void)configurePreferredBuiltInMicrophoneForSession:(AVAudioSession *)session settings:(MLAudioSettings)settings {
    if (settings.enablePreprocessor) return;
    if ([session respondsToSelector:@selector(setPreferredInputNumberOfChannels:error:)]) {
        [session setPreferredInputNumberOfChannels:1 error:nil];
    }
}
- (BOOL)configureEchoCancelledInputForSession:(AVAudioSession *)session settings:(MLAudioSettings)settings {
    if (@available(iOS 18.2, *)) {
        if (![session respondsToSelector:@selector(setPrefersEchoCancelledInput:error:)]) return NO;
        if (!settings.enablePreprocessor) {
            [self resetPreferredBuiltInMicrophoneForSession:session];
            if ([session respondsToSelector:@selector(isEchoCancelledInputAvailable)] && session.isEchoCancelledInputAvailable) {
                NSError *ecError=nil;
                if ([session setPrefersEchoCancelledInput:YES error:&ecError]) {
                    return YES;
                }
                if (ecError) NSLog(@"Hardware echo-cancelled input unavailable: %@",ecError);
            }
            return NO;
        }
        [session setPrefersEchoCancelledInput:NO error:nil];
    }
    return NO;
}
- (void)start {
    NSAssert(NSThread.isMainThread,@"Audio lifecycle runs on the main thread");
    if(_enginePhase==MLAudioEnginePhase::Failed){_enginePhase=MLAudioEnginePhase::Idle;_engineRetryCount=0;}
    if (!_wantRunning) { _engineRetryCount=0; _engineRecoveryCount=0; _engineRecoveryWindow=0; }
    _wantRunning=YES;
    if (_enginePhase!=MLAudioEnginePhase::Idle || [self isSessionTransitioning] || _interrupted || _engineRetryTimer) return;
    if (AVAudioApplication.sharedInstance.recordPermission==AVAudioApplicationRecordPermissionUndetermined) {
        if (_permissionRequested) return;
        _permissionRequested=YES;
        [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_permissionRequested=NO;
                if (granted && self->_wantRunning) [self start];
            });
        }]; return;
    }
    if (AVAudioApplication.sharedInstance.recordPermission!=AVAudioApplicationRecordPermissionGranted) return;
    MLAudioSettings settings=self.settings;
    NSUInteger generation=_lifecycleGeneration;
    _sessionOperation=MLAudioSessionOperation::Activating;
    dispatch_async(_sessionQueue, ^{
        AVAudioSession *session=AVAudioSession.sharedInstance;
        NSError *error=nil;
        BOOL bluetoothA2DPBypass=MLUsesBluetoothA2DPBypass(session, settings.preferBluetoothHFP);
        self->_bluetoothA2DPBypass.store(bluetoothA2DPBypass);
        BOOL useVoiceProcessing=settings.enablePreprocessor && !bluetoothA2DPBypass;
        // Keep A2DP Hi-Fi output + iPhone mic when Bluetooth headphones are connected unless HFP is opted in.
        AVAudioSessionCategoryOptions options=bluetoothA2DPBypass
            ? AVAudioSessionCategoryOptionAllowBluetoothA2DP
            : (settings.preferBluetoothHFP ? AVAudioSessionCategoryOptionAllowBluetoothHFP : AVAudioSessionCategoryOptionAllowBluetoothA2DP);
        if (MLShouldMixWithOthers(settings)) options|=AVAudioSessionCategoryOptionMixWithOthers;
        if (!settings.preferReceiverOverSpeaker) options|=AVAudioSessionCategoryOptionDefaultToSpeaker;
        NSString *mode=useVoiceProcessing
            ? AVAudioSessionModeVoiceChat
            : AVAudioSessionModeDefault;
        if (![session setCategory:AVAudioSessionCategoryPlayAndRecord mode:mode options:options error:&error]) {
            [self completeActivation:NO error:error generation:generation settings:settings]; return;
        }
        BOOL hardwareAEC=NO;
        if (bluetoothA2DPBypass) {
            if (@available(iOS 18.2, *)) {
                if ([session respondsToSelector:@selector(setPrefersEchoCancelledInput:error:)]) {
                    [session setPrefersEchoCancelledInput:NO error:nil];
                }
            }
            [self resetPreferredBuiltInMicrophoneForSession:session];
            [self selectPreferredInputForSession:session preferBuiltInMic:YES];
            if ([session respondsToSelector:@selector(setPreferredInputNumberOfChannels:error:)]) {
                [session setPreferredInputNumberOfChannels:1 error:nil];
            }
        } else {
            [self selectPreferredInputForSession:session preferBuiltInMic:NO];
            hardwareAEC=[self configureEchoCancelledInputForSession:session settings:settings];
        }
        if (![session setPreferredSampleRate:48000 error:&error] || ![session setPreferredIOBufferDuration:MLPreferredIOBufferDuration(settings) error:&error]) {
            [self completeActivation:NO error:error generation:generation settings:settings]; return;
        }
        if (!bluetoothA2DPBypass && !hardwareAEC) {
            [self configurePreferredBuiltInMicrophoneForSession:session settings:settings];
        }
        NSError *alertPreferenceError=nil;
        if (![session setPrefersNoInterruptionsFromSystemAlerts:YES error:&alertPreferenceError])
            NSLog(@"Audio alert interruption preference unavailable: %@",alertPreferenceError);
        // The older SDK used by CI and iOS 18–26 use the same serialized background fallback.
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
        if (@available(iOS 27.0, *)) {
          if ([self usesAsynchronousSessionAPI]) {
            [session activateWithOptions:AVAudioSessionActivationOptionNone completionHandler:^(BOOL active, NSError *activationError) {
                if (active && bluetoothA2DPBypass) {
                    dispatch_async(self->_sessionQueue, ^{
                        [self selectPreferredInputForSession:AVAudioSession.sharedInstance preferBuiltInMic:YES];
                        [self completeActivation:active error:activationError generation:generation settings:settings];
                    });
                    return;
                }
                [self completeActivation:active error:activationError generation:generation settings:settings];
            }];
            return;
          }
        }
#endif
        BOOL active=[session setActive:YES error:&error];
        if (active && bluetoothA2DPBypass) {
            [self selectPreferredInputForSession:session preferBuiltInMic:YES];
        }
        [self completeActivation:active error:error generation:generation settings:settings];
    });
}
- (void)completeActivation:(BOOL)active error:(NSError *)error generation:(NSUInteger)generation settings:(MLAudioSettings)settings {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_sessionOperation=MLAudioSessionOperation::None;
        // A failed activation does not prove a previously active session was released.
        self->_sessionActive=self->_sessionActive || active;
        if (generation!=self->_lifecycleGeneration || !self->_wantRunning || self->_interrupted) {
            if (self->_sessionActive) [self deactivateSession];
            else if (self->_wantRunning && !self->_interrupted) [self start];
            return;
        }
        if (!active) { NSLog(@"Audio session failed: %@",error); return; }
        [self syncSystemInputMute:self->_localMuted.load()];
        if(MLRequiresGraphRebuild(settings,self.settings)){self->_notifyRestart=YES;[self restart];return;}
        [self prepareEngineWithSettings:settings];
    });
}
- (void)deactivateSession {
    NSAssert(NSThread.isMainThread,@"Audio lifecycle runs on the main thread");
    if ([self isSessionTransitioning] || !_sessionActive || _enginePhase!=MLAudioEnginePhase::Idle) return;
    _sessionOperation=MLAudioSessionOperation::Deactivating;
    void (^completed)(BOOL,NSError *)=^(BOOL inactive,NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_sessionOperation=MLAudioSessionOperation::None;
            self->_sessionActive=!inactive;
            if (!inactive) NSLog(@"Audio session deactivation failed: %@",error);
            if (self->_wantRunning && !self->_interrupted) [self start];
        });
    };
    dispatch_async(_sessionQueue, ^{
        AVAudioSession *session=AVAudioSession.sharedInstance;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
        if (@available(iOS 27.0, *)) {
          if ([self usesAsynchronousSessionAPI]) {
            [session deactivateWithOptions:AVAudioSessionDeactivationOptionNotifyOthersOnDeactivation completionHandler:completed];
            return;
          }
        }
#endif
        NSError *error=nil;
        BOOL inactive=[session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:&error];
        completed(inactive,error);
    });
}
// Lifecycle decisions stay on main; graph/DSP work never waits there.
- (void)prepareEngineWithSettings:(MLAudioSettings)settings {
    NSAssert(NSThread.isMainThread,@"Graph transitions belong to the main thread");
    if(_enginePhase!=MLAudioEnginePhase::Idle || !_wantRunning || _interrupted)return;
    _enginePhase=MLAudioEnginePhase::Preparing;
    size_t generation=++_generation;
    dispatch_async(_queue,^{
        if(generation!=self->_generation)return;
        // Use the start result; a transient isRunning snapshot is not a startup failure.
        BOOL ready=[self startEngineWithSettings:settings];
        if(!ready)return;
        dispatch_async(dispatch_get_main_queue(),^{
            if(generation!=self->_generation || self->_enginePhase!=MLAudioEnginePhase::Preparing)return;
            if(MLRequiresGraphRebuild(settings,self.settings)){[self restart];return;}
            self->_appliedEngineSettings=settings;
            self->_enginePhase=MLAudioEnginePhase::Running;self->_running=true;self->_engineRetryCount=0;
            [self refreshHardwareEchoCancellationState];
            [self startCaptureMonitor];
            if(self->_notifyRestart){self->_notifyRestart=NO;[NSNotificationCenter.defaultCenter postNotificationName:MLAudioDidRestartNotification object:self];}
        });
    });
}
- (AVAudioEngine *)makeAudioEngine { return [AVAudioEngine new]; }
- (BOOL)startEngineWithSettings:(MLAudioSettings)settings {
    NSAssert(!NSThread.isMainThread,@"Audio graph construction must not block the UI");
    NSUInteger generation=_generation;
    NSError *error=nil;
    _engine=[self makeAudioEngine];
    _engine.autoShutdownEnabled=NO;
    BOOL useVoiceProcessing=settings.enablePreprocessor && !_bluetoothA2DPBypass.load();
    if (![self configureVoiceProcessingForInput:_engine.inputNode settings:settings error:&error]) { [self engineStartupFailed:error]; return NO; }
    _format=[[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO];
    if (useVoiceProcessing) {
        if ([_engine respondsToSelector:@selector(outputNode)]) {
            AVAudioOutputNode *output=_engine.outputNode;
            if ([output respondsToSelector:@selector(isVoiceProcessingEnabled)] &&
                [output respondsToSelector:@selector(setVoiceProcessingEnabled:error:)] &&
                !output.isVoiceProcessingEnabled) {
                [output setVoiceProcessingEnabled:YES error:nil];
            }
        }
    }
    if (settings.enablePreprocessor &&
        [_engine respondsToSelector:@selector(attachNode:)] &&
        [_engine respondsToSelector:@selector(connect:to:format:)]) {
        _playbackMixer=[AVAudioMixerNode new];
        [_engine attachNode:_playbackMixer];
        [_engine connect:_playbackMixer to:_engine.mainMixerNode format:_format];
    }
    if (settings.enableSideTone && settings.sidetoneVolume>0) {
        _sidetone=[AVAudioPlayerNode new]; [_engine attachNode:_sidetone];
        [_engine connect:_sidetone to:_engine.mainMixerNode format:_format];
    }
    MLAudioSettings current=self.settings;
    _engine.mainMixerNode.outputVolume=current.volume;
    AVAudioFormat *input=[_engine.inputNode outputFormatForBus:0];
    if (input.sampleRate<=0 || !input.channelCount) {
        [self engineStartupFailed:[NSError errorWithDomain:@"MLAudio" code:1 userInfo:@{NSLocalizedDescriptionKey:@"Microphone input format is not ready"}]];
        return NO;
    }
    _converter=[[AVAudioConverter alloc] initFromFormat:input toFormat:_format];
    if (!_converter) {
        [self engineStartupFailed:[NSError errorWithDomain:@"MLAudio" code:2 userInfo:@{NSLocalizedDescriptionKey:@"Audio conversion unavailable"}]];
        return NO;
    }
    _converter.sampleRateConverterQuality=AVAudioQualityHigh;
    _converter.sampleRateConverterAlgorithm=AVSampleRateConverterAlgorithm_Normal;
    _converter.downmix=NO;
    _converter.channelMap=@[@0];
    [self prepareEncoderWithSettings:current];
    if(generation!=_generation)return NO;
    uint64_t tapBaseline=_tapCount;
    __weak MLAudio *weakSelf=self;
    auto buffers=std::make_shared<MLCaptureBufferQueue>(input,8192);
    if (!buffers->valid) {
        [self engineStartupFailed:[NSError errorWithDomain:@"MLAudio" code:3 userInfo:@{NSLocalizedDescriptionKey:@"Microphone buffers unavailable"}]];
        return NO;
    }
    _captureSource=dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD,0,0,_queue);
    dispatch_source_t captureSource=_captureSource;
    dispatch_source_set_event_handler(captureSource, ^{
        MLAudio *audio=weakSelf;
        if (!audio || !audio->_running || generation!=audio->_generation) return;
        // Bound each drain so playback, settings and teardown can share the queue.
        for (size_t count=0;count<MLCaptureBufferQueue::slotCount;++count) {
            if (!audio->_running || generation!=audio->_generation) break;
            auto *slot=buffers->front(); if (!slot) break;
            slot->buffer.frameLength=slot->frames;
            [audio capture:slot->buffer];
            buffers->pop();
        }
        if (buffers->front()) dispatch_source_merge_data(audio->_captureSource,1);
    });
    dispatch_resume(captureSource);
    BOOL useSinkNode=[_engine respondsToSelector:@selector(attachNode:)] && [_engine respondsToSelector:@selector(connect:to:format:)];
    if (useSinkNode) {
        double inputRate=input.sampleRate;
        AVAudioChannelCount inputChannels=input.channelCount;
        AVAudioSinkNode *sink=[[AVAudioSinkNode alloc] initWithReceiverBlock:^OSStatus(const AudioTimeStamp *timestamp, AVAudioFrameCount frameCount, const AudioBufferList *inputData) {
            (void)timestamp;
            MLAudio *audio=weakSelf; if (!audio || generation!=audio->_generation) return noErr;
            if (audio->_tapCount.fetch_add(1)==tapBaseline) {
                UInt32 bufCount=inputData ? inputData->mNumberBuffers : 0;
                UInt32 bufBytes=(inputData && bufCount>0) ? inputData->mBuffers[0].mDataByteSize : 0;
                dispatch_async(audio->_queue, ^{
                    if (generation==audio->_generation) NSLog(@"Microphone sink callbacks started: %u frames at %.0f Hz, ch=%u, buffers=%u, buf0Bytes=%u",frameCount,inputRate,(unsigned)inputChannels,(unsigned)bufCount,(unsigned)bufBytes);
                });
            }
            if (!audio->_captureNeeded || !inputData || !frameCount) return noErr;
            AVAudioFrameCount offset=0;
            while (offset<frameCount) {
                AVAudioFrameCount count=std::min(buffers->capacity,frameCount-offset);
                if (!buffers->push(*inputData,count,offset)) break;
                offset+=count;
            }
            dispatch_source_merge_data(captureSource,1);
            return noErr;
        }];
        _captureSink=sink;
        [_engine attachNode:sink];
        [_engine connect:_engine.inputNode to:sink format:input];
    } else {
        AVAudioFrameCount tapFrames = settings.audioPerPacket <= 1 ? 480 : 960;
        [_engine.inputNode installTapOnBus:0 bufferSize:tapFrames format:input block:^(AVAudioPCMBuffer *buffer,AVAudioTime *time) {
            (void)time;
            MLAudio *audio=weakSelf; if (!audio || generation!=audio->_generation) return;
            // Count callback delivery even when mute/PTT intentionally skips DSP.
            if (audio->_tapCount.fetch_add(1)==tapBaseline) {
                AVAudioFrameCount frames=buffer.frameLength;
                double rate=buffer.format.sampleRate;
                dispatch_async(audio->_queue, ^{
                    if (generation==audio->_generation) NSLog(@"Microphone callbacks started: %u frames at %.0f Hz",frames,rate);
                });
            }
            if (!audio->_captureNeeded) return;
            AVAudioFrameCount frames=buffer.frameLength, offset=0;
            const AudioBufferList *inputBuffers=buffer.audioBufferList;
            while (offset<frames) {
                AVAudioFrameCount count=std::min(buffers->capacity,frames-offset);
                if (!buffers->push(*inputBuffers,count,offset)) break;
                offset+=count;
            }
            if (frames) dispatch_source_merge_data(captureSource,1);
        }];
    }
    _tapInstalled=YES;
    if(generation!=_generation)return NO;
    [_engine prepare];
    if (![_engine startAndReturnError:&error]) { [self engineStartupFailed:error]; return NO; }
    [_sidetone play];
    [self syncVoiceProcessingInputMute];
    AVAudioSession *session=AVAudioSession.sharedInstance;
    BOOL echoCancelled=NO;
    if (@available(iOS 18.2, *)) {
        if ([session respondsToSelector:@selector(isEchoCancelledInputEnabled)]) {
            echoCancelled=session.isEchoCancelledInputEnabled;
        }
    }
    double sessionRate=[session respondsToSelector:@selector(sampleRate)] ? session.sampleRate : 0.0;
    double ioBufMs=[session respondsToSelector:@selector(IOBufferDuration)] ? session.IOBufferDuration * 1000.0 : 0.0;
    NSMutableArray *inPorts=[NSMutableArray array], *outPorts=[NSMutableArray array];
    if ([session respondsToSelector:@selector(currentRoute)]) {
        AVAudioSessionRouteDescription *route=session.currentRoute;
        for (AVAudioSessionPortDescription *p in route.inputs) [inPorts addObject:p.portType ?: @""];
        for (AVAudioSessionPortDescription *p in route.outputs) [outPorts addObject:p.portType ?: @""];
    }
    [self updateHardwareEchoCancellationActive:(!settings.enablePreprocessor && echoCancelled)];
    NSLog(@"Audio started: category=%@, mode=%@, options=%lu, voiceProcessing=%d, btBypass=%d, echoCancelledInput=%d, inRate=%.0f, inCh=%u, inFmt=%ld, interleaved=%d, hasLayout=%d, direct48k=%d, sessionRate=%.0f, ioBufMs=%.1f, routeIn=%@, routeOut=%@",
          session.category,session.mode,(unsigned long)session.categoryOptions,useVoiceProcessing,_bluetoothA2DPBypass.load(),echoCancelled,
          input.sampleRate,(unsigned)input.channelCount,(long)input.commonFormat,input.isInterleaved,input.channelLayout!=nil,
          MLCanReadMonoFloat48kDirectly(input),sessionRate,ioBufMs,[inPorts componentsJoinedByString:@","],[outPorts componentsJoinedByString:@","]);

    return YES;
}
- (void)applyVoiceDuckingConfigurationForInput:(AVAudioInputNode *)input settings:(MLAudioSettings)settings {
    if (![input respondsToSelector:@selector(setVoiceProcessingOtherAudioDuckingConfiguration:)]) return;
    input.voiceProcessingOtherAudioDuckingConfiguration = MLVoiceDuckingConfiguration(settings);
}
- (BOOL)configureVoiceProcessingForInput:(AVAudioInputNode *)input settings:(MLAudioSettings)settings error:(NSError **)error {
    if (!settings.enablePreprocessor || _bluetoothA2DPBypass.load()) return YES;
    if (![input setVoiceProcessingEnabled:YES error:error]) return NO;
    input.voiceProcessingBypassed=NO;
    input.voiceProcessingAGCEnabled=YES;
    // VoiceIO detects local and remote speech itself. Lower competing media
    // during speech without continuously ducking it throughout the connection.
    [self applyVoiceDuckingConfigurationForInput:input settings:settings];
    return YES;
}
- (void)syncEncoderControlsWithSettings:(MLAudioSettings)settings {
    if (!_opusEncoder) return;
    uint32_t bitrate=MLTargetOpusBitrate((uint32_t)settings.quality,settings.audioPerPacket,_bandwidthLimit.load());
    int application=MLTargetOpusApplication(settings,bitrate);
    int signal=MLTargetOpusSignal(settings,bitrate);
    int lossPerc=MLTargetOpusPacketLossPerc(settings,bitrate,_networkPacketLossPerc.load());
    // libopus rejects application changes after the first encoded frame until
    // the next OPUS_RESET_STATE. Record it only when applied so the switch is
    // retried at the next utterance boundary instead of being silently lost.
    if (application!=_appliedApplication &&
        opus_encoder_ctl(_opusEncoder,OPUS_SET_APPLICATION(application))==OPUS_OK) {
        _appliedApplication=application;
    }
    if (bitrate!=_appliedBitrate) {
        opus_encoder_ctl(_opusEncoder,OPUS_SET_BITRATE((opus_int32)bitrate));
        _appliedBitrate=bitrate;
    }
    if (signal!=_appliedSignal) {
        opus_encoder_ctl(_opusEncoder,OPUS_SET_SIGNAL(signal));
        _appliedSignal=signal;
    }
    if (lossPerc!=_appliedPacketLossPerc) {
        opus_encoder_ctl(_opusEncoder,OPUS_SET_PACKET_LOSS_PERC(lossPerc));
        _appliedPacketLossPerc=lossPerc;
    }
}
- (void)prepareEncoderWithSettings:(MLAudioSettings)settings {
    if (_opusEncoder) { opus_encoder_destroy(_opusEncoder); _opusEncoder=nullptr; }
    int opusErr=OPUS_OK;
    uint32_t initialBitrate=MLTargetOpusBitrate((uint32_t)settings.quality,settings.audioPerPacket,_bandwidthLimit.load());
    int initialApplication=MLTargetOpusApplication(settings,initialBitrate);
    _opusEncoder=opus_encoder_create(48000,1,initialApplication,&opusErr);
    if (opusErr!=OPUS_OK || !_opusEncoder) {
        if (_opusEncoder) { opus_encoder_destroy(_opusEncoder); _opusEncoder=nullptr; }
    } else {
        opus_encoder_ctl(_opusEncoder,OPUS_SET_VBR(1));
        opus_encoder_ctl(_opusEncoder,OPUS_SET_VBR_CONSTRAINT(0));
        opus_encoder_ctl(_opusEncoder,OPUS_SET_COMPLEXITY(10));
        opus_encoder_ctl(_opusEncoder,OPUS_SET_MAX_BANDWIDTH(OPUS_BANDWIDTH_FULLBAND));
        opus_encoder_ctl(_opusEncoder,OPUS_SET_INBAND_FEC(settings.opusForceCELTMode ? 0 : 1));
        _appliedApplication=initialApplication;
        _appliedBitrate=0;
        _appliedSignal=0;
        _appliedPacketLossPerc=-1;
        [self syncEncoderControlsWithSettings:settings];
    }
    if (_preprocessor) speex_preprocess_state_destroy(_preprocessor);
    _preprocessor=nullptr;
    [self configureActivityDetectorWithSettings:settings];
    // A graph rebuild on the same connection must keep voice sequence numbers.
    _captureHPF.reset();
    _pending.clear(); _vadPreRoll.clear(); _transmitting=NO; _vadHold.reset();
    _processingLogBaseline=_processedCount;
}
- (void)configureActivityDetectorWithSettings:(MLAudioSettings)settings {
    BOOL required=settings.enablePreprocessor && settings.vadKind==MLVADKindSignalToNoise;
    if (!required) {
        if (_preprocessor) speex_preprocess_state_destroy(_preprocessor);
        _preprocessor=nullptr; _speech=0;
        return;
    }
    if (_preprocessor) return;
    // The optional legacy SNR detector analyses a copy; it never processes
    // the PCM sent to Opus. Do not apply a second denoiser or AGC to VoiceIO.
    if (required) {
        _preprocessor=speex_preprocess_state_init(480,48000);
        if (_preprocessor) {
            int disabled=0;
            speex_preprocess_ctl(_preprocessor,SPEEX_PREPROCESS_SET_DENOISE,&disabled);
            speex_preprocess_ctl(_preprocessor,SPEEX_PREPROCESS_SET_AGC,&disabled);
        }
    }
}
- (void)startPlaybackCleanup {
    if (_cleanupTimer || !_players.count) return;
    __weak MLAudio *weakSelf=self;
    _cleanupTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,_queue);
    dispatch_source_set_timer(_cleanupTimer,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),NSEC_PER_SEC,100*NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_cleanupTimer, ^{
        MLAudio *audio=weakSelf; if (!audio) return;
        NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        for (NSNumber *session in audio->_players.allKeys) {
            MLPlayback *playback=audio->_players[session];
            NSTimeInterval idle=now-playback.lastPacket;
            if (idle>15 && !playback->idleResetDone) {
                playback->idleResetDone=YES;
                [playback disarmJitterTimer];
                [playback disarmGuardTimer];
                playback->jitter=MLAdaptiveJitterBuffer();
                playback->decoder->reset();
                playback->playoutEndUptime=0.0;
                playback->needsFadeIn=YES;
                playback->utteranceEnded=YES;
                playback->lastSample=0.f;
                MLConnection *connection=audio->_connection;
                dispatch_async(dispatch_get_main_queue(), ^{ [connection.model setTalkState:MLTalkStatePassive forSession:session.unsignedIntegerValue]; });
            }
            if (idle>300) {
                [playback cancelTimers];
                if(playback.player){[playback.player stop];[audio->_engine detachNode:playback.player];}
                [audio->_players removeObjectForKey:session];
            }
        }
        if (!audio->_players.count) { dispatch_source_cancel(audio->_cleanupTimer); audio->_cleanupTimer=nil; }
    }); dispatch_resume(_cleanupTimer);
}
- (void)stop {
    NSAssert(NSThread.isMainThread,@"Audio lifecycle runs on the main thread");
    _wantRunning=NO;_notifyRestart=NO;_meterOwnsCapture=false;++_lifecycleGeneration;
    [self syncSystemInputMute:NO];
    [self stopEngineWithCompletion:^{[self deactivateSession];}];
}
- (void)stopEngineWithCompletion:(dispatch_block_t)completion {
    NSAssert(NSThread.isMainThread,@"Graph transitions belong to the main thread");
    if(completion)[_engineStopCompletions addObject:[completion copy]];
    _running=false;
    [self updateHardwareEchoCancellationActive:NO];
    [_captureMonitorTimer invalidate];_captureMonitorTimer=nil;_captureMonitorInterval=0;
    [_engineRetryTimer invalidate];_engineRetryTimer=nil;
    if(_enginePhase==MLAudioEnginePhase::Stopping)return;
    _enginePhase=MLAudioEnginePhase::Stopping;++_generation;
    dispatch_async(_queue,^{
        if(self->_cleanupTimer){dispatch_source_cancel(self->_cleanupTimer);self->_cleanupTimer=nil;}
        if(self->_captureSink){
            if([self->_engine respondsToSelector:@selector(disconnectNodeInput:)])[self->_engine disconnectNodeInput:self->_captureSink];
            [self->_engine detachNode:self->_captureSink];
            self->_captureSink=nil;
            self->_tapInstalled=NO;
        } else if(self->_tapInstalled){[self->_engine.inputNode removeTapOnBus:0];self->_tapInstalled=NO;}
        if(self->_captureSource){dispatch_source_cancel(self->_captureSource);self->_captureSource=nil;}
        [self->_engine stop];
        if(self->_transmitting)[self->_connection sendOpus:[NSData data] sequence:self->_sequence terminator:YES];
        MLConnection *connection=self->_connection;
        dispatch_async(dispatch_get_main_queue(),^{
            MLUser *me=connection.model.connectedUser;
            if (me) [connection.model setTalkState:MLTalkStatePassive forSession:me.session];
        });
        for(MLPlayback *playback in self->_players.allValues){[playback cancelTimers];[playback.player stop];}
        [self->_players removeAllObjects];
        if(self->_opusEncoder){opus_encoder_destroy(self->_opusEncoder);self->_opusEncoder=nullptr;}
        self->_appliedBitrate=0;self->_appliedApplication=0;self->_appliedSignal=0;self->_appliedPacketLossPerc=-1;
        if(self->_preprocessor)speex_preprocess_state_destroy(self->_preprocessor);
        self->_preprocessor=nullptr;self->_captureHPF.reset();self->_pending.clear();self->_vadPreRoll.clear();self->_transmitting=NO;self->_vadHold.reset();
        [self->_sidetoneFreeBuffers removeAllObjects];self->_sidetoneInFlight=0;
        if (self->_playbackMixer) {
            if ([self->_engine respondsToSelector:@selector(disconnectNodeInput:)]) [self->_engine disconnectNodeInput:self->_playbackMixer];
            if ([self->_engine respondsToSelector:@selector(detachNode:)]) [self->_engine detachNode:self->_playbackMixer];
            self->_playbackMixer=nil;
        }
        self->_sidetone=nil;self->_converter=nil;self->_convertedInput=nil;self->_engine=nil;
        dispatch_async(dispatch_get_main_queue(),^{
            self->_enginePhase=MLAudioEnginePhase::Idle;
            NSArray<dispatch_block_t> *completions=[self->_engineStopCompletions copy];[self->_engineStopCompletions removeAllObjects];
            for(dispatch_block_t finish in completions)finish();
            // A start/resume can arrive while the old graph is being retired.
            if(self->_wantRunning && !self->_interrupted && !self->_engineRetryTimer && ![self isSessionTransitioning] && self->_enginePhase==MLAudioEnginePhase::Idle)[self start];
        });
    });
}
- (void)engineStartupFailed:(NSError *)error {
    if(!NSThread.isMainThread){
        size_t generation=_generation;
        dispatch_async(dispatch_get_main_queue(),^{if(generation==self->_generation && self->_enginePhase==MLAudioEnginePhase::Preparing)[self engineStartupFailed:error];});return;
    }
    NSLog(@"Audio engine startup failed: %@",error);
    NSUInteger lifecycle=_lifecycleGeneration;
    [self stopEngineWithCompletion:^{
        if(lifecycle!=self->_lifecycleGeneration || !self->_wantRunning || self->_interrupted)return;
        if(self->_engineRetryCount>=5){self->_enginePhase=MLAudioEnginePhase::Failed;return;}
        ++self->_engineRetryCount;
        NSTimeInterval delay=std::min(.5 * self->_engineRetryCount,2.0);__weak MLAudio *weakSelf=self;
        self->_engineRetryTimer=[NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer){
            MLAudio *audio=weakSelf;if(!audio || timer!=audio->_engineRetryTimer)return;
            audio->_engineRetryTimer=nil;
            if(lifecycle==audio->_lifecycleGeneration && audio->_wantRunning && !audio->_interrupted)[audio start];
        }];
        [NSRunLoop.mainRunLoop addTimer:self->_engineRetryTimer forMode:NSRunLoopCommonModes];
    }];
}
- (void)restart {
    BOOL wanted=_wantRunning || _running; [self stop];
    if (wanted) { _notifyRestart=YES; [self start]; }
}
- (void)beginAudioInterruptionWithInactiveSession:(BOOL)inactive {
    NSAssert(NSThread.isMainThread,@"Audio lifecycle runs on the main thread");
    _interrupted=YES;
    BOOL wanted=_wantRunning;
    [self setForceTransmit:NO];
    if (inactive) _sessionActive=NO;
    [self stop]; _wantRunning=wanted; _notifyRestart=wanted;
}
- (void)endAudioInterruptionMayResume:(BOOL)mayResume allowActivationRetry:(BOOL)allowRetry {
    NSAssert(NSThread.isMainThread,@"Audio lifecycle runs on the main thread");
    // Modern recommendations can also arrive after a rejected activation.
    // Legacy late end events must not interfere with an explicit recovery.
    if (!_interrupted && !(allowRetry && mayResume && _wantRunning && !self.isRunning && ![self isSessionTransitioning])) return;
    _interrupted=NO;
    BOOL wanted=_wantRunning &&
        (![self.delegate respondsToSelector:@selector(audioShouldBeRunning:)] || [self.delegate audioShouldBeRunning:self]);
    _wantRunning=wanted;
    // A connected conversation has an ongoing input/output intent, unlike a
    // paused media player. Once the interruption ends, try activating once even
    // without the media-playback hint. The system can still refuse activation.
    if (wanted && (mayResume || _connection!=nil)) [self start];
}
- (void)interrupted:(NSNotification *)notification {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSNumber *typeValue=notification.userInfo[AVAudioSessionInterruptionTypeKey];
        if (!typeValue) return;
        NSUInteger type=typeValue.unsignedIntegerValue;
        if (type==AVAudioSessionInterruptionTypeBegan) {
            NSLog(@"Audio interrupted (legacy), connected=%d",self->_connection!=nil);
            [self beginAudioInterruptionWithInactiveSession:NO];
        } else if (type==AVAudioSessionInterruptionTypeEnded) {
            BOOL mayResume=([notification.userInfo[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue] & AVAudioSessionInterruptionOptionShouldResume)!=0;
            NSLog(@"Audio interruption ended (legacy), resume=%d",mayResume);
            [self endAudioInterruptionMayResume:mayResume allowActivationRetry:NO];
        }
    });
}
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
- (void)sessionBecameInactive:(NSNotification *)notification {
    if (@available(iOS 27.0, *)) {
        AVAudioSessionDeactivationContext *context=notification.userInfo[AVAudioSessionDeactivationContextKey];
        if (!context || context.source!=AVAudioSessionDeactivationSourceSystem) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSLog(@"Audio session interrupted by system, reason=%lu, connected=%d",(unsigned long)context.interruptionContext.reason,self->_connection!=nil);
            [self beginAudioInterruptionWithInactiveSession:YES];
        });
    }
}
- (void)sessionMayResume:(NSNotification *)notification {
    if (@available(iOS 27.0, *)) {
        AVAudioSessionResumptionContext *context=notification.userInfo[AVAudioSessionResumptionContextKey];
        if (!context) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL mayResume=context.recommendation==AVAudioSessionResumptionRecommendationShouldResume;
            NSLog(@"Audio session resumption recommendation=%ld, connected=%d",(long)context.recommendation,self->_connection!=nil);
            [self endAudioInterruptionMayResume:mayResume allowActivationRetry:YES];
        });
    }
}
#endif
- (void)routeChanged:(NSNotification *)notification {
    NSUInteger reason=[notification.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
    if (reason==AVAudioSessionRouteChangeReasonNewDeviceAvailable ||
        reason==AVAudioSessionRouteChangeReasonOldDeviceUnavailable ||
        reason==AVAudioSessionRouteChangeReasonOverride) {
        AVAudioSession *session=AVAudioSession.sharedInstance;
        MLAudioSettings settings=self.settings;
        BOOL wantBypass=MLUsesBluetoothA2DPBypass(session, settings.preferBluetoothHFP);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_wantRunning || [self isSessionTransitioning] || self->_interrupted || [self isChangingEngine]) return;
            if (self->_enginePhase==MLAudioEnginePhase::Running && wantBypass!=self->_bluetoothA2DPBypass.load()) {
                NSLog(@"Bluetooth audio route changed (btBypass=%d -> %d); rebuilding audio session",self->_bluetoothA2DPBypass.load(),wantBypass);
                [self restart];
                return;
            }
            if (reason==AVAudioSessionRouteChangeReasonNewDeviceAvailable || reason==AVAudioSessionRouteChangeReasonOldDeviceUnavailable) {
                if (self->_enginePhase==MLAudioEnginePhase::Running) {
                    AVAudioEngine *engine=self->_engine;
                    if (engine && engine.isRunning) {
                        NSUInteger lifecycle=self->_lifecycleGeneration;
                        size_t generation=self->_generation;
                        dispatch_async(self->_queue, ^{
                            if (generation!=self->_generation || !self->_converter) return;
                            if (![[engine.inputNode outputFormatForBus:0] isEqual:self->_converter.inputFormat]) {
                                dispatch_async(dispatch_get_main_queue(), ^{
                                    if (lifecycle==self->_lifecycleGeneration && generation==self->_generation && self->_engine==engine && ![self isChangingEngine] && ![self isSessionTransitioning]) {
                                        [self restart];
                                    }
                                });
                            }
                        });
                    } else {
                        [self recoverStoppedEngine];
                    }
                } else {
                    [self start];
                }
            }
        });
    }
    if (reason==AVAudioSessionRouteChangeReasonNewDeviceAvailable ||
        reason==AVAudioSessionRouteChangeReasonOldDeviceUnavailable ||
        reason==AVAudioSessionRouteChangeReasonOverride ||
        reason==AVAudioSessionRouteChangeReasonCategoryChange) {
        MLAudioSettings settings=self.settings;
        if (!settings.enablePreprocessor) {
            dispatch_async(_sessionQueue, ^{
                // Bluetooth A2DP split routing explicitly disables echo-cancelled input;
                // re-enabling it on every route notification fights that configuration.
                if (self->_running.load() && !self->_bluetoothA2DPBypass.load()) {
                    [self configureEchoCancelledInputForSession:AVAudioSession.sharedInstance settings:settings];
                }
                [self refreshHardwareEchoCancellationState];
            });
        } else {
            [self refreshHardwareEchoCancellationState];
        }
    }
}
- (void)recoverStoppedEngine {
    NSAssert(NSThread.isMainThread,@"Audio recovery runs on the main thread");
    if (!_wantRunning || _interrupted || [self isSessionTransitioning] || _enginePhase!=MLAudioEnginePhase::Running || !_engine || _engine.isRunning) return;
    if (![self consumeEngineRecoveryAttempt]) return;
    _enginePhase=MLAudioEnginePhase::Recovering; _running=false;
    // Resume the existing graph without toggling AVAudioSession or recreating Voice Processing.
    AVAudioEngine *engine=_engine;
    NSUInteger lifecycle=_lifecycleGeneration;
    size_t generation=_generation;
    dispatch_async(_queue, ^{
        if (generation!=self->_generation) return;
        NSError *error=nil;
        BOOL formatChanged=self->_converter && ![[engine.inputNode outputFormatForBus:0] isEqual:self->_converter.inputFormat];
        BOOL restored=NO;
        if (!formatChanged) {
            [engine prepare];
            restored=[engine startAndReturnError:&error];
            if (restored) {
                // A configuration change can drop scheduled buffers without completion
                // callbacks. Flush so queued-time accounting and in-flight counts restart
                // from zero instead of forcing a hard reset (pop) or muting sidetone.
                [self->_sidetone stop];
                [self->_sidetone play];
                for (MLPlayback *playback in self->_players.allValues) {
                    [playback disarmJitterTimer];
                    [playback disarmGuardTimer];
                    if (!playback.player) continue;
                    [playback.player stop];
                    playback->playoutEndUptime=0.0; ++playback->generation;
                    playback->decoder->reset(); playback->needsFadeIn=YES; playback->lastSample=0.f;
                    [playback.player play];
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (lifecycle!=self->_lifecycleGeneration || generation!=self->_generation || self->_engine!=engine) return;
            self->_enginePhase=MLAudioEnginePhase::Running;
            if (!self->_wantRunning || self->_interrupted) return;
            if(MLRequiresGraphRebuild(self->_appliedEngineSettings,self.settings)){[self restart];return;}
            if (restored) self->_running=true;
            else [self engineStartupFailed:error];
        });
    });
}
- (BOOL)consumeEngineRecoveryAttempt {
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if (!_engineRecoveryWindow || now-_engineRecoveryWindow>30) { _engineRecoveryWindow=now; _engineRecoveryCount=0; }
    if (_engineRecoveryCount>=3) return NO;
    ++_engineRecoveryCount;
    return YES;
}
- (void)scheduleCaptureMonitorTimerWithInterval:(NSTimeInterval)interval {
    [_captureMonitorTimer invalidate];
    _captureMonitorInterval = interval;
    __weak MLAudio *weakSelf=self;
    _captureMonitorTimer=[NSTimer timerWithTimeInterval:interval repeats:YES block:^(NSTimer *timer) { [weakSelf checkCaptureHealth]; }];
    _captureMonitorTimer.tolerance=interval * .25;
    [NSRunLoop.mainRunLoop addTimer:_captureMonitorTimer forMode:NSRunLoopCommonModes];
}
- (void)updateCaptureMonitorCadence {
    if (_enginePhase!=MLAudioEnginePhase::Running || !_captureMonitorTimer) return;
    NSTimeInterval desired = (_captureNeeded && !_inBackground) ? 2.0 : 10.0;
    if (desired != _captureMonitorInterval) [self scheduleCaptureMonitorTimerWithInterval:desired];
}
- (void)startCaptureMonitor {
    [_captureMonitorTimer invalidate];
    _lastTapSeen=_tapCount; _lastProcessedSeen=_processedCount;
    _tapChangedAt=_processedChangedAt=NSProcessInfo.processInfo.systemUptime;
    _captureWarmup=false;
    NSTimeInterval interval = (_captureNeeded && !_inBackground) ? 2.0 : 10.0;
    [self scheduleCaptureMonitorTimerWithInterval:interval];
}
- (BOOL)captureHasStalled {
    if (_enginePhase!=MLAudioEnginePhase::Running || !_tapInstalled || !_engine) return NO;
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    uint64_t taps=_tapCount, processed=_processedCount;
    BOOL warmup=_captureWarmup.exchange(false);
    if (taps!=_lastTapSeen) { _lastTapSeen=taps; _tapChangedAt=now; }
    if (processed!=_lastProcessedSeen || warmup) {
        _lastProcessedSeen=processed; _processedChangedAt=now;
    }
    NSTimeInterval limit = std::max(4.0, _captureMonitorInterval * 2.0);
    // Quiet PCM is healthy. Only missing callbacks/conversion progress count.
    return now-_tapChangedAt>limit || (_captureNeeded && now-_processedChangedAt>limit);
}
- (void)checkCaptureHealth {
    NSAssert(NSThread.isMainThread,@"Capture recovery runs on the main thread");
    if(!_wantRunning || _interrupted || [self isSessionTransitioning] || _enginePhase!=MLAudioEnginePhase::Running || !_tapInstalled || !_engine)return;
    if(!_engine.isRunning){[self recoverStoppedEngine];return;}
    if(![self captureHasStalled] || ![self consumeEngineRecoveryAttempt])return;
    NSLog(@"Microphone data stalled; rebuilding the audio session");
    _notifyRestart=YES;
    [self stopEngineWithCompletion:^{
        if(self->_sessionActive)[self deactivateSession];
        else if(self->_wantRunning && !self->_interrupted)[self start];
    }];
}
- (void)engineConfigurationChanged:(NSNotification *)notification {
    // AVFAudio delivers this on its own queue; never tear down the engine there.
    // Engine teardown can itself post this notification. Do not retain its object into a block.
    uintptr_t changedEngine=(uintptr_t)(__bridge void *)notification.object;
    size_t generation=_generation;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (! [self isChangingEngine] && generation==self->_generation && changedEngine==(uintptr_t)(__bridge void *)self->_engine) [self recoverStoppedEngine];
    });
}
- (void)mediaReset:(NSNotification *)notification { dispatch_async(dispatch_get_main_queue(), ^{ [self restart]; }); }
- (AVAudioPCMBuffer *)sidetoneBufferWithCapacity:(AVAudioFrameCount)capacity {
    if (!_format) return nil;
    while (_sidetoneFreeBuffers.count) {
        AVAudioPCMBuffer *cached = _sidetoneFreeBuffers.lastObject;
        [_sidetoneFreeBuffers removeLastObject];
        if (cached.frameCapacity >= capacity && [cached.format isEqual:_format]) return cached;
    }
    AVAudioFrameCount allocationCapacity = std::max<AVAudioFrameCount>(capacity, 2880);
    return [[AVAudioPCMBuffer alloc] initWithPCMFormat:_format frameCapacity:allocationCapacity];
}
- (void)recycleSidetoneBuffer:(AVAudioPCMBuffer *)buffer {
    if (buffer && _format && [buffer.format isEqual:_format] && _sidetoneFreeBuffers.count < 16) {
        [_sidetoneFreeBuffers addObject:buffer];
    }
}
- (void)capture:(AVAudioPCMBuffer *)input {
    if (!_captureNeeded) return;
    AVAudioPCMBuffer *converted=input;
    if (!MLCanReadMonoFloat48kDirectly(input.format)) {
        AVAudioFrameCount capacity=(AVAudioFrameCount)ceil(input.frameLength*48000.0/input.format.sampleRate)+64;
        if (!_convertedInput || _convertedInput.frameCapacity<capacity)
            _convertedInput=[[AVAudioPCMBuffer alloc] initWithPCMFormat:_format frameCapacity:capacity];
        converted=_convertedInput;
        converted.frameLength=0;
        __block BOOL supplied=NO;
        NSError *error=nil;
        AVAudioConverterOutputStatus result=[_converter convertToBuffer:converted error:&error withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount requested, AVAudioConverterInputStatus *status) {
            if (supplied) { *status=AVAudioConverterInputStatus_NoDataNow; return nil; }
            supplied=YES; *status=AVAudioConverterInputStatus_HaveData; return input;
        }];
        if (result==AVAudioConverterOutputStatus_Error || !converted.frameLength) return;
    }
    MLAudioSettings settings=self.settings;
    AVAudioFrameCount frameCount=converted.frameLength;
    if (!frameCount) return;
    float * const *channelData=converted.floatChannelData;
    if (!channelData || !channelData[0]) return;
    if (_processedCount.fetch_add(1)==_processingLogBaseline)
        NSLog(@"Microphone PCM processing started: %u frames",frameCount);
    const float *inputSamples=channelData[0];
    size_t previousSize=_pending.size();
    _pending.resize(previousSize+frameCount);
    float *outputSamples=_pending.data()+previousSize;
    BOOL applyBluetoothHPF=settings.enablePreprocessor && _bluetoothA2DPBypass.load();
    for (AVAudioFrameCount i=0;i<frameCount;++i) {
        float raw=inputSamples[i];
        float scaled=std::isfinite(raw) ? (raw*settings.micBoost) : 0.f;
        if (applyBluetoothHPF) scaled=_captureHPF.process(scaled);
        outputSamples[i]=MLSoftLimitSample(scaled);
    }
    size_t samples=(size_t)settings.audioPerPacket*480;
    size_t consumed=0;
    while (_pending.size()-consumed>=samples) {
        float peak=0, probability=0;
        for (size_t offset=0;offset<samples;offset+=480) {
            const float *frame=_pending.data()+consumed+offset;
            if (settings.enablePreprocessor && settings.vadKind==MLVADKindSignalToNoise && _preprocessor) {
                std::array<int16_t,480> analysis;
                for (size_t i=0;i<480;++i) analysis[i]=(int16_t)lrintf(frame[i]*32767.f);
                speex_preprocess_run(_preprocessor,analysis.data()); int percent=0;
                speex_preprocess_ctl(_preprocessor,SPEEX_PREPROCESS_GET_PROB,&percent); probability=std::max(probability,percent/100.f);
            }
            for (size_t i=0;i<480;++i) peak=std::max(peak,std::fabs(frame[i]));
        }
        float db=std::max(-96.f,20.f*log10f(std::max(peak,.000001f)));
        if (db < -55.f) probability=0.f;
        _peak=db; _speech=probability;
        float level=settings.vadKind==MLVADKindSignalToNoise && settings.enablePreprocessor && _preprocessor ? probability : (db+96)/96;
        double packetDuration=(double)samples/48000.0;
        BOOL transmit=NO;
        MLConnection *connection=_connection;
        if (_localMuted) { _vadHold.reset(); transmit=NO; }
        else if (settings.transmitType==MLTransmitTypeContinuous) { _vadHold.reset(); transmit=YES; }
        else if (settings.transmitType==MLTransmitTypeToggle) { _vadHold.reset(); transmit=(BOOL)_forced.load(); }
        else { transmit=_vadHold.evaluate(level,settings.vadMin,settings.vadMax,settings.vadHoldTime,packetDuration); }
        BOOL fadeOpeningFrame=!_transmitting;
        auto encodeAndSend=[&](const float *pcm, size_t count, uint64_t seq) {
            if (!_opusEncoder || !connection) return;
            [self syncEncoderControlsWithSettings:settings];
            const float *inputPCM=pcm;
            std::vector<float> fadedOpening;
            if (fadeOpeningFrame) {
                fadedOpening.assign(pcm,pcm+count);
                MLApplyFadeIn(fadedOpening.data(),(AVAudioFrameCount)count);
                inputPCM=fadedOpening.data();
                fadeOpeningFrame=NO;
            }
            opus_int32 written=opus_encode_float(_opusEncoder,inputPCM,(int)count,reinterpret_cast<unsigned char *>(_encodedBuffer.data()),(opus_int32)_encodedBuffer.size());
            if (written>0) {
                [connection sendOpus:[NSData dataWithBytes:_encodedBuffer.data() length:(NSUInteger)written] sequence:seq terminator:NO];
            }
        };
        if (transmit && connection) {
            if (!_transmitting && settings.transmitType==MLTransmitTypeVAD && !_vadPreRoll.empty()) {
                uint64_t preRollWindow=(uint64_t)(samples/480)*2;
                for (const auto &pre:_vadPreRoll) {
                    if (pre.samples.size()==samples && pre.sequence<_sequence && (_sequence-pre.sequence)<=preRollWindow) {
                        encodeAndSend(pre.samples.data(),pre.samples.size(),pre.sequence);
                    }
                }
            }
            _vadPreRoll.clear();
            encodeAndSend(_pending.data()+consumed,samples,_sequence);
        } else {
            if (_transmitting && connection) {
                NSData *tailData=[NSData data];
                if (_opusEncoder) {
                    std::vector<float> fadeTail(samples,0.f);
                    size_t fadeCount=std::min<size_t>(samples,MLPlaybackFadeFrames);
                    std::memcpy(fadeTail.data(),_pending.data()+consumed,fadeCount*sizeof(float));
                    MLApplyFadeOut(fadeTail.data(),(AVAudioFrameCount)fadeCount);
                    [self syncEncoderControlsWithSettings:settings];
                    opus_int32 written=opus_encode_float(_opusEncoder,fadeTail.data(),(int)samples,reinterpret_cast<unsigned char *>(_encodedBuffer.data()),(opus_int32)_encodedBuffer.size());
                    if (written>0) tailData=[NSData dataWithBytes:_encodedBuffer.data() length:(NSUInteger)written];
                    opus_encoder_ctl(_opusEncoder,OPUS_RESET_STATE);
                }
                [connection sendOpus:tailData sequence:_sequence terminator:YES];
                _vadPreRoll.clear();
            } else if (!_localMuted && settings.transmitType==MLTransmitTypeVAD) {
                _vadPreRoll.push_back({_sequence,std::vector<float>(_pending.begin()+(long)consumed,_pending.begin()+(long)(consumed+samples))});
                size_t maxPreRoll=(settings.audioPerPacket<=2) ? 2 : 1;
                while (_vadPreRoll.size()>maxPreRoll) _vadPreRoll.pop_front();
            } else {
                _vadPreRoll.clear();
            }
        }
        if (transmit!=_transmitting) {
            MLTalkState state=transmit?MLTalkStateTalking:MLTalkStatePassive;
            dispatch_async(dispatch_get_main_queue(), ^{
                MLUser *me=connection.model.connectedUser;
                if (me) [connection.model setTalkState:state forSession:me.session];
            });
        }
        if (settings.enableSideTone && settings.sidetoneVolume>0 && transmit && _sidetone && _sidetoneInFlight<8) {
            AVAudioPCMBuffer *buffer=[self sidetoneBufferWithCapacity:(AVAudioFrameCount)samples];
            if (buffer) {
                buffer.frameLength=(AVAudioFrameCount)samples;
                float *output=buffer.floatChannelData[0];
                for (size_t i=0;i<samples;++i) output[i]=_pending[consumed+i]*settings.sidetoneVolume;
                ++_sidetoneInFlight;
                size_t generation=_generation;
                __weak MLAudio *weakSelf=self;
                [_sidetone scheduleBuffer:buffer completionCallbackType:AVAudioPlayerNodeCompletionDataRendered completionHandler:^(AVAudioPlayerNodeCompletionCallbackType type) {
                    (void)type;
                    MLAudio *audio=weakSelf;
                    if (!audio) return;
                    dispatch_async(audio->_queue, ^{
                        if (generation==audio->_generation) {
                            if (audio->_sidetoneInFlight>0) --audio->_sidetoneInFlight;
                            [audio recycleSidetoneBuffer:buffer];
                        }
                    });
                }];
            }
        }
        _transmitting=transmit; _sequence+=samples/480; consumed+=samples;
    }
    if (consumed==_pending.size()) _pending.clear();
    else if (consumed) _pending.erase(_pending.begin(),_pending.begin()+(long)consumed);
}
- (void)receiveOpus:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence terminator:(BOOL)terminator {
    MLConnection *connection;
    { std::lock_guard guard(_playbackRoutingMutex); connection=_playbackConnection; }
    [self receiveOpus:data session:session sequence:sequence terminator:terminator fromConnection:connection];
}
- (void)receiveOpus:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence terminator:(BOOL)terminator fromConnection:(MLConnection *)connection {
    if (!connection || !_running || _localDeafened) return;
    uint64_t connectionRevision, userRevision;
    { std::lock_guard guard(_playbackRoutingMutex);
      if (connection!=_playbackConnection) return;
      auto user=_userPlaybackStates.find(session);
      if (user!=_userPlaybackStates.end() && user->second.muted) return;
      userRevision=user==_userPlaybackStates.end()?0:user->second.revision;
      connectionRevision=_playbackConnectionRevision; }
    // Bound pending encoded data even if DSP is busy; discard old frames instead
    // of allowing transport bursts to turn into seconds of playback latency.
    if (_queuedPlaybackPackets.fetch_add(1)>=128) { --_queuedPlaybackPackets; return; }
    size_t generation=_generation;
    NSTimeInterval receivedAt=NSProcessInfo.processInfo.systemUptime;
    dispatch_async(_queue, ^{
        --self->_queuedPlaybackPackets;
        if (!self->_running || self->_localDeafened || generation!=self->_generation || NSProcessInfo.processInfo.systemUptime-receivedAt>.25) return;
        { std::lock_guard guard(self->_playbackRoutingMutex);
          auto user=self->_userPlaybackStates.find(session);
          uint64_t current=user==self->_userPlaybackStates.end()?0:user->second.revision;
          if (connectionRevision!=self->_playbackConnectionRevision || connection!=self->_playbackConnection || current!=userRevision || (user!=self->_userPlaybackStates.end() && user->second.muted)) return; }
        [self enqueueOpusFrame:data session:session sequence:sequence terminator:terminator];
    });
}
- (void)enqueueOpusFrame:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence terminator:(BOOL)terminator {
    unsigned frames=data.length ? mumble::Opus::packetFrames(MLBytes(data),48000) : 0;
    if(data.length && (!frames || frames>5760))return;
    MLPlayback *playback=_players[@(session)];
    if(!playback){if(!data.length)return;playback=[MLPlayback new];_players[@(session)]=playback;[self startPlaybackCleanup];}
    playback->idleResetDone=NO;
    const uint8_t *bytes=(const uint8_t *)data.bytes;
    MLAdaptiveJitterBuffer::Packet packet;packet.sequence=sequence;packet.ticks=(frames+479)/480;packet.terminator=terminator;
    if(data.length)packet.bytes.assign(bytes,bytes+data.length);
    double now=NSProcessInfo.processInfo.systemUptime;
    if(playback->jitter.push(std::move(packet),now)){playback.lastPacket=now;[self drainJitterForSession:session playback:playback];}
}
- (void)appendFadeOutTailForPlayback:(MLPlayback *)playback now:(double)now {
    if (!playback || !playback.player || !self->_format) return;
    double unplayed=playback->playoutEndUptime-now;
    if (unplayed>0.001 && std::fabs(playback->lastSample)>1e-4f) {
        AVAudioPCMBuffer *tail=[playback bufferWithFormat:self->_format];
        if (tail) {
            tail.frameLength=MLPlaybackFadeFrames;
            float *samples=tail.floatChannelData[0];
            float startLevel=playback->lastSample;
            for (AVAudioFrameCount i=0;i<MLPlaybackFadeFrames;++i) {
                float gain=0.5f*(1.f+cosf((float)M_PI*((float)i+0.5f)/(float)MLPlaybackFadeFrames));
                samples[i]=startLevel*gain;
            }
            double duration=(double)MLPlaybackFadeFrames/48000.0;
            playback->playoutEndUptime=std::max(now,playback->playoutEndUptime)+duration;
            [self scheduleBuffer:tail forPlayback:playback];
        }
    }
    playback->lastSample=0.f;
    playback->needsFadeIn=YES;
}
- (void)armUnderrunGuardForSession:(NSUInteger)session playback:(MLPlayback *)playback now:(double)now {
    if (!playback || !playback.player || playback->utteranceEnded || std::fabs(playback->lastSample)<=1e-4f || playback->playoutEndUptime<=now) {
        [playback disarmGuardTimer];
        return;
    }
    if (!playback->guardTimer) {
        playback->guardTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,DISPATCH_TIMER_STRICT,_queue);
        __weak MLAudio *weakSelf=self;
        __weak MLPlayback *weakPlayback=playback;
        dispatch_source_set_event_handler(playback->guardTimer, ^{
            MLAudio *audio=weakSelf;
            MLPlayback *pb=weakPlayback;
            if (!audio || !pb) return;
            pb->guardTimerArmed=NO;
            dispatch_source_set_timer(pb->guardTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
            if (audio->_players[@(session)]!=pb || !audio->_running || audio->_localDeafened) return;
            double current=NSProcessInfo.processInfo.systemUptime;
            [audio drainJitterForSession:session playback:pb];
            if (pb->utteranceEnded || std::fabs(pb->lastSample)<=1e-4f) return;
            if (pb->playoutEndUptime-current<=MLPlaybackUnderrunGuardLead+0.004 && pb->jitter.size()==0) {
                [audio appendFadeOutTailForPlayback:pb now:current];
            } else if (pb->playoutEndUptime>current) {
                [audio armUnderrunGuardForSession:session playback:pb now:current];
            }
        });
        dispatch_resume(playback->guardTimer);
    }
    double delay=std::max(0.001,(playback->playoutEndUptime-MLPlaybackUnderrunGuardLead)-now);
    playback->guardTimerArmed=YES;
    dispatch_source_set_timer(playback->guardTimer, dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, 0);
}
- (void)drainJitterForSession:(NSUInteger)session playback:(MLPlayback *)playback {
    if(_players[@(session)]!=playback || !_running || _localDeafened){[playback disarmJitterTimer];return;}
    double now=NSProcessInfo.processInfo.systemUptime;
    while(auto packet=playback->jitter.pop(now)){
        if(packet->reset){
            double unplayed=playback->playoutEndUptime-now;
            BOOL flushPlayer=playback.player && unplayed>0.40;
            if (flushPlayer) {
                [playback.player stop];playback->playoutEndUptime=0.0;++playback->generation;[playback.player play];playback->lastSample=0.f;
                unplayed=0.0;
            }
            if (flushPlayer || unplayed<=0.002 || packet->sequence!=playback->nextSequence) {
                playback->decoder->reset();playback->needsFadeIn=YES;
            }
            playback->nextSequence=packet->sequence;playback->utteranceEnded=NO;
        }
        NSData *data=[NSData dataWithBytes:packet->bytes.data() length:packet->bytes.size()];
        [self playOpusFrame:data session:session sequence:packet->sequence terminator:packet->terminator];
        now=NSProcessInfo.processInfo.systemUptime;
    }
    auto deadline=playback->jitter.nextDeadline();
    if(!deadline){[playback disarmJitterTimer];return;}
    if(!playback->jitterTimer){
        playback->jitterTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,DISPATCH_TIMER_STRICT,_queue);
        __weak MLAudio *weakSelf=self;
        __weak MLPlayback *weakPlayback=playback;
        dispatch_source_set_event_handler(playback->jitterTimer,^{
            MLAudio *audio=weakSelf;
            MLPlayback *pb=weakPlayback;
            if(!audio || !pb)return;
            pb->jitterTimerArmed=NO;
            dispatch_source_set_timer(pb->jitterTimer,DISPATCH_TIME_FOREVER,DISPATCH_TIME_FOREVER,0);
            [audio drainJitterForSession:session playback:pb];
        });
        dispatch_resume(playback->jitterTimer);
    }
    playback->jitterTimerArmed=YES;
    dispatch_source_set_timer(playback->jitterTimer,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(std::max(.001,*deadline-now)*NSEC_PER_SEC)),DISPATCH_TIME_FOREVER,0);
}
- (void)playOpusFrame:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence terminator:(BOOL)terminator {
        MLPlayback *playback=self->_players[@(session)];
        if (!playback && data.length) {playback=[MLPlayback new];self->_players[@(session)]=playback;}
        if (playback && !playback.player && data.length) {
            playback.player=[AVAudioPlayerNode new]; playback.lastPacket=NSProcessInfo.processInfo.systemUptime;
            [self->_engine attachNode:playback.player];
            AVAudioNode *destination=(AVAudioNode *)self->_playbackMixer ?: (AVAudioNode *)self->_engine.mainMixerNode;
            [self->_engine connect:playback.player to:destination format:self->_format];
            [playback.player play]; self->_players[@(session)]=playback;
            [self startPlaybackCleanup];
        }
        if (!playback) return;
        double now=NSProcessInfo.processInfo.systemUptime;
        playback.lastPacket=now;
        playback->idleResetDone=NO;
        if (!data.length) {
            if (terminator) {
                [self appendFadeOutTailForPlayback:playback now:now];
                playback->utteranceEnded=YES;
                [playback disarmGuardTimer];
            }
            return;
        }
        if (sequence<playback->nextSequence) return;
        double unplayedBefore=playback->playoutEndUptime-now;
        BOOL playerWasDry=(unplayedBefore<=0.002);
        if (playerWasDry) {
            playback->lastSample=0.f;
            playback->needsFadeIn=YES;
        }
        if (playback->utteranceEnded) {
            playback->decoder->reset();
            playback->nextSequence=sequence;
            playback->needsFadeIn=YES;
            playback->utteranceEnded=NO;
        }
        uint64_t gap=sequence-playback->nextSequence;
        unsigned packetSamples=mumble::Opus::packetFrames(MLBytes(data),48000);
        unsigned packetTicks=(packetSamples+479)/480;
        if (unplayedBefore>.40 || gap>10 || (playerWasDry && gap>packetTicks)) {
            if (unplayedBefore>.40) {
                [playback.player stop]; playback->playoutEndUptime=0.0; ++playback->generation; [playback.player play];
                playback->lastSample=0.f; playerWasDry=YES;
            }
            playback->decoder->reset(); playback->needsFadeIn=YES; gap=0;
        }
        auto scheduleDecoded=[&](AVAudioPCMBuffer *buf, BOOL applyEndFade) {
            if (!buf || !buf.frameLength) return;
            double scheduleNow=NSProcessInfo.processInfo.systemUptime;
            if (playback->playoutEndUptime-scheduleNow<=0.002) {
                playback->lastSample=0.f;
                playback->needsFadeIn=YES;
                AVAudioPCMBuffer *preroll=[playback bufferWithFormat:self->_format];
                if (preroll) {
                    preroll.frameLength=MLPlaybackPrerollFrames;
                    if (preroll.floatChannelData && preroll.floatChannelData[0]) {
                        std::memset(preroll.floatChannelData[0],0,(size_t)MLPlaybackPrerollFrames*sizeof(float));
                    }
                    double prerollDuration=(double)MLPlaybackPrerollFrames/48000.0;
                    playback->playoutEndUptime=std::max(scheduleNow,playback->playoutEndUptime)+prerollDuration;
                    [self scheduleBuffer:preroll forPlayback:playback];
                }
            }
            float *samples=buf.floatChannelData[0];
            MLSoftLimitBuffer(samples,buf.frameLength);
            if (playback->needsFadeIn) {
                MLApplyTransitionRamp(samples,buf.frameLength,playback->lastSample);
                playback->needsFadeIn=NO;
            }
            if (applyEndFade) {
                MLApplyFadeOut(samples,buf.frameLength);
                playback->needsFadeIn=YES;
                playback->utteranceEnded=YES;
                playback->lastSample=0.f;
                [playback disarmGuardTimer];
            } else {
                playback->lastSample=samples[buf.frameLength-1];
            }
            double duration=(double)buf.frameLength/48000.0;
            playback->playoutEndUptime=std::max(scheduleNow,playback->playoutEndUptime)+duration;
            [self scheduleBuffer:buf forPlayback:playback];
        };
        if (gap) {
            BOOL recoveredWithFEC=NO;
            if (gap==packetTicks && packetSamples>0 && packetSamples<=5760) {
                AVAudioPCMBuffer *recovered=[playback bufferWithFormat:self->_format];
                if (recovered) {
                    auto decoded=(*playback->decoder)(mumble::Opus::FloatView(recovered.floatChannelData[0],packetSamples),MLBytes(data),true);
                    recovered.frameLength=(AVAudioFrameCount)decoded.size();
                    if (recovered.frameLength) { scheduleDecoded(recovered,NO); recoveredWithFEC=YES; }
                    else [playback recycleBuffer:recovered];
                }
            }
            if (!recoveredWithFEC && !playerWasDry && gap<=10) {
                for (uint64_t i=0;i<gap;++i) {
                    AVAudioPCMBuffer *concealed=[playback bufferWithFormat:self->_format];
                    if (!concealed) break;
                    auto decoded=(*playback->decoder)(mumble::Opus::FloatView(concealed.floatChannelData[0],480),{});
                    concealed.frameLength=(AVAudioFrameCount)decoded.size();
                    if (concealed.frameLength) scheduleDecoded(concealed,NO);
                    else [playback recycleBuffer:concealed];
                }
            }
        }
        AVAudioPCMBuffer *buffer=[playback bufferWithFormat:self->_format];
        if (!buffer) return;
        auto decoded=(*playback->decoder)(mumble::Opus::FloatView(buffer.floatChannelData[0],5760),MLBytes(data));
        buffer.frameLength=(AVAudioFrameCount)decoded.size(); if (!buffer.frameLength) { [playback recycleBuffer:buffer]; return; }
        playback->nextSequence=sequence+buffer.frameLength/480;
        scheduleDecoded(buffer,terminator);
        if (!terminator) [self armUnderrunGuardForSession:session playback:playback now:NSProcessInfo.processInfo.systemUptime];
}
- (void)scheduleBuffer:(AVAudioPCMBuffer *)buffer forPlayback:(MLPlayback *)playback {
    [playback.player scheduleBuffer:buffer completionCallbackType:AVAudioPlayerNodeCompletionDataRendered completionHandler:^(AVAudioPlayerNodeCompletionCallbackType type) {
        (void)type;
        dispatch_async(self->_queue, ^{
            [playback recycleBuffer:buffer];
        });
    }];
}
- (NSDictionary *)copyAudioEncoderDebugInfo {
    __block opus_int32 br=0, complexity=0, vbr=0, fec=0, bw=0, loss=0, app=0, sig=0;
    __block uint32_t limit = 0;
    __block BOOL connected = NO;
    dispatch_sync(_queue, ^{
        connected = self->_connection.connected;
        limit = self->_bandwidthLimit.load();
        if (self->_opusEncoder) {
            opus_encoder_ctl(self->_opusEncoder,OPUS_GET_BITRATE(&br));
            opus_encoder_ctl(self->_opusEncoder,OPUS_GET_COMPLEXITY(&complexity));
            opus_encoder_ctl(self->_opusEncoder,OPUS_GET_VBR(&vbr));
            opus_encoder_ctl(self->_opusEncoder,OPUS_GET_INBAND_FEC(&fec));
            opus_encoder_ctl(self->_opusEncoder,OPUS_GET_MAX_BANDWIDTH(&bw));
            opus_encoder_ctl(self->_opusEncoder,OPUS_GET_PACKET_LOSS_PERC(&loss));
            opus_encoder_ctl(self->_opusEncoder,OPUS_GET_APPLICATION(&app));
            opus_encoder_ctl(self->_opusEncoder,OPUS_GET_SIGNAL(&sig));
        }
    });
    MLAudioSettings settings = self.settings;
    BOOL limited = limit && MLTargetOpusBitrate(settings.quality, settings.audioPerPacket, limit) < settings.quality;
    return @{@"connected":@(connected), @"serverLimit":@(limit), @"serverLimited":@(limited),
             @"bitrate":@(br),@"complexity":@(complexity),@"vbr":@(vbr),
             @"inbandFEC":@(fec),@"maxBandwidth":@(bw),@"packetLossPerc":@(loss),
             @"application":@(app),@"signal":@(sig)};
}
- (NSDictionary *)copyAudioOutputMixerDebugInfo {
    __block NSMutableArray *sources=[NSMutableArray array];
    dispatch_sync(_queue, ^{ for (NSNumber *session in self->_players) [sources addObject:@{@"kind":@"Opus",@"identifier":session.stringValue}]; });
    return @{@"last-update":NSDate.date,@"sources":sources,@"removed":@[]};
}
@end
