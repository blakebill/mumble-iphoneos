#import "MLInternal.h"
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#include <mumble/Opus.hpp>
#include <opus/opus.h>
#include <Accelerate/Accelerate.h>
#if defined(__ARM_NEON)
#include <arm_neon.h>
#endif
#include <mutex>
#include <unordered_map>
#include "MLCaptureBufferQueue.h"
#include "MLAdaptiveJitterBuffer.h"
#include "MLVoiceActivityHold.h"

NSString *MLAudioDidRestartNotification = @"MLAudioDidRestartNotification";
NSNotificationName const MLAudioSystemInputMuteDidChangeNotification = @"MLAudioSystemInputMuteDidChangeNotification";
NSString *const MLAudioSystemInputMutedKey = @"muted";
NSNotificationName const MLAudioHardwareEchoCancellationDidChangeNotification = @"MLAudioHardwareEchoCancellationDidChangeNotification";
NSNotificationName const MLAudioMutedSpeechDetectedNotification = @"MLAudioMutedSpeechDetectedNotification";
struct MLUserPlaybackState { BOOL muted = NO; uint64_t revision = 0; float volume = 1.f, x = 0.f, y = 0.f, z = 0.f; BOOL hasPosition = NO; };
struct MLVADPreRollFrame { uint64_t sequence = 0; size_t count = 0; std::array<float, 2880> samples{}; };
enum class MLAudioEnginePhase { Idle, Preparing, Running, Recovering, Stopping, Failed };
enum class MLAudioSessionOperation { None, Activating, Deactivating };
static constexpr AVAudioFrameCount MLPlaybackPrerollFrames = 1920, MLPlaybackFadeFrames = 240;
static constexpr double MLPlaybackUnderrunGuardLead = 0.012;

namespace {
struct MLFadeLUT {
    alignas(16) float in[MLPlaybackFadeFrames], out[MLPlaybackFadeFrames];
    MLFadeLUT() { for (AVAudioFrameCount i = 0; i < MLPlaybackFadeFrames; ++i) { float c = cosf((float)M_PI * ((float)i + 0.5f) / (float)MLPlaybackFadeFrames); in[i] = 0.5f * (1.f - c); out[i] = 0.5f * (1.f + c); } }
};
static const MLFadeLUT kFadeLUT;
struct MLSpectralLUT {
    FFTSetup fft;
    alignas(16) float win[480];
    MLSpectralLUT() : fft(vDSP_create_fftsetup(9, kFFTRadix2)) { vDSP_hann_window(win, 480, vDSP_HANN_DENORM); }
    ~MLSpectralLUT() { if (fft) vDSP_destroy_fftsetup(fft); }
};
static const MLSpectralLUT kSpectralLUT;
struct MLSpectralVAD {
    float noise[8]{}, prob = 0.f;
    bool active = false, seeded = false;
    void reset(bool en = false) { active = en; seeded = false; prob = 0.f; for (float &n : noise) n = 1e-7f; }
    float process(const float *pcm) {
        if (!active || !kSpectralLUT.fft) return 0.f;
        alignas(16) float buf[512], re[256], im[256], mag2[256];
        vDSP_vmul(pcm, 1, kSpectralLUT.win, 1, buf, 1, 480);
        std::memset(buf + 480, 0, 32 * sizeof(float));
        DSPSplitComplex sc{re, im};
        vDSP_ctoz(reinterpret_cast<const DSPComplex *>(buf), 2, &sc, 1, 256);
        vDSP_fft_zrip(kSpectralLUT.fft, &sc, 1, 9, FFT_FORWARD);
        re[0] = im[0] = 0.f;
        vDSP_zvmags(&sc, 1, mag2, 1, 256);
        const float norm = 1.f / 92160.f;
        vDSP_vsmul(mag2, 1, &norm, mag2, 1, 256);
        float voiceE = 0.f, highE = 0.f, sumEx = 0.f, maxEx = 0.f;
        vDSP_sve(mag2 + 49, 1, &highE, 151);
        for (int b = 0; b < 8; ++b) {
            float e = 0.f; vDSP_sve(mag2 + 1 + b * 6, 1, &e, 6);
            if (!std::isfinite(e) || e < 0.f) e = 0.f;
            voiceE += e;
            if (!seeded) noise[b] = std::clamp(e, 1e-8f, 1e-5f);
            float ex = std::max(0.f, e / (noise[b] + 1e-9f) - 1.f);
            sumEx += ex; maxEx = std::max(maxEx, ex);
            if (seeded) {
                float a = e < noise[b] ? 0.20f : (prob < 0.35f ? 0.015f : 0.001f);
                noise[b] = std::max(1e-8f, (1.f - a) * noise[b] + a * e);
            }
        }
        seeded = true;
        float snrDb = 10.f * log10f(1.f + 0.35f * (sumEx * 0.125f) + 0.65f * maxEx);
        float focus = std::clamp((voiceE / (voiceE + highE + 1e-9f)) * 1.6f, 0.25f, 1.f);
        float u = std::max(0.f, (snrDb * focus - 2.0f) * (1.f / 5.5f)), raw = (u * u) / (1.f + u * u);
        prob = raw > prob ? (0.35f * prob + 0.65f * raw) : (0.75f * prob + 0.25f * raw);
        return prob;
    }
};
struct MLHighPassFilter {
    double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0, z1 = 0, z2 = 0;
    MLHighPassFilter(double hz = 80.0, double rate = 48000.0) {
        double w0 = 2.0 * M_PI * hz / rate, c = std::cos(w0), alpha = std::sin(w0) / std::sqrt(2.0), a0 = 1.0 + alpha;
        b0 = ((1.0 + c) * 0.5) / a0; b1 = -(1.0 + c) / a0; b2 = b0; a1 = (-2.0 * c) / a0; a2 = (1.0 - alpha) / a0;
    }
    void reset() { z1 = z2 = 0.0; }
    float process(float x) { double in = (double)x, out = b0 * in + z1; z1 = b1 * in - a1 * out + z2; z2 = b2 * in - a2 * out; return (float)out; }
};
static inline float MLSoftLimitSample(float x) {
    if (!std::isfinite(x)) return 0.f; float a = std::fabs(x); if (a <= 0.85f) return x;
    float u = std::min((a - 0.85f) * (1.f / 0.14f), 5.f), u2 = u * u;
    return std::copysign(0.85f + 0.14f * std::min(u * (15.f + u2) / (15.f + 6.f * u2), 1.f), x);
}
static inline void MLScaleAndSoftLimit(float *dst, const float *src, AVAudioFrameCount count, float gain) {
    if (!dst || !src || !count) return; AVAudioFrameCount i = 0; bool scale = std::fabs(gain - 1.f) > 1e-4f;
#if defined(__ARM_NEON) && defined(__aarch64__)
    const float32x4_t vGain = vdupq_n_f32(gain), vKnee = vdupq_n_f32(0.85f), vRange = vdupq_n_f32(0.14f), vInv = vdupq_n_f32(1.f / 0.14f), vFive = vdupq_n_f32(5.f), vOne = vdupq_n_f32(1.f), vZero = vdupq_n_f32(0.f), v15 = vdupq_n_f32(15.f), v6 = vdupq_n_f32(6.f);
    const uint32x4_t vAbsM = vdupq_n_u32(0x7FFFFFFFu), vInf = vdupq_n_u32(0x7F800000u), vSign = vdupq_n_u32(0x80000000u);
    for (; i + 4 <= count; i += 4) {
        float32x4_t v = vld1q_f32(src + i); if (scale) v = vmulq_f32(v, vGain);
        uint32x4_t b = vreinterpretq_u32_f32(v); v = vreinterpretq_f32_u32(vandq_u32(b, vcltq_u32(vandq_u32(b, vAbsM), vInf)));
        float32x4_t a = vabsq_f32(v); if (vmaxvq_f32(a) <= 0.85f) { vst1q_f32(dst + i, v); continue; }
        float32x4_t u = vmaxq_f32(vZero, vminq_f32(vmulq_f32(vsubq_f32(a, vKnee), vInv), vFive)), u2 = vmulq_f32(u, u);
        float32x4_t lim = vfmaq_f32(vKnee, vRange, vminq_f32(vdivq_f32(vmulq_f32(u, vaddq_f32(v15, u2)), vfmaq_f32(v15, v6, u2)), vOne));
        vst1q_f32(dst + i, vbslq_f32(vcgtq_f32(a, vKnee), vreinterpretq_f32_u32(vorrq_u32(vreinterpretq_u32_f32(lim), vandq_u32(vreinterpretq_u32_f32(v), vSign))), v));
    }
#endif
    for (; i < count; ++i) { float r = src[i]; dst[i] = MLSoftLimitSample(std::isfinite(r) ? (scale ? r * gain : r) : 0.f); }
}
static inline void MLApplyTransitionRamp(float *s, AVAudioFrameCount count, float start) {
    if (!s || !count) return; AVAudioFrameCount n = std::min(count, MLPlaybackFadeFrames), i = 0;
    if (n == MLPlaybackFadeFrames) {
#if defined(__ARM_NEON) && defined(__aarch64__)
        float32x4_t vs = vdupq_n_f32(start);
        for (; i < MLPlaybackFadeFrames; i += 4) { float32x4_t x = vld1q_f32(s + i), g = vld1q_f32(kFadeLUT.in + i); vst1q_f32(s + i, start == 0.f ? vmulq_f32(x, g) : vfmaq_f32(vs, vsubq_f32(x, vs), g)); }
#endif
        for (; i < MLPlaybackFadeFrames; ++i) s[i] = start + (s[i] - start) * kFadeLUT.in[i]; return;
    }
    for (; i < n; ++i) { float g = 0.5f * (1.f - cosf((float)M_PI * ((float)i + 0.5f) / (float)n)); s[i] = start * (1.f - g) + s[i] * g; }
}
static inline void MLApplyFadeIn(float *s, AVAudioFrameCount c) { MLApplyTransitionRamp(s, c, 0.f); }
static inline void MLApplyFadeOut(float *s, AVAudioFrameCount count) {
    if (!s || !count) return; AVAudioFrameCount n = std::min(count, MLPlaybackFadeFrames), i = 0; float *d = s + (count - n);
    if (n == MLPlaybackFadeFrames) {
#if defined(__ARM_NEON) && defined(__aarch64__)
        for (; i < MLPlaybackFadeFrames; i += 4) vst1q_f32(d + i, vmulq_f32(vld1q_f32(d + i), vld1q_f32(kFadeLUT.out + i)));
#endif
        for (; i < MLPlaybackFadeFrames; ++i) d[i] *= kFadeLUT.out[i]; return;
    }
    for (; i < n; ++i) d[i] *= 0.5f * (1.f + cosf((float)M_PI * ((float)i + 0.5f) / (float)n));
}
static inline void MLFillFadeOutTail(float *d, float lvl) {
    AVAudioFrameCount i = 0;
#if defined(__ARM_NEON) && defined(__aarch64__)
    float32x4_t vs = vdupq_n_f32(lvl); for (; i < MLPlaybackFadeFrames; i += 4) vst1q_f32(d + i, vmulq_f32(vs, vld1q_f32(kFadeLUT.out + i)));
#endif
    for (; i < MLPlaybackFadeFrames; ++i) d[i] = lvl * kFadeLUT.out[i];
}
static inline float MLPeakAbs(const float *s, size_t count) {
    float peak = 0.f; size_t i = 0;
#if defined(__ARM_NEON) && defined(__aarch64__)
    float32x4_t m0 = vdupq_n_f32(0.f), m1 = vdupq_n_f32(0.f);
    for (; i + 8 <= count; i += 8) { m0 = vmaxq_f32(m0, vabsq_f32(vld1q_f32(s + i))); m1 = vmaxq_f32(m1, vabsq_f32(vld1q_f32(s + i + 4))); }
    m0 = vmaxq_f32(m0, m1); for (; i + 4 <= count; i += 4) m0 = vmaxq_f32(m0, vabsq_f32(vld1q_f32(s + i))); peak = vmaxvq_f32(m0);
#endif
    for (; i < count; ++i) peak = std::max(peak, std::fabs(s[i])); return peak;
}
static inline void MLDeinterleaveStereo(float *L, float *R, const float *src, AVAudioFrameCount frames) {
    AVAudioFrameCount i = 0;
#if defined(__ARM_NEON) && defined(__aarch64__)
    for (; i + 4 <= frames; i += 4) { float32x4x2_t lr = vld2q_f32(src + i * 2); vst1q_f32(L + i, lr.val[0]); vst1q_f32(R + i, lr.val[1]); }
#endif
    for (; i < frames; ++i) { L[i] = src[i * 2]; R[i] = src[i * 2 + 1]; }
}
static inline void MLScaleCopy(float *dst, const float *src, size_t count, float gain) {
    size_t i = 0;
#if defined(__ARM_NEON) && defined(__aarch64__)
    float32x4_t vg = vdupq_n_f32(gain); for (; i + 4 <= count; i += 4) vst1q_f32(dst + i, vmulq_f32(vld1q_f32(src + i), vg));
#endif
    for (; i < count; ++i) dst[i] = src[i] * gain;
}
static inline void MLDisarmTimer(dispatch_source_t t, BOOL *armed) { if (t && *armed) { dispatch_source_set_timer(t, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0); *armed = NO; } }
static inline void MLCancelTimer(dispatch_source_t __strong *t, BOOL *armed) { if (*t) { dispatch_source_cancel(*t); *t = nil; *armed = NO; } }
static inline NSError *MLAudioErr(NSInteger code, NSString *msg) { return [NSError errorWithDomain:@"MLAudio" code:code userInfo:@{NSLocalizedDescriptionKey: msg}]; }
static inline NSTimeInterval MLPreferredIOBufferDuration(const MLAudioSettings &s) { return s.audioPerPacket <= 1 ? .01 : s.audioPerPacket >= 4 ? .04 : .02; }
static inline uint32_t MLTargetOpusBitrate(uint32_t req, int app, uint32_t limit) { int f = app <= 1 ? 1 : app <= 2 ? 2 : app <= 4 ? 4 : 6; uint32_t ov = (uint32_t)(44 * 8 * 100 / f); return !limit ? req : std::min(req, limit > ov + 6000 ? limit - ov : 6000u); }
static inline int MLTargetOpusApplication(const MLAudioSettings &s, uint32_t br) { return s.opusForceCELTMode ? OPUS_APPLICATION_RESTRICTED_LOWDELAY : (!s.enablePreprocessor && br >= 64000) ? OPUS_APPLICATION_AUDIO : OPUS_APPLICATION_VOIP; }
static inline int MLTargetOpusSignal(const MLAudioSettings &s, uint32_t br) { return (s.opusForceCELTMode || (!s.enablePreprocessor && br >= 64000)) ? OPUS_AUTO : OPUS_SIGNAL_VOICE; }
static inline int MLTargetOpusPacketLossPerc(const MLAudioSettings &s, uint32_t br, int loss) { return (s.opusForceCELTMode || br < 20000 || loss <= 0) ? 0 : std::clamp(loss, 2, 15); }
static inline BOOL MLCanReadMonoFloat48kDirectly(AVAudioFormat *f) { return f && f.sampleRate == 48000.0 && f.commonFormat == AVAudioPCMFormatFloat32 && !f.isInterleaved && f.channelCount >= 1; }
static inline BOOL MLIsBluetoothHeadphonePort(AVAudioSessionPort p) { return [p isEqualToString:AVAudioSessionPortBluetoothA2DP] || [p isEqualToString:AVAudioSessionPortBluetoothHFP] || [p isEqualToString:AVAudioSessionPortBluetoothLE]; }
static inline BOOL MLSessionHasBluetoothHeadphoneRoute(AVAudioSession *s) {
    if (![s respondsToSelector:@selector(currentRoute)]) return NO; AVAudioSessionRouteDescription *r = s.currentRoute;
    for (AVAudioSessionPortDescription *p in r.outputs) if (MLIsBluetoothHeadphonePort(p.portType)) return YES;
    for (AVAudioSessionPortDescription *p in r.inputs) if (MLIsBluetoothHeadphonePort(p.portType)) return YES; return NO;
}
static inline BOOL MLRequiresGraphRebuild(const MLAudioSettings &a, const MLAudioSettings &b) {
    return a.enablePreprocessor != b.enablePreprocessor || a.preferReceiverOverSpeaker != b.preferReceiverOverSpeaker || a.preferBluetoothHFP != b.preferBluetoothHFP || a.opusForceCELTMode != b.opusForceCELTMode || (a.enableSideTone && a.sidetoneVolume > 0) != (b.enableSideTone && b.sidetoneVolume > 0);
}
}

@interface MLPlayback : NSObject {
@public
    std::unique_ptr<mumble::Opus::Decoder> decoder; uint8_t channels; uint64_t nextSequence; NSUInteger generation; double playoutEndUptime;
    MLAdaptiveJitterBuffer jitter; dispatch_source_t jitterTimer, guardTimer;
    BOOL jitterTimerArmed, guardTimerArmed, needsFadeIn, utteranceEnded, idleResetDone; float lastSample, lastSampleR; std::vector<float> stereoScratch;
    int8_t applied3DMode; float appliedX, appliedY, appliedZ;
}
@property(nonatomic, strong) AVAudioPlayerNode *player; @property(nonatomic) NSTimeInterval lastPacket;
- (AVAudioPCMBuffer *)bufferWithFormat:(AVAudioFormat *)format; - (void)recycleBuffer:(AVAudioPCMBuffer *)buffer;
- (void)disarmJitterTimer; - (void)disarmGuardTimer; - (void)cancelTimers; - (BOOL)isAudible;
@end
@implementation MLPlayback { NSMutableArray<AVAudioPCMBuffer *> *_freeBuffers; }
- (instancetype)init {
    if ((self = [super init])) { channels = 1; decoder = std::make_unique<mumble::Opus::Decoder>(1); decoder->init(); playoutEndUptime = 0.0; needsFadeIn = YES; lastSample = lastSampleR = 0.f; applied3DMode = -1; appliedX = appliedY = appliedZ = 0.f; _freeBuffers = [NSMutableArray array]; }
    return self;
}
- (void)dealloc { [self cancelTimers]; }
- (BOOL)isAudible { return std::fabs(lastSample) > 1e-4f || (channels == 2 && std::fabs(lastSampleR) > 1e-4f); }
- (void)disarmJitterTimer { MLDisarmTimer(jitterTimer, &jitterTimerArmed); }
- (void)disarmGuardTimer { MLDisarmTimer(guardTimer, &guardTimerArmed); }
- (void)cancelTimers { MLCancelTimer(&jitterTimer, &jitterTimerArmed); MLCancelTimer(&guardTimer, &guardTimerArmed); }
- (AVAudioPCMBuffer *)bufferWithFormat:(AVAudioFormat *)format {
    for (NSInteger i = (NSInteger)_freeBuffers.count - 1; i >= 0; --i) { AVAudioPCMBuffer *c = _freeBuffers[(NSUInteger)i]; if ([c.format isEqual:format]) { [_freeBuffers removeObjectAtIndex:(NSUInteger)i]; return c; } }
    return [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:5760];
}
- (void)recycleBuffer:(AVAudioPCMBuffer *)buffer { if (_freeBuffers.count < 24) [_freeBuffers addObject:buffer]; }
@end

@implementation MLAudio {
    AVAudioEngine *_engine; AVAudioSinkNode *_captureSink; AVAudioConverter *_converter; AVAudioPCMBuffer *_convertedInput;
    AVAudioFormat *_format, *_stereoFormat; AVAudioMixerNode *_playbackMixer; AVAudioEnvironmentNode *_environmentNode;
    AVAudioPlayerNode *_sidetone; NSMutableArray<AVAudioPCMBuffer *> *_sidetoneFreeBuffers; NSUInteger _sidetoneInFlight;
    MLVoiceActivityHold _vadHold; dispatch_queue_t _queue, _sessionQueue; NSMutableDictionary<NSNumber *, MLPlayback *> *_players;
    __weak MLConnection *_connection, *_playbackConnection;
    std::mutex _playbackRoutingMutex, _settingsMutex; std::unordered_map<NSUInteger, MLUserPlaybackState> _userPlaybackStates;
    uint64_t _playbackConnectionRevision, _userPlaybackRevision; std::atomic_size_t _queuedPlaybackPackets;
    OpusEncoder *_opusEncoder; uint32_t _appliedBitrate; int _appliedApplication, _appliedSignal, _appliedPacketLossPerc;
    std::atomic_int _networkPacketLossPerc; MLSpectralVAD _spectralVAD; MLHighPassFilter _captureHPF; uint32_t _vadWarmFrames, _silentVadTick;
    std::vector<float> _pending; size_t _pendingReadOffset;
    std::array<MLVADPreRollFrame, 2> _vadPreRoll; size_t _vadPreRollHead, _vadPreRollCount;
    mumble::Buf _encodedBuffer; MLAudioSettings _settings, _appliedEngineSettings; std::atomic_uint64_t _configurationRevision;
    std::atomic_bool _running, _forced, _localMuted, _localDeafened, _captureNeeded, _captureWarmup, _meterOwnsCapture, _hardwareEchoCancellationActive, _bluetoothA2DPBypass, _inBackground;
    std::atomic_size_t _meterUsers, _generation; std::atomic_uint64_t _tapCount, _processedCount;
    std::atomic<float> _peak, _speech; std::atomic<double> _lastMutedSpeechNoticeUptime; std::atomic_uint32_t _bandwidthLimit;
    uint64_t _sequence, _lastTapSeen, _lastProcessedSeen, _processingLogBaseline;
    BOOL _transmitting, _tapInstalled, _wantRunning, _sessionActive, _permissionRequested, _interrupted, _notifyRestart;
    NSUInteger _lifecycleGeneration, _engineRetryCount, _engineRecoveryCount;
    dispatch_source_t _cleanupTimer, _captureSource; NSTimer *_engineRetryTimer, *_captureMonitorTimer;
    NSTimeInterval _captureMonitorInterval, _tapChangedAt, _processedChangedAt, _engineRecoveryWindow;
    MLAudioEnginePhase _enginePhase; MLAudioSessionOperation _sessionOperation; NSMutableArray<dispatch_block_t> *_engineStopCompletions;
}
+ (instancetype)sharedAudio { static MLAudio *a; static dispatch_once_t o; dispatch_once(&o, ^{ a = [self new]; }); return a; }
- (instancetype)init {
    if ((self = [super init])) {
        auto attr = dispatch_queue_attr_make_with_qos_class(dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM), QOS_CLASS_USER_INITIATED, 0);
        _queue = dispatch_queue_create("com.rubycore.mumble.libmumble.audio", attr); _sessionQueue = dispatch_queue_create("com.rubycore.mumble.libmumble.audio-session", DISPATCH_QUEUE_SERIAL);
        _players = [NSMutableDictionary dictionary]; _sidetoneFreeBuffers = [NSMutableArray array]; _engineStopCompletions = [NSMutableArray array];
        _enginePhase = MLAudioEnginePhase::Idle; _sessionOperation = MLAudioSessionOperation::None; _appliedPacketLossPerc = -1;
        _settings = {}; _settings.quality = 48000; _settings.audioPerPacket = 2; _settings.volume = 1; _settings.micBoost = 1;
        _settings.vadMin = .65f; _settings.vadMax = .75f; _settings.vadHoldTime = .35f; _peak = -96; _captureNeeded = true;
        _pending.reserve(8192); _encodedBuffer.resize(4096); NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
        if (@available(iOS 27.0, *)) { [nc addObserver:self selector:@selector(sessionBecameInactive:) name:AVAudioSessionDidBecomeInactiveNotification object:nil]; [nc addObserver:self selector:@selector(sessionMayResume:) name:AVAudioSessionResumptionRecommendationNotification object:nil]; } else
#endif
        [nc addObserver:self selector:@selector(interrupted:) name:AVAudioSessionInterruptionNotification object:nil];
        [nc addObserver:self selector:@selector(routeChanged:) name:AVAudioSessionRouteChangeNotification object:nil];
        [nc addObserver:self selector:@selector(mediaReset:) name:AVAudioSessionMediaServicesWereResetNotification object:nil];
        [nc addObserver:self selector:@selector(engineConfigurationChanged:) name:AVAudioEngineConfigurationChangeNotification object:nil];
        [nc addObserver:self selector:@selector(systemInputMuteChanged:) name:AVAudioApplicationInputMuteStateChangeNotification object:nil];
        [nc addObserver:self selector:@selector(appBackgroundStateChanged:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [nc addObserver:self selector:@selector(appBackgroundStateChanged:) name:UIApplicationWillEnterForegroundNotification object:nil];
    } return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; if (_opusEncoder) { opus_encoder_destroy(_opusEncoder); _opusEncoder = nullptr; } }
- (void)resetCaptureDSP { _captureHPF.reset(); _pending.clear(); _pendingReadOffset = 0; _vadPreRollHead = _vadPreRollCount = 0; _transmitting = NO; _vadHold.reset(); _vadWarmFrames = _silentVadTick = 0; if (_spectralVAD.active) _spectralVAD.reset(true); }
- (void)detachEngineNode:(AVAudioNode *)node { if (!node || !_engine) return; if ([_engine respondsToSelector:@selector(disconnectNodeInput:)]) [_engine disconnectNodeInput:node]; if ([_engine respondsToSelector:@selector(detachNode:)]) [_engine detachNode:node]; }
- (void)stopAndDetachPlayers { for (MLPlayback *pb in _players.allValues) { [pb cancelTimers]; if (pb.player) { [pb.player stop]; [_engine detachNode:pb.player]; } } [_players removeAllObjects]; }
- (void)notifyLocalTalkState:(MLTalkState)st onConnection:(MLConnection *)c { dispatch_async(dispatch_get_main_queue(), ^{ if (MLUser *me = c.model.connectedUser) [c.model setTalkState:st forSession:me.session]; }); }
- (BOOL)isRunning { NSAssert(NSThread.isMainThread, @"Audio lifecycle snapshots belong to the main thread"); return _enginePhase == MLAudioEnginePhase::Running && _running && _engine.isRunning; }
- (BOOL)isSessionTransitioning { return _sessionOperation != MLAudioSessionOperation::None; }
- (BOOL)isRecoveringEngine { return _enginePhase == MLAudioEnginePhase::Recovering; }
- (BOOL)isChangingEngine { return _enginePhase == MLAudioEnginePhase::Preparing || _enginePhase == MLAudioEnginePhase::Stopping; }
- (BOOL)usesAsynchronousSessionAPI {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
    if (@available(iOS 27.0, *)) return YES;
#endif
    return NO;
}
- (BOOL)forceTransmit { return _forced; }
- (void)setForceTransmit:(BOOL)value { BOOL prev = _forced.exchange(value); [self updateCaptureDemand]; if (value && !prev) [self requestCaptureRecovery]; }
- (MLAudioSettings)settings { std::lock_guard g(_settingsMutex); return _settings; }
- (MLTransmitType)transmitType { return self.settings.transmitType; } - (void)readAudioSettings:(MLAudioSettings *)s { if (s) *s = self.settings; }
- (void)updateAudioSettings:(MLAudioSettings *)settings {
    if (!settings) return; MLAudioSettings v = *settings;
    v.quality = std::clamp(v.quality, 6000, 128000); v.audioPerPacket = v.audioPerPacket <= 1 ? 1 : v.audioPerPacket <= 2 ? 2 : v.audioPerPacket <= 4 ? 4 : 6;
    v.volume = std::clamp(v.volume, 0.f, 2.f); v.micBoost = std::clamp(v.micBoost, 0.f, 2.f); v.vadHoldTime = std::clamp(v.vadHoldTime, 0.f, 1.5f);
    v.enableEchoCancellation = v.enablePreprocessor; if (v.enablePreprocessor) v.micBoost = 1;
    BOOL rebuild, updateBuf;
    { std::lock_guard g(_settingsMutex); rebuild = MLRequiresGraphRebuild(_settings, v); updateBuf = MLPreferredIOBufferDuration(_settings) != MLPreferredIOBufferDuration(v); _settings = v; }
    if (rebuild) { uint64_t rev = ++_configurationRevision; dispatch_async(dispatch_get_main_queue(), ^{ if (rev == self->_configurationRevision && self->_wantRunning && self->_enginePhase == MLAudioEnginePhase::Running && MLRequiresGraphRebuild(self->_appliedEngineSettings, self.settings)) [self restart]; }); }
    else if (updateBuf) { NSTimeInterval dur = MLPreferredIOBufferDuration(v); dispatch_async(dispatch_get_main_queue(), ^{ if (!self->_sessionActive) return; dispatch_async(self->_sessionQueue, ^{ NSError *e = nil; [AVAudioSession.sharedInstance setPreferredIOBufferDuration:dur error:&e]; }); }); }
    dispatch_async(_queue, ^{ MLAudioSettings cur = self.settings; if (self->_opusEncoder || self->_engine) [self configureActivityDetectorWithSettings:cur]; if (self->_opusEncoder) [self syncEncoderControlsWithSettings:cur]; if (self->_engine) self->_engine.mainMixerNode.outputVolume = cur.volume; });
    [self updateCaptureDemand];
}
- (float)peakCleanMic { return _peak; } - (float)speechProbablity { return _speech; }
- (void)syncSystemInputMute:(BOOL)muted { dispatch_async(_sessionQueue, ^{ AVAudioApplication *app = AVAudioApplication.sharedInstance; if (app.isInputMuted != muted) { NSError *e = nil; if (![app setInputMuted:muted error:&e] && e) NSLog(@"System input mute sync failed: %@", e); } }); }
- (void)systemInputMuteChanged:(NSNotification *)n { NSNumber *v = n.userInfo[AVAudioApplicationMuteStateKey]; if (v && v.boolValue != _localMuted.load()) dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:MLAudioSystemInputMuteDidChangeNotification object:self userInfo:@{MLAudioSystemInputMutedKey: @(v.boolValue)}]; }); }
- (void)syncIOBufferDurationOnMain {
    if (!_sessionActive) return;
    MLAudioSettings s = self.settings;
    NSTimeInterval dur = (_inBackground.load() && !_captureNeeded.load()) ? .04 : MLPreferredIOBufferDuration(s);
    dispatch_async(_sessionQueue, ^{ NSError *e = nil; [AVAudioSession.sharedInstance setPreferredIOBufferDuration:dur error:&e]; });
}
- (void)appBackgroundStateChanged:(NSNotification *)n {
    BOOL bg = [n.name isEqualToString:UIApplicationDidEnterBackgroundNotification];
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_inBackground.store(bg); [self updateCaptureMonitorCadence]; [self syncIOBufferDurationOnMain];
    });
}
- (void)syncVoiceProcessingInputMute {
    if (!_engine) return; AVAudioInputNode *in = _engine.inputNode;
    if ([in respondsToSelector:@selector(isVoiceProcessingEnabled)] && [in respondsToSelector:@selector(setVoiceProcessingInputMuted:)] && in.isVoiceProcessingEnabled) {
        BOOL mute = _localMuted.load() && (_meterUsers.load() == 0); if (in.isVoiceProcessingInputMuted != mute) in.voiceProcessingInputMuted = mute;
    }
}
- (void)setLocalMuted:(BOOL)muted deafened:(BOOL)deafened {
    BOOL wasMuted = _localMuted.exchange(muted), wasDeaf = _localDeafened.exchange(deafened);
    if (muted != wasMuted) { _lastMutedSpeechNoticeUptime.store(0.0); [self syncSystemInputMute:muted]; dispatch_async(_queue, ^{ [self syncVoiceProcessingInputMute]; }); }
    [self updateCaptureDemand];
    if (deafened && !wasDeaf) dispatch_async(_queue, ^{ if (!self->_localDeafened) return; [self stopAndDetachPlayers]; if (self->_cleanupTimer) { dispatch_source_cancel(self->_cleanupTimer); self->_cleanupTimer = nil; } });
    if (wasMuted && !muted) [self requestCaptureRecovery];
}
- (void)requestCaptureRecovery { dispatch_async(dispatch_get_main_queue(), ^{ [self resumeIfNeeded]; }); }
- (void)resumeIfNeeded {
    NSAssert(NSThread.isMainThread, @"Audio lifecycle runs on the main thread");
    if (!_wantRunning && _meterUsers > 0 && UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) { _meterOwnsCapture = true; [self start]; }
    if (!_wantRunning) return; BOOL stalled = [self captureHasStalled]; if ([self isRunning] && !stalled) return;
    if ([self.delegate respondsToSelector:@selector(audioShouldBeRunning:)] && ![self.delegate audioShouldBeRunning:self]) return;
    _interrupted = NO; _engineRetryCount = 0; _engineRecoveryCount = 0; if ([self isChangingEngine]) return;
    if (_enginePhase == MLAudioEnginePhase::Failed) _enginePhase = MLAudioEnginePhase::Idle;
    if (stalled) [self checkCaptureHealth]; else if (_enginePhase == MLAudioEnginePhase::Running && ![self isSessionTransitioning]) [self recoverStoppedEngine]; else [self start];
}
- (void)beginMetering { ++_meterUsers; [self updateCaptureDemand]; dispatch_async(_queue, ^{ [self syncVoiceProcessingInputMute]; }); [self requestCaptureRecovery]; }
- (void)endMetering {
    size_t cur = _meterUsers.load(); while (cur > 0 && !_meterUsers.compare_exchange_weak(cur, cur - 1)) {}
    [self updateCaptureDemand]; dispatch_async(_queue, ^{ [self syncVoiceProcessingInputMute]; });
    dispatch_async(dispatch_get_main_queue(), ^{ if (!self->_meterUsers && self->_meterOwnsCapture.exchange(false)) [self stop]; });
}
- (void)updateCaptureDemand {
    MLAudioSettings s = self.settings; BOOL mayTx = !_localMuted && (s.transmitType != MLTransmitTypeToggle || _forced), needed = mayTx || _meterUsers > 0, prev = _captureNeeded.exchange(needed);
    if (!prev && needed) _captureWarmup = true;
    if (prev != needed) dispatch_async(dispatch_get_main_queue(), ^{ [self updateCaptureMonitorCadence]; if (self->_inBackground.load()) [self syncIOBufferDurationOnMain]; });
    if (!mayTx) dispatch_async(_queue, ^{
        MLAudioSettings c = self.settings; if (!self->_localMuted && (c.transmitType != MLTransmitTypeToggle || self->_forced)) return;
        MLConnection *conn = self->_connection;
        if (self->_transmitting) { [conn sendOpus:[NSData data] sequence:self->_sequence terminator:YES]; if (self->_opusEncoder) opus_encoder_ctl(self->_opusEncoder, OPUS_RESET_STATE); [self notifyLocalTalkState:MLTalkStatePassive onConnection:conn]; }
        [self resetCaptureDSP]; self->_peak = -96; self->_speech = 0;
    });
}
- (void)setBandwidthLimit:(uint32_t)bw { _bandwidthLimit = bw; dispatch_async(_queue, ^{ if (self->_opusEncoder) [self syncEncoderControlsWithSettings:self.settings]; }); }
- (void)setNetworkPacketLossPercent:(int)pct { _networkPacketLossPerc = std::clamp(pct, 0, 100); dispatch_async(_queue, ^{ if (self->_opusEncoder) [self syncEncoderControlsWithSettings:self.settings]; }); }
- (void)setMainConnectionForAudio:(MLConnection *)conn {
    if (conn) _meterOwnsCapture = false;
    { std::lock_guard g(_playbackRoutingMutex); if (_playbackConnection != conn) _networkPacketLossPerc = 0; _playbackConnection = conn; ++_playbackConnectionRevision; _userPlaybackStates.clear(); }
    dispatch_async(_queue, ^{ self->_connection = conn; [self resetCaptureDSP]; self->_sequence = 0; self->_forced = false; if (self->_engine) self->_engine.mainMixerNode.outputVolume = self.settings.volume; [self stopAndDetachPlayers]; [self updateCaptureDemand]; });
}
- (void)setUserLocalMuted:(BOOL)muted session:(NSUInteger)session connection:(MLConnection *)conn {
    std::lock_guard g(_playbackRoutingMutex); if (!conn || conn != _playbackConnection) return;
    if (auto it = _userPlaybackStates.find(session); it != _userPlaybackStates.end() && it->second.muted == muted) return;
    auto &st = _userPlaybackStates[session]; st.muted = muted; st.revision = ++_userPlaybackRevision; if (!muted) return;
    uint64_t rev = _playbackConnectionRevision;
    dispatch_async(_queue, ^{
        { std::lock_guard g2(self->_playbackRoutingMutex); if (rev != self->_playbackConnectionRevision) return; }
        if (MLPlayback *pb = self->_players[@(session)]) { [pb cancelTimers]; if (pb.player) { [pb.player stop]; [self->_engine detachNode:pb.player]; } [self->_players removeObjectForKey:@(session)]; }
    });
}
- (void)setUserVolume:(float)vol session:(NSUInteger)session connection:(MLConnection *)conn { std::lock_guard g(_playbackRoutingMutex); if (conn && conn == _playbackConnection) _userPlaybackStates[session].volume = std::clamp(vol, 0.f, 2.f); }
- (void)setUserPositionX:(float)x y:(float)y z:(float)z active:(BOOL)active session:(NSUInteger)session connection:(MLConnection *)conn {
    std::lock_guard g(_playbackRoutingMutex); if (!conn || conn != _playbackConnection) return;
    auto it = _userPlaybackStates.find(session); if (!active && (it == _userPlaybackStates.end() || !it->second.hasPosition)) return;
    auto &st = _userPlaybackStates[session]; st.x = x; st.y = y; st.z = z; st.hasPosition = active;
}
- (void)resetPreferredBuiltInMicrophoneForSession:(AVAudioSession *)s {
    if (![s respondsToSelector:@selector(availableInputs)]) return;
    for (AVAudioSessionPortDescription *p in s.availableInputs) if ([p.portType isEqualToString:AVAudioSessionPortBuiltInMic]) { if (p.preferredDataSource) [p setPreferredDataSource:nil error:nil]; break; }
}
- (BOOL)isHardwareEchoCancellationAvailable { if (@available(iOS 18.2, *)) { AVAudioSession *s = AVAudioSession.sharedInstance; if ([s respondsToSelector:@selector(isEchoCancelledInputAvailable)]) return s.isEchoCancelledInputAvailable; } return NO; }
- (BOOL)isHardwareEchoCancellationActive { return _hardwareEchoCancellationActive.load(); }
- (void)updateHardwareEchoCancellationActive:(BOOL)active { if (_hardwareEchoCancellationActive.exchange(active) != active) dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:MLAudioHardwareEchoCancellationDidChangeNotification object:self]; }); }
- (void)refreshHardwareEchoCancellationState {
    BOOL en = NO; if (!self.settings.enablePreprocessor && _running.load()) if (@available(iOS 18.2, *)) { AVAudioSession *s = AVAudioSession.sharedInstance; if ([s respondsToSelector:@selector(isEchoCancelledInputEnabled)]) en = s.isEchoCancelledInputEnabled; }
    [self updateHardwareEchoCancellationActive:en];
}
- (void)selectPreferredInputForSession:(AVAudioSession *)s preferBuiltInMic:(BOOL)builtIn {
    if (![s respondsToSelector:@selector(setPreferredInput:error:)]) return;
    if (!builtIn) { [s setPreferredInput:nil error:nil]; return; }
    if ([s respondsToSelector:@selector(availableInputs)]) for (AVAudioSessionPortDescription *p in s.availableInputs) if ([p.portType isEqualToString:AVAudioSessionPortBuiltInMic]) { [s setPreferredInput:p error:nil]; break; }
}
- (BOOL)configureEchoCancelledInputForSession:(AVAudioSession *)s settings:(MLAudioSettings)st {
    if (@available(iOS 18.2, *)) {
        if (![s respondsToSelector:@selector(setPrefersEchoCancelledInput:error:)]) return NO;
        if (!st.enablePreprocessor) {
            [self resetPreferredBuiltInMicrophoneForSession:s];
            if ([s respondsToSelector:@selector(isEchoCancelledInputAvailable)] && s.isEchoCancelledInputAvailable) {
                NSError *e = nil; if ([s setPrefersEchoCancelledInput:YES error:&e]) return YES; if (e) NSLog(@"Hardware echo-cancelled input unavailable: %@", e);
            } return NO;
        }
        [s setPrefersEchoCancelledInput:NO error:nil];
    } return NO;
}
- (void)start {
    NSAssert(NSThread.isMainThread, @"Audio lifecycle runs on the main thread");
    if (_enginePhase == MLAudioEnginePhase::Failed) { _enginePhase = MLAudioEnginePhase::Idle; _engineRetryCount = 0; }
    if (!_wantRunning) { _engineRetryCount = 0; _engineRecoveryCount = 0; _engineRecoveryWindow = 0; }
    _wantRunning = YES; if (_enginePhase != MLAudioEnginePhase::Idle || [self isSessionTransitioning] || _interrupted || _engineRetryTimer) return;
    auto perm = AVAudioApplication.sharedInstance.recordPermission;
    if (perm == AVAudioApplicationRecordPermissionUndetermined) {
        if (_permissionRequested) return; _permissionRequested = YES;
        [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL g) { dispatch_async(dispatch_get_main_queue(), ^{ self->_permissionRequested = NO; if (g && self->_wantRunning) [self start]; }); }]; return;
    }
    if (perm != AVAudioApplicationRecordPermissionGranted) return;
    MLAudioSettings settings = self.settings; NSUInteger gen = _lifecycleGeneration; _sessionOperation = MLAudioSessionOperation::Activating;
    dispatch_async(_sessionQueue, ^{
        AVAudioSession *s = AVAudioSession.sharedInstance; NSError *err = nil;
        BOOL btBypass = !settings.preferBluetoothHFP && MLSessionHasBluetoothHeadphoneRoute(s); self->_bluetoothA2DPBypass.store(btBypass);
        BOOL useVP = settings.enablePreprocessor && !btBypass;
        AVAudioSessionCategoryOptions opts = btBypass ? AVAudioSessionCategoryOptionAllowBluetoothA2DP : (settings.preferBluetoothHFP ? AVAudioSessionCategoryOptionAllowBluetoothHFP : AVAudioSessionCategoryOptionAllowBluetoothA2DP);
        if (settings.enablePreprocessor) opts |= AVAudioSessionCategoryOptionMixWithOthers; if (!settings.preferReceiverOverSpeaker) opts |= AVAudioSessionCategoryOptionDefaultToSpeaker;
        if (![s setCategory:AVAudioSessionCategoryPlayAndRecord mode:useVP ? AVAudioSessionModeVoiceChat : AVAudioSessionModeDefault options:opts error:&err]) { [self completeActivation:NO error:err generation:gen settings:settings]; return; }
        BOOL hwAEC = NO;
        if (btBypass) {
            if (@available(iOS 18.2, *)) if ([s respondsToSelector:@selector(setPrefersEchoCancelledInput:error:)]) [s setPrefersEchoCancelledInput:NO error:nil];
            [self resetPreferredBuiltInMicrophoneForSession:s]; [self selectPreferredInputForSession:s preferBuiltInMic:YES];
            if ([s respondsToSelector:@selector(setPreferredInputNumberOfChannels:error:)]) [s setPreferredInputNumberOfChannels:1 error:nil];
        } else { [self selectPreferredInputForSession:s preferBuiltInMic:NO]; hwAEC = [self configureEchoCancelledInputForSession:s settings:settings]; }
        if (![s setPreferredSampleRate:48000 error:&err] || ![s setPreferredIOBufferDuration:MLPreferredIOBufferDuration(settings) error:&err]) { [self completeActivation:NO error:err generation:gen settings:settings]; return; }
        if (!btBypass && !hwAEC && !settings.enablePreprocessor && [s respondsToSelector:@selector(setPreferredInputNumberOfChannels:error:)]) [s setPreferredInputNumberOfChannels:1 error:nil];
        NSError *ae = nil; if (![s setPrefersNoInterruptionsFromSystemAlerts:YES error:&ae]) NSLog(@"Audio alert interruption preference unavailable: %@", ae);
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
        if (@available(iOS 27.0, *)) if ([self usesAsynchronousSessionAPI]) {
            [s activateWithOptions:AVAudioSessionActivationOptionNone completionHandler:^(BOOL active, NSError *actErr) {
                if (active && btBypass) { dispatch_async(self->_sessionQueue, ^{ [self selectPreferredInputForSession:AVAudioSession.sharedInstance preferBuiltInMic:YES]; [self completeActivation:active error:actErr generation:gen settings:settings]; }); return; }
                [self completeActivation:active error:actErr generation:gen settings:settings];
            }]; return;
        }
#endif
        BOOL active = [s setActive:YES error:&err]; if (active && btBypass) [self selectPreferredInputForSession:s preferBuiltInMic:YES];
        [self completeActivation:active error:err generation:gen settings:settings];
    });
}
- (void)completeActivation:(BOOL)active error:(NSError *)error generation:(NSUInteger)gen settings:(MLAudioSettings)settings {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_sessionOperation = MLAudioSessionOperation::None; self->_sessionActive = self->_sessionActive || active;
        if (gen != self->_lifecycleGeneration || !self->_wantRunning || self->_interrupted) { if (self->_sessionActive) [self deactivateSession]; else if (self->_wantRunning && !self->_interrupted) [self start]; return; }
        if (!active) { NSLog(@"Audio session failed: %@", error); return; }
        [self syncSystemInputMute:self->_localMuted.load()];
        if (MLRequiresGraphRebuild(settings, self.settings)) { self->_notifyRestart = YES; [self restart]; return; }
        [self prepareEngineWithSettings:settings];
    });
}
- (void)deactivateSession {
    NSAssert(NSThread.isMainThread, @"Audio lifecycle runs on the main thread");
    if ([self isSessionTransitioning] || !_sessionActive || _enginePhase != MLAudioEnginePhase::Idle) return;
    _sessionOperation = MLAudioSessionOperation::Deactivating;
    void (^done)(BOOL, NSError *) = ^(BOOL inactive, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{ self->_sessionOperation = MLAudioSessionOperation::None; self->_sessionActive = !inactive; if (!inactive) NSLog(@"Audio session deactivation failed: %@", err); if (self->_wantRunning && !self->_interrupted) [self start]; });
    };
    dispatch_async(_sessionQueue, ^{
        AVAudioSession *s = AVAudioSession.sharedInstance;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
        if (@available(iOS 27.0, *)) if ([self usesAsynchronousSessionAPI]) { [s deactivateWithOptions:AVAudioSessionDeactivationOptionNotifyOthersOnDeactivation completionHandler:done]; return; }
#endif
        NSError *err = nil; done([s setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:&err], err);
    });
}
- (void)prepareEngineWithSettings:(MLAudioSettings)settings {
    NSAssert(NSThread.isMainThread, @"Graph transitions belong to the main thread");
    if (_enginePhase != MLAudioEnginePhase::Idle || !_wantRunning || _interrupted) return;
    _enginePhase = MLAudioEnginePhase::Preparing; size_t gen = ++_generation;
    dispatch_async(_queue, ^{
        if (gen != self->_generation || ![self startEngineWithSettings:settings]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_generation || self->_enginePhase != MLAudioEnginePhase::Preparing) return;
            if (MLRequiresGraphRebuild(settings, self.settings)) { [self restart]; return; }
            self->_appliedEngineSettings = settings; self->_enginePhase = MLAudioEnginePhase::Running; self->_running = true; self->_engineRetryCount = 0;
            [self refreshHardwareEchoCancellationState]; [self startCaptureMonitor];
            if (self->_notifyRestart) { self->_notifyRestart = NO; [NSNotificationCenter.defaultCenter postNotificationName:MLAudioDidRestartNotification object:self]; }
        });
    });
}
- (AVAudioEngine *)makeAudioEngine { return [AVAudioEngine new]; }
- (BOOL)startEngineWithSettings:(MLAudioSettings)settings {
    NSAssert(!NSThread.isMainThread, @"Audio graph construction must not block the UI");
    NSUInteger gen = _generation; NSError *err = nil; _engine = [self makeAudioEngine]; _engine.autoShutdownEnabled = NO;
    BOOL useVP = settings.enablePreprocessor && !_bluetoothA2DPBypass.load();
    if (![self configureVoiceProcessingForInput:_engine.inputNode settings:settings error:&err]) { [self engineStartupFailed:err]; return NO; }
    _format = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO];
    _stereoFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    if (useVP && [_engine respondsToSelector:@selector(outputNode)]) {
        AVAudioOutputNode *out = _engine.outputNode;
        if ([out respondsToSelector:@selector(isVoiceProcessingEnabled)] && [out respondsToSelector:@selector(setVoiceProcessingEnabled:error:)] && !out.isVoiceProcessingEnabled) [out setVoiceProcessingEnabled:YES error:nil];
    }
    BOOL realEng = [_engine isKindOfClass:AVAudioEngine.class], canAttach = [_engine respondsToSelector:@selector(attachNode:)] && [_engine respondsToSelector:@selector(connect:to:format:)];
    if (settings.enablePreprocessor && canAttach) { _playbackMixer = [AVAudioMixerNode new]; [_engine attachNode:_playbackMixer]; [_engine connect:_playbackMixer to:_engine.mainMixerNode format:realEng ? _stereoFormat : _format]; }
    if (realEng) { _environmentNode = [AVAudioEnvironmentNode new]; _environmentNode.outputType = AVAudioEnvironmentOutputTypeAuto; _environmentNode.listenerPosition = AVAudioMake3DPoint(0, 0, 0); [_engine attachNode:_environmentNode]; [_engine connect:_environmentNode to:(AVAudioNode *)_playbackMixer ?: (AVAudioNode *)_engine.mainMixerNode format:_stereoFormat]; }
    if (settings.enableSideTone && settings.sidetoneVolume > 0) { _sidetone = [AVAudioPlayerNode new]; [_engine attachNode:_sidetone]; [_engine connect:_sidetone to:_engine.mainMixerNode format:_format]; }
    MLAudioSettings cur = self.settings; _engine.mainMixerNode.outputVolume = cur.volume;
    AVAudioFormat *input = [_engine.inputNode outputFormatForBus:0];
    if (input.sampleRate <= 0 || !input.channelCount) { [self engineStartupFailed:MLAudioErr(1, @"Microphone input format is not ready")]; return NO; }
    if (!(_converter = [[AVAudioConverter alloc] initFromFormat:input toFormat:_format])) { [self engineStartupFailed:MLAudioErr(2, @"Audio conversion unavailable")]; return NO; }
    _converter.sampleRateConverterQuality = AVAudioQualityHigh; _converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Normal; _converter.downmix = NO; _converter.channelMap = @[@0];
    [self prepareEncoderWithSettings:cur]; if (gen != _generation) return NO;
    uint64_t tapBase = _tapCount; __weak MLAudio *weakSelf = self; auto buffers = std::make_shared<MLCaptureBufferQueue>(input, 8192);
    if (!buffers->valid) { [self engineStartupFailed:MLAudioErr(3, @"Microphone buffers unavailable")]; return NO; }
    _captureSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, _queue); dispatch_source_t capSrc = _captureSource;
    dispatch_source_set_event_handler(capSrc, ^{
        MLAudio *a = weakSelf; if (!a || !a->_running || gen != a->_generation) return;
        for (size_t c = 0; c < MLCaptureBufferQueue::slotCount && a->_running && gen == a->_generation; ++c) { auto *slot = buffers->front(); if (!slot) break; slot->buffer.frameLength = slot->frames; [a capture:slot->buffer]; buffers->pop(); }
        if (buffers->front()) dispatch_source_merge_data(a->_captureSource, 1);
    }); dispatch_resume(capSrc);
    auto enqueueInput = [buffers, capSrc](const AudioBufferList *bl, AVAudioFrameCount fc) {
        if (!bl || !fc) return;
        for (AVAudioFrameCount off = 0; off < fc;) { AVAudioFrameCount n = std::min(buffers->capacity, fc - off); if (!buffers->push(*bl, n, off)) break; off += n; }
        dispatch_source_merge_data(capSrc, 1);
    };
    if (canAttach) {
        double rate = input.sampleRate; AVAudioChannelCount ch = input.channelCount;
        _captureSink = [[AVAudioSinkNode alloc] initWithReceiverBlock:^OSStatus(const AudioTimeStamp *ts, AVAudioFrameCount fc, const AudioBufferList *data) {
            (void)ts; MLAudio *a = weakSelf; if (!a || gen != a->_generation) return noErr;
            if (a->_tapCount.fetch_add(1) == tapBase) { UInt32 bc = data ? data->mNumberBuffers : 0, b0 = (data && bc > 0) ? data->mBuffers[0].mDataByteSize : 0; dispatch_async(a->_queue, ^{ if (gen == a->_generation) NSLog(@"Microphone sink callbacks started: %u frames at %.0f Hz, ch=%u, buffers=%u, buf0Bytes=%u", fc, rate, (unsigned)ch, (unsigned)bc, (unsigned)b0); }); }
            if (a->_captureNeeded) enqueueInput(data, fc); return noErr;
        }]; [_engine attachNode:_captureSink]; [_engine connect:_engine.inputNode to:_captureSink format:input];
    } else {
        [_engine.inputNode installTapOnBus:0 bufferSize:settings.audioPerPacket <= 1 ? 480 : 960 format:input block:^(AVAudioPCMBuffer *buf, AVAudioTime *t) {
            (void)t; MLAudio *a = weakSelf; if (!a || gen != a->_generation) return;
            if (a->_tapCount.fetch_add(1) == tapBase) { AVAudioFrameCount f = buf.frameLength; double r = buf.format.sampleRate; dispatch_async(a->_queue, ^{ if (gen == a->_generation) NSLog(@"Microphone callbacks started: %u frames at %.0f Hz", f, r); }); }
            if (a->_captureNeeded) enqueueInput(buf.audioBufferList, buf.frameLength);
        }];
    }
    _tapInstalled = YES; if (gen != _generation) return NO;
    [_engine prepare]; if (![_engine startAndReturnError:&err]) { [self engineStartupFailed:err]; return NO; }
    [self syncVoiceProcessingInputMute];
    AVAudioSession *s = AVAudioSession.sharedInstance; BOOL ec = NO;
    if (@available(iOS 18.2, *)) if ([s respondsToSelector:@selector(isEchoCancelledInputEnabled)]) ec = s.isEchoCancelledInputEnabled;
    double sRate = [s respondsToSelector:@selector(sampleRate)] ? s.sampleRate : 0.0, ioMs = [s respondsToSelector:@selector(IOBufferDuration)] ? s.IOBufferDuration * 1000.0 : 0.0;
    NSMutableArray *inP = [NSMutableArray array], *outP = [NSMutableArray array];
    if ([s respondsToSelector:@selector(currentRoute)]) { for (AVAudioSessionPortDescription *p in s.currentRoute.inputs) [inP addObject:p.portType ?: @""]; for (AVAudioSessionPortDescription *p in s.currentRoute.outputs) [outP addObject:p.portType ?: @""]; }
    [self updateHardwareEchoCancellationActive:(!settings.enablePreprocessor && ec)];
    NSLog(@"Audio started: category=%@, mode=%@, options=%lu, voiceProcessing=%d, btBypass=%d, echoCancelledInput=%d, inRate=%.0f, inCh=%u, inFmt=%ld, interleaved=%d, hasLayout=%d, direct48k=%d, sessionRate=%.0f, ioBufMs=%.1f, routeIn=%@, routeOut=%@",
          s.category, s.mode, (unsigned long)s.categoryOptions, useVP, _bluetoothA2DPBypass.load(), ec, input.sampleRate, (unsigned)input.channelCount, (long)input.commonFormat, input.isInterleaved, input.channelLayout != nil, MLCanReadMonoFloat48kDirectly(input), sRate, ioMs, [inP componentsJoinedByString:@","], [outP componentsJoinedByString:@","]);
    return YES;
}
- (void)handleMutedSpeechActivityEvent:(AVAudioVoiceProcessingSpeechActivityEvent)ev {
    if (ev != AVAudioVoiceProcessingSpeechActivityStarted || !_running.load() || !_localMuted.load() || _localDeafened.load()) return;
    double now = NSProcessInfo.processInfo.systemUptime, prev = _lastMutedSpeechNoticeUptime.load(); if (prev > 0.0 && now - prev < 15.0) return;
    _lastMutedSpeechNoticeUptime.store(now); dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:MLAudioMutedSpeechDetectedNotification object:self]; });
}
- (BOOL)configureVoiceProcessingForInput:(AVAudioInputNode *)in settings:(MLAudioSettings)s error:(NSError **)err {
    if (!s.enablePreprocessor || _bluetoothA2DPBypass.load()) return YES;
    if (![in setVoiceProcessingEnabled:YES error:err]) return NO;
    in.voiceProcessingBypassed = NO; in.voiceProcessingAGCEnabled = YES; in.voiceProcessingOtherAudioDuckingConfiguration = {YES, AVAudioVoiceProcessingOtherAudioDuckingLevelMid};
    if ([in respondsToSelector:@selector(setMutedSpeechActivityEventListener:)]) { __weak MLAudio *w = self; [in setMutedSpeechActivityEventListener:^(AVAudioVoiceProcessingSpeechActivityEvent e) { [w handleMutedSpeechActivityEvent:e]; }]; }
    return YES;
}
- (void)syncEncoderControlsWithSettings:(MLAudioSettings)s {
    if (!_opusEncoder) return; uint32_t br = MLTargetOpusBitrate((uint32_t)s.quality, s.audioPerPacket, _bandwidthLimit.load());
    int app = MLTargetOpusApplication(s, br), sig = MLTargetOpusSignal(s, br), loss = MLTargetOpusPacketLossPerc(s, br, _networkPacketLossPerc.load());
    if (app != _appliedApplication && opus_encoder_ctl(_opusEncoder, OPUS_SET_APPLICATION(app)) == OPUS_OK) _appliedApplication = app;
    if (br != _appliedBitrate) { opus_encoder_ctl(_opusEncoder, OPUS_SET_BITRATE((opus_int32)br)); _appliedBitrate = br; }
    if (sig != _appliedSignal) { opus_encoder_ctl(_opusEncoder, OPUS_SET_SIGNAL(sig)); _appliedSignal = sig; }
    if (loss != _appliedPacketLossPerc) { opus_encoder_ctl(_opusEncoder, OPUS_SET_PACKET_LOSS_PERC(loss)); _appliedPacketLossPerc = loss; }
}
- (void)prepareEncoderWithSettings:(MLAudioSettings)s {
    if (_opusEncoder) { opus_encoder_destroy(_opusEncoder); _opusEncoder = nullptr; }
    int err = OPUS_OK; uint32_t br = MLTargetOpusBitrate((uint32_t)s.quality, s.audioPerPacket, _bandwidthLimit.load());
    int app = MLTargetOpusApplication(s, br); _opusEncoder = opus_encoder_create(48000, 1, app, &err);
    if (err != OPUS_OK || !_opusEncoder) { if (_opusEncoder) { opus_encoder_destroy(_opusEncoder); _opusEncoder = nullptr; } }
    else {
        opus_encoder_ctl(_opusEncoder, OPUS_SET_VBR(1)); opus_encoder_ctl(_opusEncoder, OPUS_SET_VBR_CONSTRAINT(0)); opus_encoder_ctl(_opusEncoder, OPUS_SET_COMPLEXITY(10));
        opus_encoder_ctl(_opusEncoder, OPUS_SET_MAX_BANDWIDTH(OPUS_BANDWIDTH_FULLBAND)); opus_encoder_ctl(_opusEncoder, OPUS_SET_INBAND_FEC(s.opusForceCELTMode ? 0 : 1));
        _appliedApplication = app; _appliedBitrate = 0; _appliedSignal = 0; _appliedPacketLossPerc = -1; [self syncEncoderControlsWithSettings:s];
    }
    [self configureActivityDetectorWithSettings:s]; [self resetCaptureDSP]; _processingLogBaseline = _processedCount;
}
- (void)configureActivityDetectorWithSettings:(MLAudioSettings)s {
    if (!(s.enablePreprocessor && s.vadKind == MLVADKindSignalToNoise)) { _spectralVAD.reset(false); _speech = 0; return; }
    if (!_spectralVAD.active) { _spectralVAD.reset(true); _vadWarmFrames = _silentVadTick = 0; }
}
- (void)schedulePlaybackCleanup {
    if (!_players.count) { if (_cleanupTimer) { dispatch_source_cancel(_cleanupTimer); _cleanupTimer = nil; } return; }
    if (!_cleanupTimer) {
        __weak MLAudio *w = self; _cleanupTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
        dispatch_source_set_event_handler(_cleanupTimer, ^{
            MLAudio *a = w; if (!a) return; NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
            for (NSNumber *ses in a->_players.allKeys) {
                MLPlayback *pb = a->_players[ses]; NSTimeInterval idle = now - pb.lastPacket;
                if (idle >= 15 && !pb->idleResetDone) {
                    pb->idleResetDone = YES; [pb disarmJitterTimer]; [pb disarmGuardTimer]; pb->jitter = MLAdaptiveJitterBuffer(); pb->decoder->reset();
                    pb->playoutEndUptime = 0.0; pb->needsFadeIn = YES; pb->utteranceEnded = YES; pb->lastSample = pb->lastSampleR = 0.f;
                    if ([pb.player isKindOfClass:AVAudioPlayerNode.class] && pb.player.isPlaying) [pb.player pause];
                    MLConnection *c = a->_connection; dispatch_async(dispatch_get_main_queue(), ^{ [c.model setTalkState:MLTalkStatePassive forSession:ses.unsignedIntegerValue]; });
                }
                if (idle >= 300) { [pb cancelTimers]; if (pb.player) { [pb.player stop]; [a->_engine detachNode:pb.player]; } [a->_players removeObjectForKey:ses]; }
            }
            [a schedulePlaybackCleanup];
        }); dispatch_resume(_cleanupTimer);
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime, nextAt = DBL_MAX;
    for (MLPlayback *pb in _players.allValues) nextAt = std::min(nextAt, pb.lastPacket + (pb->idleResetDone ? 300.0 : 15.0));
    NSTimeInterval d = std::max(0.25, nextAt - now);
    dispatch_source_set_timer(_cleanupTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, (uint64_t)((d > 20.0 ? 15.0 : 1.0) * NSEC_PER_SEC));
}
- (void)stop { NSAssert(NSThread.isMainThread, @"Audio lifecycle runs on the main thread"); _wantRunning = NO; _notifyRestart = NO; _meterOwnsCapture = false; ++_lifecycleGeneration; _lastMutedSpeechNoticeUptime.store(0.0); [self syncSystemInputMute:NO]; [self stopEngineWithCompletion:^{ [self deactivateSession]; }]; }
- (void)stopEngineWithCompletion:(dispatch_block_t)completion {
    NSAssert(NSThread.isMainThread, @"Graph transitions belong to the main thread");
    if (completion) [_engineStopCompletions addObject:[completion copy]];
    _running = false; [self updateHardwareEchoCancellationActive:NO];
    [_captureMonitorTimer invalidate]; _captureMonitorTimer = nil; _captureMonitorInterval = 0; [_engineRetryTimer invalidate]; _engineRetryTimer = nil;
    if (_enginePhase == MLAudioEnginePhase::Stopping) return; _enginePhase = MLAudioEnginePhase::Stopping; ++_generation;
    dispatch_async(_queue, ^{
        if (self->_cleanupTimer) { dispatch_source_cancel(self->_cleanupTimer); self->_cleanupTimer = nil; }
        if (self->_captureSink) { [self detachEngineNode:self->_captureSink]; self->_captureSink = nil; self->_tapInstalled = NO; }
        else if (self->_tapInstalled) { [self->_engine.inputNode removeTapOnBus:0]; self->_tapInstalled = NO; }
        if (self->_captureSource) { dispatch_source_cancel(self->_captureSource); self->_captureSource = nil; }
        [self->_engine stop]; if (self->_transmitting) [self->_connection sendOpus:[NSData data] sequence:self->_sequence terminator:YES];
        [self notifyLocalTalkState:MLTalkStatePassive onConnection:self->_connection];
        for (MLPlayback *pb in self->_players.allValues) { [pb cancelTimers]; [pb.player stop]; } [self->_players removeAllObjects];
        if (self->_opusEncoder) { opus_encoder_destroy(self->_opusEncoder); self->_opusEncoder = nullptr; }
        self->_appliedBitrate = 0; self->_appliedApplication = 0; self->_appliedSignal = 0; self->_appliedPacketLossPerc = -1;
        self->_spectralVAD.reset(false);
        [self resetCaptureDSP]; [self->_sidetoneFreeBuffers removeAllObjects]; self->_sidetoneInFlight = 0;
        if ([self->_engine respondsToSelector:@selector(inputNode)] && [self->_engine.inputNode respondsToSelector:@selector(setMutedSpeechActivityEventListener:)]) [self->_engine.inputNode setMutedSpeechActivityEventListener:nil];
        [self detachEngineNode:self->_environmentNode]; self->_environmentNode = nil; [self detachEngineNode:self->_playbackMixer]; self->_playbackMixer = nil;
        self->_stereoFormat = nil; self->_sidetone = nil; self->_converter = nil; self->_convertedInput = nil; self->_engine = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_enginePhase = MLAudioEnginePhase::Idle; NSArray<dispatch_block_t> *cs = [self->_engineStopCompletions copy]; [self->_engineStopCompletions removeAllObjects];
            for (dispatch_block_t f in cs) f();
            if (self->_wantRunning && !self->_interrupted && !self->_engineRetryTimer && ![self isSessionTransitioning] && self->_enginePhase == MLAudioEnginePhase::Idle) [self start];
        });
    });
}
- (void)engineStartupFailed:(NSError *)error {
    if (!NSThread.isMainThread) { size_t g = _generation; dispatch_async(dispatch_get_main_queue(), ^{ if (g == self->_generation && self->_enginePhase == MLAudioEnginePhase::Preparing) [self engineStartupFailed:error]; }); return; }
    NSLog(@"Audio engine startup failed: %@", error); NSUInteger lc = _lifecycleGeneration;
    [self stopEngineWithCompletion:^{
        if (lc != self->_lifecycleGeneration || !self->_wantRunning || self->_interrupted) return;
        if (self->_engineRetryCount >= 5) { self->_enginePhase = MLAudioEnginePhase::Failed; return; }
        ++self->_engineRetryCount; NSTimeInterval d = std::min(.5 * self->_engineRetryCount, 2.0); __weak MLAudio *w = self;
        self->_engineRetryTimer = [NSTimer timerWithTimeInterval:d repeats:NO block:^(NSTimer *t) { MLAudio *a = w; if (!a || t != a->_engineRetryTimer) return; a->_engineRetryTimer = nil; if (lc == a->_lifecycleGeneration && a->_wantRunning && !a->_interrupted) [a start]; }];
        [NSRunLoop.mainRunLoop addTimer:self->_engineRetryTimer forMode:NSRunLoopCommonModes];
    }];
}
- (void)restart { BOOL wanted = _wantRunning || _running; [self stop]; if (wanted) { _notifyRestart = YES; [self start]; } }
- (void)beginAudioInterruptionWithInactiveSession:(BOOL)inactive { NSAssert(NSThread.isMainThread, @"Audio lifecycle runs on the main thread"); _interrupted = YES; BOOL w = _wantRunning; [self setForceTransmit:NO]; if (inactive) _sessionActive = NO; [self stop]; _wantRunning = w; _notifyRestart = w; }
- (void)endAudioInterruptionMayResume:(BOOL)mayResume allowActivationRetry:(BOOL)allowRetry {
    NSAssert(NSThread.isMainThread, @"Audio lifecycle runs on the main thread");
    if (!_interrupted && !(allowRetry && mayResume && _wantRunning && !self.isRunning && ![self isSessionTransitioning])) return;
    _interrupted = NO; BOOL w = _wantRunning && (![self.delegate respondsToSelector:@selector(audioShouldBeRunning:)] || [self.delegate audioShouldBeRunning:self]);
    _wantRunning = w; if (w && (mayResume || _connection != nil)) [self start];
}
- (void)interrupted:(NSNotification *)n {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSNumber *tv = n.userInfo[AVAudioSessionInterruptionTypeKey]; if (!tv) return;
        if (tv.unsignedIntegerValue == AVAudioSessionInterruptionTypeBegan) { NSLog(@"Audio interrupted (legacy), connected=%d", self->_connection != nil); [self beginAudioInterruptionWithInactiveSession:NO]; }
        else if (tv.unsignedIntegerValue == AVAudioSessionInterruptionTypeEnded) { BOOL r = ([n.userInfo[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue] & AVAudioSessionInterruptionOptionShouldResume) != 0; NSLog(@"Audio interruption ended (legacy), resume=%d", r); [self endAudioInterruptionMayResume:r allowActivationRetry:NO]; }
    });
}
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
- (void)sessionBecameInactive:(NSNotification *)n {
    if (@available(iOS 27.0, *)) { AVAudioSessionDeactivationContext *ctx = n.userInfo[AVAudioSessionDeactivationContextKey]; if (!ctx || ctx.source != AVAudioSessionDeactivationSourceSystem) return; dispatch_async(dispatch_get_main_queue(), ^{ NSLog(@"Audio session interrupted by system, reason=%lu, connected=%d", (unsigned long)ctx.interruptionContext.reason, self->_connection != nil); [self beginAudioInterruptionWithInactiveSession:YES]; }); }
}
- (void)sessionMayResume:(NSNotification *)n {
    if (@available(iOS 27.0, *)) { AVAudioSessionResumptionContext *ctx = n.userInfo[AVAudioSessionResumptionContextKey]; if (!ctx) return; dispatch_async(dispatch_get_main_queue(), ^{ BOOL r = ctx.recommendation == AVAudioSessionResumptionRecommendationShouldResume; NSLog(@"Audio session resumption recommendation=%ld, connected=%d", (long)ctx.recommendation, self->_connection != nil); [self endAudioInterruptionMayResume:r allowActivationRetry:YES]; }); }
}
#endif
- (void)routeChanged:(NSNotification *)n {
    NSUInteger reason = [n.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
    BOOL devChange = reason == AVAudioSessionRouteChangeReasonNewDeviceAvailable || reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable;
    if (devChange || reason == AVAudioSessionRouteChangeReasonOverride) {
        MLAudioSettings s = self.settings; BOOL wantBypass = !s.preferBluetoothHFP && MLSessionHasBluetoothHeadphoneRoute(AVAudioSession.sharedInstance);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_wantRunning || [self isSessionTransitioning] || self->_interrupted || [self isChangingEngine]) return;
            if (self->_enginePhase == MLAudioEnginePhase::Running && wantBypass != self->_bluetoothA2DPBypass.load()) { NSLog(@"Bluetooth audio route changed (btBypass=%d -> %d); rebuilding audio session", self->_bluetoothA2DPBypass.load(), wantBypass); [self restart]; return; }
            if (!devChange) return; if (self->_enginePhase != MLAudioEnginePhase::Running) { [self start]; return; }
            AVAudioEngine *eng = self->_engine; if (!eng || !eng.isRunning) { [self recoverStoppedEngine]; return; }
            NSUInteger lc = self->_lifecycleGeneration; size_t gen = self->_generation;
            dispatch_async(self->_queue, ^{
                if (gen != self->_generation || !self->_converter || [[eng.inputNode outputFormatForBus:0] isEqual:self->_converter.inputFormat]) return;
                dispatch_async(dispatch_get_main_queue(), ^{ if (lc == self->_lifecycleGeneration && gen == self->_generation && self->_engine == eng && ![self isChangingEngine] && ![self isSessionTransitioning]) [self restart]; });
            });
        });
    }
    if (devChange || reason == AVAudioSessionRouteChangeReasonOverride || reason == AVAudioSessionRouteChangeReasonCategoryChange) {
        MLAudioSettings s = self.settings;
        if (!s.enablePreprocessor) dispatch_async(_sessionQueue, ^{ if (self->_running.load() && !self->_bluetoothA2DPBypass.load()) [self configureEchoCancelledInputForSession:AVAudioSession.sharedInstance settings:s]; [self refreshHardwareEchoCancellationState]; });
        else [self refreshHardwareEchoCancellationState];
    }
}
- (void)recoverStoppedEngine {
    NSAssert(NSThread.isMainThread, @"Audio recovery runs on the main thread");
    if (!_wantRunning || _interrupted || [self isSessionTransitioning] || _enginePhase != MLAudioEnginePhase::Running || !_engine || _engine.isRunning || ![self consumeEngineRecoveryAttempt]) return;
    _enginePhase = MLAudioEnginePhase::Recovering; _running = false; AVAudioEngine *eng = _engine; NSUInteger lc = _lifecycleGeneration; size_t gen = _generation;
    dispatch_async(_queue, ^{
        if (gen != self->_generation) return; NSError *err = nil; BOOL restored = NO;
        if (!(self->_converter && ![[eng.inputNode outputFormatForBus:0] isEqual:self->_converter.inputFormat])) {
            [eng prepare];
            if ((restored = [eng startAndReturnError:&err])) {
                [self->_sidetone stop]; if (self->_sidetoneInFlight || ![self->_sidetone isKindOfClass:AVAudioPlayerNode.class]) [self->_sidetone play];
                for (MLPlayback *pb in self->_players.allValues) { [pb disarmJitterTimer]; [pb disarmGuardTimer]; if (!pb.player) continue; [pb.player stop]; pb->playoutEndUptime = 0.0; ++pb->generation; pb->decoder->reset(); pb->needsFadeIn = YES; pb->lastSample = pb->lastSampleR = 0.f; if (!pb->idleResetDone || ![pb.player isKindOfClass:AVAudioPlayerNode.class]) [pb.player play]; }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (lc != self->_lifecycleGeneration || gen != self->_generation || self->_engine != eng) return;
            self->_enginePhase = MLAudioEnginePhase::Running; if (!self->_wantRunning || self->_interrupted) return;
            if (MLRequiresGraphRebuild(self->_appliedEngineSettings, self.settings)) { [self restart]; return; }
            if (restored) self->_running = true; else [self engineStartupFailed:err];
        });
    });
}
- (BOOL)consumeEngineRecoveryAttempt { NSTimeInterval now = NSProcessInfo.processInfo.systemUptime; if (!_engineRecoveryWindow || now - _engineRecoveryWindow > 30) { _engineRecoveryWindow = now; _engineRecoveryCount = 0; } if (_engineRecoveryCount >= 3) return NO; ++_engineRecoveryCount; return YES; }
- (void)scheduleCaptureMonitorTimerWithInterval:(NSTimeInterval)iv {
    [_captureMonitorTimer invalidate]; _captureMonitorInterval = iv; __weak MLAudio *w = self;
    _captureMonitorTimer = [NSTimer timerWithTimeInterval:iv repeats:YES block:^(NSTimer *t) { (void)t; [w checkCaptureHealth]; }];
    _captureMonitorTimer.tolerance = iv * .25; [NSRunLoop.mainRunLoop addTimer:_captureMonitorTimer forMode:NSRunLoopCommonModes];
}
- (void)updateCaptureMonitorCadence { if (_enginePhase == MLAudioEnginePhase::Running && _captureMonitorTimer) { NSTimeInterval d = _captureNeeded ? (_inBackground ? 15.0 : 2.0) : (_inBackground ? 60.0 : 30.0); if (d != _captureMonitorInterval) [self scheduleCaptureMonitorTimerWithInterval:d]; } }
- (void)startCaptureMonitor { [_captureMonitorTimer invalidate]; _lastTapSeen = _tapCount; _lastProcessedSeen = _processedCount; _tapChangedAt = _processedChangedAt = NSProcessInfo.processInfo.systemUptime; _captureWarmup = false; [self scheduleCaptureMonitorTimerWithInterval:_captureNeeded ? (_inBackground ? 15.0 : 2.0) : (_inBackground ? 60.0 : 30.0)]; }
- (BOOL)captureHasStalled {
    if (_enginePhase != MLAudioEnginePhase::Running || !_tapInstalled || !_engine) return NO;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime; uint64_t taps = _tapCount, proc = _processedCount; BOOL warm = _captureWarmup.exchange(false);
    if (taps != _lastTapSeen) { _lastTapSeen = taps; _tapChangedAt = now; } if (proc != _lastProcessedSeen || warm) { _lastProcessedSeen = proc; _processedChangedAt = now; }
    NSTimeInterval lim = std::max(4.0, _captureMonitorInterval * 2.0); return now - _tapChangedAt > lim || (_captureNeeded && now - _processedChangedAt > lim);
}
- (void)checkCaptureHealth {
    NSAssert(NSThread.isMainThread, @"Capture recovery runs on the main thread");
    if (!_wantRunning || _interrupted || [self isSessionTransitioning] || _enginePhase != MLAudioEnginePhase::Running || !_tapInstalled || !_engine) return;
    if (!_engine.isRunning) { [self recoverStoppedEngine]; return; }
    if (![self captureHasStalled] || ![self consumeEngineRecoveryAttempt]) return;
    NSLog(@"Microphone data stalled; rebuilding the audio session"); _notifyRestart = YES;
    [self stopEngineWithCompletion:^{ if (self->_sessionActive) [self deactivateSession]; else if (self->_wantRunning && !self->_interrupted) [self start]; }];
}
- (void)engineConfigurationChanged:(NSNotification *)n { uintptr_t eng = (uintptr_t)(__bridge void *)n.object; size_t gen = _generation; dispatch_async(dispatch_get_main_queue(), ^{ if (![self isChangingEngine] && gen == self->_generation && eng == (uintptr_t)(__bridge void *)self->_engine) [self recoverStoppedEngine]; }); }
- (void)mediaReset:(NSNotification *)n { (void)n; dispatch_async(dispatch_get_main_queue(), ^{ [self restart]; }); }
- (AVAudioPCMBuffer *)sidetoneBufferWithCapacity:(AVAudioFrameCount)cap {
    if (!_format) return nil;
    while (_sidetoneFreeBuffers.count) { AVAudioPCMBuffer *c = _sidetoneFreeBuffers.lastObject; [_sidetoneFreeBuffers removeLastObject]; if (c.frameCapacity >= cap && [c.format isEqual:_format]) return c; }
    return [[AVAudioPCMBuffer alloc] initWithPCMFormat:_format frameCapacity:std::max<AVAudioFrameCount>(cap, 2880)];
}
- (void)recycleSidetoneBuffer:(AVAudioPCMBuffer *)b { if (b && _format && [b.format isEqual:_format] && _sidetoneFreeBuffers.count < 16) [_sidetoneFreeBuffers addObject:b]; }
- (void)compactPendingForIncoming:(size_t)incoming {
    if (!_pendingReadOffset) return;
    if (_pendingReadOffset == _pending.size()) { _pending.clear(); _pendingReadOffset = 0; return; }
    if (_pendingReadOffset >= 4096 || (incoming && _pending.size() + incoming > _pending.capacity())) {
        size_t rem = _pending.size() - _pendingReadOffset; std::memmove(_pending.data(), _pending.data() + _pendingReadOffset, rem * sizeof(float)); _pending.resize(rem); _pendingReadOffset = 0;
    }
}
- (void)capture:(AVAudioPCMBuffer *)input {
    if (!_captureNeeded) return; AVAudioPCMBuffer *converted = input;
    if (!MLCanReadMonoFloat48kDirectly(input.format)) {
        AVAudioFrameCount cap = (AVAudioFrameCount)ceil(input.frameLength * 48000.0 / input.format.sampleRate) + 64;
        if (!_convertedInput || _convertedInput.frameCapacity < cap) _convertedInput = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_format frameCapacity:cap];
        converted = _convertedInput; converted.frameLength = 0; __block BOOL supplied = NO; NSError *err = nil;
        if ([_converter convertToBuffer:converted error:&err withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount r, AVAudioConverterInputStatus *st) { (void)r; if (supplied) { *st = AVAudioConverterInputStatus_NoDataNow; return nil; } supplied = YES; *st = AVAudioConverterInputStatus_HaveData; return input; }] == AVAudioConverterOutputStatus_Error || !converted.frameLength) return;
    }
    MLAudioSettings s = self.settings; AVAudioFrameCount fc = converted.frameLength; float *const *cd = converted.floatChannelData; if (!fc || !cd || !cd[0]) return;
    if (_processedCount.fetch_add(1) == _processingLogBaseline) NSLog(@"Microphone PCM processing started: %u frames", fc);
    [self compactPendingForIncoming:fc]; size_t prevSz = _pending.size(); _pending.resize(prevSz + fc); float *out = _pending.data() + prevSz; const float *in = cd[0];
    if (s.enablePreprocessor && _bluetoothA2DPBypass.load()) { for (AVAudioFrameCount i = 0; i < fc; ++i) out[i] = _captureHPF.process(std::isfinite(in[i]) ? (in[i] * s.micBoost) : 0.f); MLScaleAndSoftLimit(out, out, fc, 1.f); }
    else MLScaleAndSoftLimit(out, in, fc, s.micBoost);
    size_t samples = (size_t)s.audioPerPacket * 480;
    while (_pending.size() - _pendingReadOffset >= samples) {
        const float *pkt = _pending.data() + _pendingReadOffset; float peak = MLPeakAbs(pkt, samples), prob = 0.f; BOOL subFloor = peak < 0.00177828f;
        if (s.enablePreprocessor && s.vadKind == MLVADKindSignalToNoise && _spectralVAD.active) {
            if (!subFloor || _vadWarmFrames < 4) {
                if (_vadWarmFrames < 4) ++_vadWarmFrames;
                for (size_t off = 0; off < samples; off += 480) prob = std::max(prob, _spectralVAD.process(pkt + off));
            } else {
                _spectralVAD.prob *= 0.5f;
                if ((++_silentVadTick & 31) == 0) (void)_spectralVAD.process(pkt);
            }
        }
        float db = peak <= 1e-6f ? -96.f : std::max(-96.f, 20.f * log10f(peak)); if (subFloor) prob = 0.f; _peak = db; _speech = prob;
        float lvl = (s.vadKind == MLVADKindSignalToNoise && s.enablePreprocessor && _spectralVAD.active) ? prob : (db + 96.f) / 96.f;
        BOOL tx = NO; MLConnection *conn = _connection;
        if (_localMuted) { _vadHold.reset(); tx = NO; } else if (s.transmitType == MLTransmitTypeContinuous) { _vadHold.reset(); tx = YES; }
        else if (s.transmitType == MLTransmitTypeToggle) { _vadHold.reset(); tx = (BOOL)_forced.load(); }
        else tx = _vadHold.evaluate(lvl, s.vadMin, s.vadMax, s.vadHoldTime, (double)samples / 48000.0);
        BOOL fadeOpen = !_transmitting; std::array<float, 2880> fadeBuf;
        auto encodeAndSend = [&](const float *pcm, size_t cnt, uint64_t seq) {
            if (!_opusEncoder || !conn) return; [self syncEncoderControlsWithSettings:s]; const float *src = pcm;
            if (fadeOpen) { std::memcpy(fadeBuf.data(), pcm, cnt * sizeof(float)); MLApplyFadeIn(fadeBuf.data(), (AVAudioFrameCount)cnt); src = fadeBuf.data(); fadeOpen = NO; }
            opus_int32 w = opus_encode_float(_opusEncoder, src, (int)cnt, reinterpret_cast<unsigned char *>(_encodedBuffer.data()), (opus_int32)_encodedBuffer.size());
            if (w > 0) [conn sendOpus:[NSData dataWithBytes:_encodedBuffer.data() length:(NSUInteger)w] sequence:seq terminator:NO];
        };
        if (tx && conn) {
            if (!_transmitting && s.transmitType == MLTransmitTypeVAD && _vadPreRollCount) {
                uint64_t win = (uint64_t)(samples / 480) * 2;
                for (size_t k = 0; k < _vadPreRollCount; ++k) { const auto &pre = _vadPreRoll[(_vadPreRollHead + k) & 1]; if (pre.count == samples && pre.sequence < _sequence && (_sequence - pre.sequence) <= win) encodeAndSend(pre.samples.data(), pre.count, pre.sequence); }
            }
            _vadPreRollHead = _vadPreRollCount = 0; encodeAndSend(pkt, samples, _sequence);
        } else if (_transmitting && conn) {
            NSData *tail = [NSData data];
            if (_opusEncoder) {
                size_t fn = std::min<size_t>(samples, MLPlaybackFadeFrames); std::memcpy(fadeBuf.data(), pkt, fn * sizeof(float));
                if (samples > fn) std::memset(fadeBuf.data() + fn, 0, (samples - fn) * sizeof(float));
                MLApplyFadeOut(fadeBuf.data(), (AVAudioFrameCount)fn); [self syncEncoderControlsWithSettings:s];
                opus_int32 w = opus_encode_float(_opusEncoder, fadeBuf.data(), (int)samples, reinterpret_cast<unsigned char *>(_encodedBuffer.data()), (opus_int32)_encodedBuffer.size());
                if (w > 0) tail = [NSData dataWithBytes:_encodedBuffer.data() length:(NSUInteger)w]; opus_encoder_ctl(_opusEncoder, OPUS_RESET_STATE);
            }
            [conn sendOpus:tail sequence:_sequence terminator:YES]; _vadPreRollHead = _vadPreRollCount = 0;
        } else if (!_localMuted && s.transmitType == MLTransmitTypeVAD) {
            size_t maxPre = s.audioPerPacket <= 2 ? 2 : 1; while (_vadPreRollCount >= maxPre) { _vadPreRollHead = (_vadPreRollHead + 1) & 1; --_vadPreRollCount; }
            auto &slot = _vadPreRoll[(_vadPreRollHead + _vadPreRollCount++) & 1]; slot.sequence = _sequence; slot.count = samples; std::memcpy(slot.samples.data(), pkt, samples * sizeof(float));
        } else _vadPreRollHead = _vadPreRollCount = 0;
        if (tx != _transmitting) [self notifyLocalTalkState:tx ? MLTalkStateTalking : MLTalkStatePassive onConnection:conn];
        if (s.enableSideTone && s.sidetoneVolume > 0 && tx && _sidetone && _sidetoneInFlight < 8) {
            if (AVAudioPCMBuffer *b = [self sidetoneBufferWithCapacity:(AVAudioFrameCount)samples]) {
                if ([_sidetone isKindOfClass:AVAudioPlayerNode.class] && !_sidetone.isPlaying) [_sidetone play];
                b.frameLength = (AVAudioFrameCount)samples; MLScaleCopy(b.floatChannelData[0], pkt, samples, s.sidetoneVolume); ++_sidetoneInFlight; size_t gen = _generation; __weak MLAudio *w = self;
                [_sidetone scheduleBuffer:b completionCallbackType:AVAudioPlayerNodeCompletionDataRendered completionHandler:^(AVAudioPlayerNodeCompletionCallbackType t) { (void)t; MLAudio *a = w; if (!a) return; dispatch_async(a->_queue, ^{ if (gen == a->_generation) { if (a->_sidetoneInFlight > 0) --a->_sidetoneInFlight; [a recycleSidetoneBuffer:b]; if (!a->_sidetoneInFlight && !a->_transmitting && [a->_sidetone isKindOfClass:AVAudioPlayerNode.class] && a->_sidetone.isPlaying) [a->_sidetone pause]; } }); }];
            }
        }
        _transmitting = tx; _sequence += samples / 480; _pendingReadOffset += samples;
    }
    [self compactPendingForIncoming:0];
}
- (void)receiveOpus:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)seq terminator:(BOOL)term {
    MLConnection *c; { std::lock_guard g(_playbackRoutingMutex); c = _playbackConnection; } [self receiveOpus:data session:session sequence:seq terminator:term fromConnection:c];
}
- (void)receiveOpus:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)seq terminator:(BOOL)term fromConnection:(MLConnection *)conn {
    if (!conn || !_running || _localDeafened) return; uint64_t connRev, userRev;
    { std::lock_guard g(_playbackRoutingMutex); if (conn != _playbackConnection) return;
      auto it = _userPlaybackStates.find(session); if (it != _userPlaybackStates.end() && it->second.muted) return;
      userRev = it == _userPlaybackStates.end() ? 0 : it->second.revision; connRev = _playbackConnectionRevision; }
    if (_queuedPlaybackPackets.fetch_add(1) >= 128) { --_queuedPlaybackPackets; return; }
    size_t gen = _generation; NSTimeInterval rxAt = NSProcessInfo.processInfo.systemUptime;
    dispatch_async(_queue, ^{
        --self->_queuedPlaybackPackets;
        if (!self->_running || self->_localDeafened || gen != self->_generation || NSProcessInfo.processInfo.systemUptime - rxAt > .25) return;
        { std::lock_guard g(self->_playbackRoutingMutex); auto it = self->_userPlaybackStates.find(session); uint64_t cur = it == self->_userPlaybackStates.end() ? 0 : it->second.revision;
          if (connRev != self->_playbackConnectionRevision || conn != self->_playbackConnection || cur != userRev || (it != self->_userPlaybackStates.end() && it->second.muted)) return; }
        [self enqueueOpusFrame:data session:session sequence:seq terminator:term];
    });
}
- (void)enqueueOpusFrame:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)seq terminator:(BOOL)term {
    unsigned frames = data.length ? mumble::Opus::packetFrames(MLBytes(data), 48000) : 0; if (data.length && (!frames || frames > 5760)) return;
    MLPlayback *pb = _players[@(session)]; BOOL needClean = NO;
    if (!pb) { if (!data.length) return; pb = [MLPlayback new]; _players[@(session)] = pb; needClean = YES; }
    else if (pb->idleResetDone) needClean = YES;
    pb->idleResetDone = NO; MLAdaptiveJitterBuffer::Packet p; p.sequence = seq; p.ticks = (frames + 479) / 480; p.terminator = term;
    if (data.length) { const auto *b = (const uint8_t *)data.bytes; p.bytes.assign(b, b + data.length); }
    double now = NSProcessInfo.processInfo.systemUptime; if (pb->jitter.push(std::move(p), now)) { pb.lastPacket = now; if (needClean || !_cleanupTimer) [self schedulePlaybackCleanup]; [self drainJitterForSession:session playback:pb]; }
}
- (AVAudioFormat *)playbackFormatForChannels:(uint8_t)ch { return ch == 2 ? (_stereoFormat ?: (_stereoFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2])) : _format; }
- (void)connectPlaybackPlayer:(AVAudioPlayerNode *)p channels:(uint8_t)ch {
    if (!_engine || !p) return; AVAudioFormat *fmt = [self playbackFormatForChannels:ch];
    if (_environmentNode) { p.renderingAlgorithm = AVAudio3DMixingRenderingAlgorithmAuto; [_engine connect:p to:_environmentNode format:fmt]; }
    else [_engine connect:p to:(AVAudioNode *)_playbackMixer ?: (AVAudioNode *)_engine.mainMixerNode format:fmt];
}
- (void)appendFadeOutTailForPlayback:(MLPlayback *)pb now:(double)now {
    AVAudioFormat *fmt = [self playbackFormatForChannels:pb ? pb->channels : 1]; if (!pb || !pb.player || !fmt) return;
    if (pb->playoutEndUptime - now > 0.001 && [pb isAudible]) if (AVAudioPCMBuffer *tail = [pb bufferWithFormat:fmt]) {
        tail.frameLength = MLPlaybackFadeFrames;
        for (AVAudioChannelCount ch = 0; ch < tail.format.channelCount; ++ch) MLFillFadeOutTail(tail.floatChannelData[ch], ch == 0 ? pb->lastSample : pb->lastSampleR);
        pb->playoutEndUptime = std::max(now, pb->playoutEndUptime) + (double)MLPlaybackFadeFrames / 48000.0; [self scheduleBuffer:tail forPlayback:pb];
    }
    pb->lastSample = pb->lastSampleR = 0.f; pb->needsFadeIn = YES;
}
- (void)armUnderrunGuardForSession:(NSUInteger)session playback:(MLPlayback *)pb now:(double)now {
    if (!pb || !pb.player || pb->utteranceEnded || ![pb isAudible] || pb->playoutEndUptime <= now) { [pb disarmGuardTimer]; return; }
    if (!pb->guardTimer) {
        pb->guardTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue); __weak MLAudio *w = self; __weak MLPlayback *wp = pb;
        dispatch_source_set_event_handler(pb->guardTimer, ^{
            MLAudio *a = w; MLPlayback *p = wp; if (!a || !p) return; [p disarmGuardTimer];
            if (a->_players[@(session)] != p || !a->_running || a->_localDeafened) return;
            double cur = NSProcessInfo.processInfo.systemUptime; [a drainJitterForSession:session playback:p]; if (p->utteranceEnded || ![p isAudible]) return;
            if (p->playoutEndUptime - cur <= MLPlaybackUnderrunGuardLead + 0.004 && p->jitter.size() == 0) [a appendFadeOutTailForPlayback:p now:cur];
            else if (p->playoutEndUptime > cur) [a armUnderrunGuardForSession:session playback:p now:cur];
        }); dispatch_resume(pb->guardTimer);
    }
    double d = std::max(0.001, (pb->playoutEndUptime - MLPlaybackUnderrunGuardLead) - now); pb->guardTimerArmed = YES;
    dispatch_source_set_timer(pb->guardTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, 2 * NSEC_PER_MSEC);
}
- (void)drainJitterForSession:(NSUInteger)session playback:(MLPlayback *)pb {
    if (_players[@(session)] != pb || !_running || _localDeafened) { [pb disarmJitterTimer]; return; }
    double now = NSProcessInfo.processInfo.systemUptime;
    while (auto p = pb->jitter.pop(now)) {
        if (p->reset) {
            double unp = pb->playoutEndUptime - now; BOOL flush = pb.player && unp > 0.40;
            if (flush) { [pb.player stop]; pb->playoutEndUptime = 0.0; ++pb->generation; [pb.player play]; pb->lastSample = pb->lastSampleR = 0.f; unp = 0.0; }
            if (flush || unp <= 0.002 || p->sequence != pb->nextSequence) { pb->decoder->reset(); pb->needsFadeIn = YES; }
            pb->nextSequence = p->sequence; pb->utteranceEnded = NO;
        }
        [self playOpusFrame:[NSData dataWithBytes:p->bytes.data() length:p->bytes.size()] session:session sequence:p->sequence terminator:p->terminator]; now = NSProcessInfo.processInfo.systemUptime;
    }
    auto dl = pb->jitter.nextDeadline(); if (!dl) { [pb disarmJitterTimer]; return; }
    if (!pb->jitterTimer) {
        pb->jitterTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue); __weak MLAudio *w = self; __weak MLPlayback *wp = pb;
        dispatch_source_set_event_handler(pb->jitterTimer, ^{ MLAudio *a = w; MLPlayback *p = wp; if (!a || !p) return; [p disarmJitterTimer]; [a drainJitterForSession:session playback:p]; }); dispatch_resume(pb->jitterTimer);
    }
    pb->jitterTimerArmed = YES; dispatch_source_set_timer(pb->jitterTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(std::max(.001, *dl - now) * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, NSEC_PER_MSEC);
}
- (void)playOpusFrame:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)seq terminator:(BOOL)term {
    MLPlayback *pb = _players[@(session)]; if (!pb && data.length) { pb = [MLPlayback new]; _players[@(session)] = pb; } if (!pb) return;
    uint8_t pktCh = data.length ? (mumble::Opus::packetChannels(MLBytes(data)) == 2 ? 2 : 1) : pb->channels;
    if (pktCh != pb->channels) {
        pb->channels = pktCh; pb->decoder = std::make_unique<mumble::Opus::Decoder>(pktCh); pb->decoder->init(); pb->needsFadeIn = YES; pb->lastSample = pb->lastSampleR = 0.f; pb->applied3DMode = -1;
        if (pb.player && _engine) { [pb.player stop]; [self connectPlaybackPlayer:pb.player channels:pktCh]; [pb.player play]; pb->playoutEndUptime = 0.0; ++pb->generation; }
    }
    if (!pb.player && data.length) { pb.player = [AVAudioPlayerNode new]; pb->applied3DMode = -1; pb.lastPacket = NSProcessInfo.processInfo.systemUptime; [_engine attachNode:pb.player]; [self connectPlaybackPlayer:pb.player channels:pb->channels]; [pb.player play]; _players[@(session)] = pb; [self schedulePlaybackCleanup]; }
    else if (data.length && [pb.player isKindOfClass:AVAudioPlayerNode.class] && !pb.player.isPlaying) { [pb.player play]; }
    float gain = 1.f, px = 0.f, py = 0.f, pz = 0.f; BOOL hasPos = NO;
    { std::lock_guard g(_playbackRoutingMutex); if (auto it = _userPlaybackStates.find(session); it != _userPlaybackStates.end()) { gain = it->second.volume; hasPos = it->second.hasPosition; px = it->second.x; py = it->second.y; pz = it->second.z; } }
    if (_environmentNode && [pb.player isKindOfClass:AVAudioPlayerNode.class]) {
        int8_t mode = (hasPos || pb->channels == 1) ? 1 : 0; float tx = (mode && hasPos) ? px : 0.f, ty = (mode && hasPos) ? py : 0.f, tz = (mode && hasPos) ? -pz : 0.f;
        if (mode != pb->applied3DMode || std::fabs(tx - pb->appliedX) > 1e-4f || std::fabs(ty - pb->appliedY) > 1e-4f || std::fabs(tz - pb->appliedZ) > 1e-4f) {
            pb->applied3DMode = mode; pb->appliedX = tx; pb->appliedY = ty; pb->appliedZ = tz;
            pb.player.sourceMode = mode ? AVAudio3DMixingSourceModePointSource : AVAudio3DMixingSourceModeBypass;
            if (mode) pb.player.pointSourceInHeadMode = AVAudio3DMixingPointSourceInHeadModeBypass;
            pb.player.position = AVAudioMake3DPoint(tx, ty, tz);
        }
    }
    AVAudioFormat *fmt = [self playbackFormatForChannels:pb->channels]; double now = NSProcessInfo.processInfo.systemUptime; pb.lastPacket = now; pb->idleResetDone = NO;
    if (!data.length) { if (term) { [self appendFadeOutTailForPlayback:pb now:now]; pb->utteranceEnded = YES; [pb disarmGuardTimer]; } return; }
    if (seq < pb->nextSequence) return;
    double unp = pb->playoutEndUptime - now; BOOL dry = unp <= 0.002; if (dry) { pb->lastSample = pb->lastSampleR = 0.f; pb->needsFadeIn = YES; }
    if (pb->utteranceEnded) { pb->decoder->reset(); pb->nextSequence = seq; pb->needsFadeIn = YES; pb->utteranceEnded = NO; }
    uint64_t gap = seq - pb->nextSequence; unsigned pktSmp = mumble::Opus::packetFrames(MLBytes(data), 48000), pktTicks = (pktSmp + 479) / 480;
    if (unp > .40 || gap > 10 || (dry && gap > pktTicks)) {
        if (unp > .40) { [pb.player stop]; pb->playoutEndUptime = 0.0; ++pb->generation; [pb.player play]; pb->lastSample = pb->lastSampleR = 0.f; dry = YES; }
        pb->decoder->reset(); pb->needsFadeIn = YES; gap = 0;
    }
    auto decodeInto = [&](AVAudioPCMBuffer *dst, size_t maxF, mumble::BufViewConst inB, bool fec) {
        if (pb->channels == 1) dst.frameLength = (AVAudioFrameCount)(*pb->decoder)(mumble::Opus::FloatView(dst.floatChannelData[0], maxF), inB, fec).size();
        else { pb->stereoScratch.resize(maxF * 2); auto dec = (*pb->decoder)(mumble::Opus::FloatView(pb->stereoScratch.data(), maxF * 2), inB, fec); AVAudioFrameCount f = (AVAudioFrameCount)(dec.size() / 2); dst.frameLength = f; MLDeinterleaveStereo(dst.floatChannelData[0], dst.floatChannelData[1], dec.data(), f); }
    };
    auto scheduleDecoded = [&](AVAudioPCMBuffer *buf, BOOL endFade) {
        if (!buf || !buf.frameLength) return; double sNow = NSProcessInfo.processInfo.systemUptime;
        if (pb->playoutEndUptime - sNow <= 0.002) {
            pb->lastSample = pb->lastSampleR = 0.f; pb->needsFadeIn = YES;
            if (AVAudioPCMBuffer *pre = [pb bufferWithFormat:fmt]) {
                pre.frameLength = MLPlaybackPrerollFrames;
                for (AVAudioChannelCount ch = 0; ch < pre.format.channelCount; ++ch) if (pre.floatChannelData && pre.floatChannelData[ch]) std::memset(pre.floatChannelData[ch], 0, (size_t)MLPlaybackPrerollFrames * sizeof(float));
                pb->playoutEndUptime = std::max(sNow, pb->playoutEndUptime) + (double)MLPlaybackPrerollFrames / 48000.0; [self scheduleBuffer:pre forPlayback:pb];
            }
        }
        BOOL doIn = pb->needsFadeIn;
        for (AVAudioChannelCount ch = 0; ch < buf.format.channelCount; ++ch) {
            float *s = buf.floatChannelData[ch]; MLScaleAndSoftLimit(s, s, buf.frameLength, gain);
            if (doIn) MLApplyTransitionRamp(s, buf.frameLength, ch == 0 ? pb->lastSample : pb->lastSampleR);
            if (endFade) MLApplyFadeOut(s, buf.frameLength); else (ch == 0 ? pb->lastSample : pb->lastSampleR) = s[buf.frameLength - 1];
        }
        pb->needsFadeIn = endFade; if (endFade) { pb->utteranceEnded = YES; pb->lastSample = pb->lastSampleR = 0.f; [pb disarmGuardTimer]; }
        pb->playoutEndUptime = std::max(sNow, pb->playoutEndUptime) + (double)buf.frameLength / 48000.0; [self scheduleBuffer:buf forPlayback:pb];
    };
    if (gap) {
        BOOL fecOK = NO;
        if (gap == pktTicks && pktSmp > 0 && pktSmp <= 5760) if (AVAudioPCMBuffer *rec = [pb bufferWithFormat:fmt]) { decodeInto(rec, pktSmp, MLBytes(data), true); if (rec.frameLength) { scheduleDecoded(rec, NO); fecOK = YES; } else [pb recycleBuffer:rec]; }
        if (!fecOK && !dry && gap <= 10) for (uint64_t i = 0; i < gap; ++i) { AVAudioPCMBuffer *c = [pb bufferWithFormat:fmt]; if (!c) break; decodeInto(c, 480, {}, false); if (c.frameLength) scheduleDecoded(c, NO); else [pb recycleBuffer:c]; }
    }
    AVAudioPCMBuffer *buf = [pb bufferWithFormat:fmt]; if (!buf) return;
    decodeInto(buf, 5760, MLBytes(data), false); if (!buf.frameLength) { [pb recycleBuffer:buf]; return; }
    pb->nextSequence = seq + buf.frameLength / 480; scheduleDecoded(buf, term);
    if (!term) [self armUnderrunGuardForSession:session playback:pb now:NSProcessInfo.processInfo.systemUptime];
}
- (void)scheduleBuffer:(AVAudioPCMBuffer *)buf forPlayback:(MLPlayback *)pb { [pb.player scheduleBuffer:buf completionCallbackType:AVAudioPlayerNodeCompletionDataRendered completionHandler:^(AVAudioPlayerNodeCompletionCallbackType t) { (void)t; dispatch_async(self->_queue, ^{ [pb recycleBuffer:buf]; }); }]; }
- (NSDictionary *)copyAudioEncoderDebugInfo {
    __block opus_int32 br = 0, cx = 0, vbr = 0, fec = 0, bw = 0, loss = 0, app = 0, sig = 0;
    dispatch_sync(_queue, ^{
        if (!self->_opusEncoder) return;
        opus_encoder_ctl(self->_opusEncoder, OPUS_GET_BITRATE(&br)); opus_encoder_ctl(self->_opusEncoder, OPUS_GET_COMPLEXITY(&cx)); opus_encoder_ctl(self->_opusEncoder, OPUS_GET_VBR(&vbr)); opus_encoder_ctl(self->_opusEncoder, OPUS_GET_INBAND_FEC(&fec));
        opus_encoder_ctl(self->_opusEncoder, OPUS_GET_MAX_BANDWIDTH(&bw)); opus_encoder_ctl(self->_opusEncoder, OPUS_GET_PACKET_LOSS_PERC(&loss)); opus_encoder_ctl(self->_opusEncoder, OPUS_GET_APPLICATION(&app)); opus_encoder_ctl(self->_opusEncoder, OPUS_GET_SIGNAL(&sig));
    });
    return @{@"bitrate": @(br), @"complexity": @(cx), @"vbr": @(vbr), @"inbandFEC": @(fec), @"maxBandwidth": @(bw), @"packetLossPerc": @(loss), @"application": @(app), @"signal": @(sig)};
}
- (NSDictionary *)copyAudioOutputMixerDebugInfo {
    __block NSMutableArray *src = [NSMutableArray array];
    dispatch_sync(_queue, ^{ for (NSNumber *s in self->_players) [src addObject:@{@"kind": @"Opus", @"identifier": s.stringValue}]; });
    return @{@"last-update": NSDate.date, @"sources": src, @"removed": @[]};
}
@end
