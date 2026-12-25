#import "MLInternal.h"
#include <cctype>
#include <cstring>
@interface MLChannel (SortedCache)
- (void)invalidateSortedChannels;
- (void)invalidateSortedUsers;
@end
namespace {
static inline BOOL MLUserIsMuted(MLUser *u) { return u.isMuted || u.isSelfMuted || u.isSuppressed || u.isDeafened || u.isSelfDeafened; }
static inline bool MLWord(unsigned char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'; }
static inline bool MLSpace(unsigned char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v'; }
static inline bool MLIEq(std::string_view a, std::string_view b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); ++i) if (std::tolower((unsigned char)a[i]) != std::tolower((unsigned char)b[i])) return false;
    return true;
}
static NSArray *MLSortedCache(NSMutableArray *src, NSArray *__strong *cache, __weak id *first, __weak id *last, NSComparator cmp) {
    NSUInteger n = src.count;
    if (*cache && (*cache).count == n && (!n || (*first == src.firstObject && *last == src.lastObject))) return *cache;
    *cache = n > 1 ? [src sortedArrayUsingComparator:cmp] : [src copy]; *first = src.firstObject; *last = src.lastObject; return *cache;
}
}
@implementation MLUser
@synthesize localMuted = _localMuted, localVolume = _localVolume;
- (instancetype)init { if ((self = [super init])) { _userId = -1; _userName = @""; _localVolume = 1.f; } return self; }
- (BOOL)isAuthenticated { return _userId >= 0; }
- (void)setLocalMuted:(BOOL)m { if (_localMuted != m) { _localMuted = m; [_audioModel userLocalMuteChanged:self]; } }
- (void)setLocalVolume:(float)v { float c = fminf(fmaxf(v, 0.f), 2.f); if (fabsf(_localVolume - c) >= 1e-4f) { _localVolume = c; [_audioModel userLocalVolumeChanged:self]; } }
- (void)setUserName:(NSString *)n { if (![_userName isEqualToString:n]) { _userName = [n copy]; [_channel invalidateSortedUsers]; } }
@end
@implementation MLChannel { NSArray *_sortedChannels, *_sortedUsers; __weak id _cachedFirstChild, _cachedLastChild, _cachedFirstUser, _cachedLastUser; }
- (instancetype)init { if ((self = [super init])) { _channelName = @""; _childStorage = [NSMutableArray array]; _userStorage = [NSMutableArray array]; _linkStorage = [NSMutableArray array]; } return self; }
- (void)invalidateSortedChannels { _sortedChannels = nil; } - (void)invalidateSortedUsers { _sortedUsers = nil; }
- (void)setChannelName:(NSString *)n { if (![_channelName isEqualToString:n]) { _channelName = [n copy]; [_parent invalidateSortedChannels]; } }
- (void)setPosition:(NSInteger)p { if (_position != p) { _position = p; [_parent invalidateSortedChannels]; } }
- (NSArray *)channels { return MLSortedCache(_childStorage, &_sortedChannels, &_cachedFirstChild, &_cachedLastChild, ^NSComparisonResult(MLChannel *a, MLChannel *b) { return a.position != b.position ? (a.position < b.position ? NSOrderedAscending : NSOrderedDescending) : [a.channelName localizedCaseInsensitiveCompare:b.channelName]; }); }
- (NSArray *)users { return MLSortedCache(_userStorage, &_sortedUsers, &_cachedFirstUser, &_cachedLastUser, ^NSComparisonResult(MLUser *a, MLUser *b) { return [a.userName localizedCaseInsensitiveCompare:b.userName]; }); }
- (NSArray *)linkedChannels { return [_linkStorage copy]; } - (BOOL)isLinkedToChannel:(MLChannel *)c { return [_linkStorage containsObject:c]; }
@end
@implementation MLTextMessage { NSString *_html, *_plain; NSArray *_links, *_images; }
+ (instancetype)messageWithPlainText:(NSString *)text {
    MLTextMessage *m = [self new]; m->_plain = [text copy] ?: @"";
    const char *u = m->_plain.UTF8String ?: ""; std::string_view s(u, std::strlen(u)); std::string h; h.reserve(s.size());
    for (char c : s) { if (c == '&') h += "&amp;"; else if (c == '<') h += "&lt;"; else if (c == '>') h += "&gt;"; else if (c == '\n') h += "<br/>"; else h.push_back(c); }
    m->_html = MLString(h); m->_links = @[]; m->_images = @[]; return m;
}
+ (instancetype)messageWithHTML:(NSString *)html {
    MLTextMessage *m = [self new]; NSString *raw = [html copy] ?: @""; m->_html = raw;
    const char *u = raw.UTF8String ?: ""; std::string_view s(u, std::strlen(u));
    if (s.find_first_of("<&") == std::string_view::npos) { m->_links = @[]; m->_images = @[]; m->_plain = [raw stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]; return m; }
    NSMutableArray *links = [NSMutableArray array], *images = [NSMutableArray array]; std::string out; out.reserve(s.size());
    static constexpr std::pair<std::string_view, char> kEnt[] = {{"&lt;", '<'}, {"&gt;", '>'}, {"&quot;", '"'}, {"&apos;", '\''}, {"&nbsp;", ' '}, {"&amp;", '&'}};
    for (size_t i = 0, n = s.size(); i < n;) {
        if (s[i] == '<') {
            size_t gt = s.find('>', i + 1); if (gt == std::string_view::npos) { out.push_back('<'); ++i; continue; }
            std::string_view tag = s.substr(i + 1, gt - i - 1); size_t ne = 0; while (ne < tag.size() && MLWord((unsigned char)tag[ne])) ++ne;
            std::string_view name = tag.substr(0, ne); bool isImg = MLIEq(name, "img"), isA = !isImg && MLIEq(name, "a");
            if (isImg || isA) for (size_t p = ne; p + 4 < tag.size(); ++p) {
                if (p && MLWord((unsigned char)tag[p - 1])) continue;
                size_t al = (p + 4 <= tag.size() && MLIEq(tag.substr(p, 4), "href")) ? 4 : (p + 3 <= tag.size() && MLIEq(tag.substr(p, 3), "src")) ? 3 : 0;
                if (!al || (p + al < tag.size() && MLWord((unsigned char)tag[p + al]))) continue;
                size_t q = p + al; while (q < tag.size() && MLSpace((unsigned char)tag[q])) ++q;
                if (q >= tag.size() || tag[q++] != '=') continue;
                while (q < tag.size() && MLSpace((unsigned char)tag[q])) ++q;
                if (q >= tag.size() || (tag[q] != '"' && tag[q] != '\'')) continue;
                size_t vs = ++q; while (q < tag.size() && tag[q] != '"' && tag[q] != '\'') ++q;
                if (q < tag.size()) { [(isImg ? images : links) addObject:MLString(tag.substr(vs, q - vs))]; break; }
            }
            if (MLIEq(name, "style") || MLIEq(name, "head")) {
                size_t sc = gt + 1, ce = std::string_view::npos;
                while ((sc = s.find('<', sc)) != std::string_view::npos) {
                    if (sc + 2 + name.size() < n && s[sc + 1] == '/' && MLIEq(s.substr(sc + 2, name.size()), name)) {
                        size_t k = sc + 2 + name.size(); while (k < n && MLSpace((unsigned char)s[k])) ++k;
                        if (k < n && s[k] == '>') { ce = k + 1; break; }
                    } ++sc;
                }
                if (ce != std::string_view::npos) { i = ce; continue; }
            }
            if (MLIEq(name, "br")) { size_t k = ne; while (k < tag.size() && MLSpace((unsigned char)tag[k])) ++k; if (k < tag.size() && tag[k] == '/') ++k; if (k == tag.size()) out.push_back('\n'); }
            else if (tag.size() >= 2 && tag[0] == '/' && (tag[1] == 'p' || tag[1] == 'P')) { size_t k = 2; while (k < tag.size() && MLSpace((unsigned char)tag[k])) ++k; if (k == tag.size()) out.push_back('\n'); }
            i = gt + 1; continue;
        }
        if (s[i] == '&') { auto r = s.substr(i); bool hit = false; for (auto [k, ch] : kEnt) if (r.starts_with(k)) { out.push_back(ch); i += k.size(); hit = true; break; } if (hit) continue; }
        out.push_back(s[i++]);
    }
    size_t b = 0, e = out.size(); while (b < e && (out[b] == '\n' || out[b] == '\r')) ++b; while (e > b && (out[e - 1] == '\n' || out[e - 1] == '\r')) --e;
    m->_links = links; m->_images = images; m->_plain = [MLString({out.data() + b, e - b}) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]; return m;
}
- (NSString *)plainTextString { return _plain; } - (NSString *)HTMLString { return _html; } - (NSArray *)embeddedLinks { return _links; } - (NSArray *)embeddedImages { return _images; }
@end
@implementation MLVersion { NSString *_release, *_osName, *_osVersion; }
+ (instancetype)sharedVersion { static MLVersion *v; static dispatch_once_t o; dispatch_once(&o, ^{ v = [self new]; }); return v; }
- (void)setOverrideReleaseString:(NSString *)r { @synchronized(self) { _release = [r copy]; } } - (NSString *)releaseString { @synchronized(self) { return _release.length ? _release : @"Mumble iOS (libmumble)"; } }
- (void)setOverrideOSName:(NSString *)o { @synchronized(self) { _osName = [o copy]; } } - (NSString *)osName { @synchronized(self) { return _osName.length ? _osName : @"iOS"; } }
- (void)setOverrideOSVersion:(NSString *)v { @synchronized(self) { _osVersion = [v copy]; } }
- (NSString *)osVersion { @synchronized(self) { if (_osVersion.length) return _osVersion; auto v = NSProcessInfo.processInfo.operatingSystemVersion; return v.patchVersion > 0 ? [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion] : [NSString stringWithFormat:@"%ld.%ld", (long)v.majorVersion, (long)v.minorVersion]; } }
@end
@implementation MLServices
+ (NSString *)regionalServerList { return @"https://publist.mumble.info/v1/list"; } + (NSURL *)regionalServerListURL { return [NSURL URLWithString:self.regionalServerList]; }
@end
#define MLNotify(sel, ...) do { [self notify:^(id<MLServerModelDelegate> d) { if ([d respondsToSelector:@selector(sel)]) [d __VA_ARGS__]; }]; } while (0)
@implementation MLServerModel {
    MLConnection *_connection; NSHashTable *_delegates; NSMutableDictionary<NSNumber *, MLUser *> *_users; NSMutableDictionary<NSString *, MLUser *> *_usersByHash;
    NSMutableDictionary<NSNumber *, MLChannel *> *_channels; NSMutableDictionary<NSNumber *, NSTimer *> *_talkTimers; MLUser *_connectedUser;
}
- (instancetype)initWithConnection:(MLConnection *)c { if ((self = [super init])) { _connection = c; c.model = self; _delegates = [NSHashTable weakObjectsHashTable]; [self reset]; } return self; }
- (void)reset {
    _maximumImageMessageLength = 131072; _allowsHTMLMessages = YES;
    for (NSTimer *t in _talkTimers.allValues) [t invalidate]; for (MLChannel *c in _channels.allValues) [c.linkStorage removeAllObjects];
    _talkTimers = [NSMutableDictionary dictionary]; _users = [NSMutableDictionary dictionary]; _usersByHash = [NSMutableDictionary dictionary]; _channels = [NSMutableDictionary dictionary]; _connectedUser = nil;
    MLChannel *root = [MLChannel new]; root.channelName = @"Root"; root.channelId = 0; _channels[@0] = root;
}
- (void)dealloc { for (NSTimer *t in _talkTimers.allValues) [t invalidate]; for (MLChannel *c in _channels.allValues) [c.linkStorage removeAllObjects]; }
- (void)notify:(void (^)(id<MLServerModelDelegate>))b { for (id d in _delegates.allObjects) b(d); }
- (void)addDelegate:(id<MLServerModelDelegate>)d { if (d) [_delegates addObject:d]; } - (void)removeDelegate:(id<MLServerModelDelegate>)d { [_delegates removeObject:d]; }
- (NSString *)hostname { return _connection.hostname; } - (NSInteger)port { return _connection.port; } - (MLUser *)connectedUser { return _connectedUser; } - (MLChannel *)rootChannel { return _channels[@0]; }
- (MLUser *)userWithSession:(NSUInteger)s { return _users[@(s)]; } - (MLChannel *)channelWithId:(NSUInteger)cid { return _channels[@(cid)]; }
- (MLUser *)userWithHash:(NSString *)hash {
    if (!hash.length) return nil; MLUser *u = _usersByHash[hash];
    if (u && [u.userHash isEqualToString:hash] && _users[@(u.session)] == u) return u;
    for (MLUser *x in _users.allValues) if ([x.userHash isEqual:hash]) { _usersByHash[hash] = x; return x; } return nil;
}
- (MLChannel *)ensureChannel:(uint32_t)cid { MLChannel *c = _channels[@(cid)]; if (!c) { c = [MLChannel new]; c.channelId = cid; _channels[@(cid)] = c; } return c; }
- (void)receiveType:(uint16_t)type data:(NSData *)data {
    NSAssert(NSThread.isMainThread, @"Models are confined to the main thread"); using T = mumble::tcp::Message::Type;
    switch (static_cast<T>(type)) {
        case T::ServerConfig: { MumbleTCP::ServerConfig m; if (!m.ParseFromArray(data.bytes, (int)data.length)) return; if (m.has_allow_html()) _allowsHTMLMessages = m.allow_html(); if (m.has_image_message_length()) _maximumImageMessageLength = m.image_message_length(); break; }
        case T::ChannelState: {
            MumbleTCP::ChannelState m; if (!m.ParseFromArray(data.bytes, (int)data.length) || !m.has_channel_id()) return;
            BOOL added = !_channels[@(m.channel_id())]; MLChannel *ch = [self ensureChannel:m.channel_id()];
            if (m.has_name()) { ch.channelName = MLString(m.name()); MLNotify(serverModel:channelRenamed:, serverModel:self channelRenamed:ch); }
            if (m.has_parent() && ch.channelId != 0 && m.parent() != ch.channelId) {
                MLChannel *p = [self ensureChannel:m.parent()]; BOOL cycle = NO; for (MLChannel *a = p; a; a = a.parent) if (a == ch) { cycle = YES; break; }
                if (!cycle) { MLChannel *prev = ch.parent; [prev.childStorage removeObject:ch]; [prev invalidateSortedChannels]; ch.parent = p; if (![p.childStorage containsObject:ch]) [p.childStorage addObject:ch]; [p invalidateSortedChannels]; }
                MLNotify(serverModel:channelMoved:, serverModel:self channelMoved:ch);
            }
            if (m.has_temporary()) ch.temporary = m.temporary();
            if (m.has_position()) { ch.position = m.position(); MLNotify(serverModel:channelPositionChanged:, serverModel:self channelPositionChanged:ch); }
            if (m.has_description()) ch.channelDescription = MLString(m.description()); if (m.has_description_hash()) ch.channelDescriptionHash = MLProtoData(m.description_hash());
            if (m.has_description() || m.has_description_hash()) MLNotify(serverModel:channelDescriptionChanged:, serverModel:self channelDescriptionChanged:ch);
            auto linkAdd = [&](uint32_t id) { MLChannel *l = [self ensureChannel:id]; if (l != ch) { if (![ch.linkStorage containsObject:l]) [ch.linkStorage addObject:l]; if (![l.linkStorage containsObject:ch]) [l.linkStorage addObject:ch]; } };
            if (m.links_size()) { for (MLChannel *o in ch.linkStorage.copy) [o.linkStorage removeObject:ch]; [ch.linkStorage removeAllObjects]; for (uint32_t id : m.links()) linkAdd(id); }
            for (uint32_t id : m.links_add()) linkAdd(id);
            for (uint32_t id : m.links_remove()) if (MLChannel *l = _channels[@(id)]) { [ch.linkStorage removeObject:l]; [l.linkStorage removeObject:ch]; }
            if (m.links_size() || m.links_add_size() || m.links_remove_size()) MLNotify(serverModel:linksChangedForChannel:, serverModel:self linksChangedForChannel:ch);
            if (added) MLNotify(serverModel:channelAdded:, serverModel:self channelAdded:ch); break;
        }
        case T::ChannelRemove: {
            MumbleTCP::ChannelRemove m; if (!m.ParseFromArray(data.bytes, (int)data.length) || !m.has_channel_id() || !m.channel_id()) return;
            MLChannel *ch = _channels[@(m.channel_id())]; if (!ch) return;
            [ch.parent.childStorage removeObject:ch]; [ch.parent invalidateSortedChannels]; for (MLChannel *l in ch.linkStorage.copy) [l.linkStorage removeObject:ch]; [ch.linkStorage removeAllObjects];
            for (MLChannel *c in ch.childStorage.copy) { [ch.childStorage removeObject:c]; c.parent = self.rootChannel; if (![self.rootChannel.childStorage containsObject:c]) [self.rootChannel.childStorage addObject:c]; MLNotify(serverModel:channelMoved:, serverModel:self channelMoved:c); }
            [ch invalidateSortedChannels]; [self.rootChannel invalidateSortedChannels];
            for (MLUser *u in ch.userStorage.copy) { [ch.userStorage removeObject:u]; u.channel = self.rootChannel; if (![self.rootChannel.userStorage containsObject:u]) [self.rootChannel.userStorage addObject:u]; MLNotify(serverModel:userMoved:toChannel:fromChannel:byUser:, serverModel:self userMoved:u toChannel:self.rootChannel fromChannel:ch byUser:nil); }
            [ch invalidateSortedUsers]; [self.rootChannel invalidateSortedUsers]; [_channels removeObjectForKey:@(m.channel_id())]; MLNotify(serverModel:channelRemoved:, serverModel:self channelRemoved:ch); break;
        }
        case T::UserState: {
            MumbleTCP::UserState m; if (!m.ParseFromArray(data.bytes, (int)data.length) || !m.has_session()) return;
            MLUser *u = _users[@(m.session())]; BOOL added = !u;
            if (!u) { u = [MLUser new]; u.session = m.session(); u.audioModel = self; _users[@(m.session())] = u; [[MLAudio sharedAudio] setUserLocalMuted:NO session:u.session connection:_connection]; }
            MLUser *actor = m.has_actor() ? _users[@(m.actor())] : nil;
            if (m.has_name()) { u.userName = MLString(m.name()); MLNotify(serverModel:userRenamed:, serverModel:self userRenamed:u); }
            if (m.has_hash()) { if (u.userHash.length && _usersByHash[u.userHash] == u) [_usersByHash removeObjectForKey:u.userHash]; u.userHash = MLString(m.hash()); if (u.userHash.length) _usersByHash[u.userHash] = u; }
            if (m.has_user_id()) { u.userId = m.user_id(); MLNotify(serverModel:userAuthenticatedStateChanged:, serverModel:self userAuthenticatedStateChanged:u); }
            if (m.has_channel_id() || added) {
                MLChannel *old = u.channel, *ch = [self ensureChannel:m.has_channel_id() ? m.channel_id() : 0];
                [old.userStorage removeObject:u]; [old invalidateSortedUsers]; u.channel = ch; if (![ch.userStorage containsObject:u]) [ch.userStorage addObject:u]; [ch invalidateSortedUsers];
                if (old != ch) MLNotify(serverModel:userMoved:toChannel:fromChannel:byUser:, serverModel:self userMoved:u toChannel:ch fromChannel:old byUser:actor);
            }
            if (m.has_mute()) u.muted = m.mute(); if (m.has_deaf()) u.deafened = m.deaf(); if (m.has_suppress()) u.suppressed = m.suppress();
            if (m.has_mute() || m.has_deaf() || m.has_suppress()) MLNotify(serverModel:userMuteStateChanged:, serverModel:self userMuteStateChanged:u);
            if (m.has_self_mute()) u.selfMuted = m.self_mute(); if (m.has_self_deaf()) u.selfDeafened = m.self_deaf();
            if (m.has_self_mute() || m.has_self_deaf()) MLNotify(serverModel:userSelfMuteDeafenStateChanged:, serverModel:self userSelfMuteDeafenStateChanged:u);
            if (MLUserIsMuted(u)) [self setTalkState:MLTalkStatePassive forSession:u.session];
            if (m.has_priority_speaker()) { u.prioritySpeaker = m.priority_speaker(); MLNotify(serverModel:userPrioritySpeakerChanged:, serverModel:self userPrioritySpeakerChanged:u); }
            if (m.has_recording()) { u.recording = m.recording(); MLNotify(serverModel:userRecordingStateChanged:, serverModel:self userRecordingStateChanged:u); }
            if (m.has_comment()) u.comment = MLString(m.comment()); if (m.has_comment_hash()) u.commentHash = MLProtoData(m.comment_hash());
            if (m.has_comment() || m.has_comment_hash()) MLNotify(serverModel:userCommentChanged:, serverModel:self userCommentChanged:u);
            if (m.has_texture()) u.texture = MLProtoData(m.texture()); if (m.has_texture_hash()) u.textureHash = MLProtoData(m.texture_hash());
            if (m.has_texture() || m.has_texture_hash()) MLNotify(serverModel:userTextureChanged:, serverModel:self userTextureChanged:u);
            if (u == _connectedUser) [[MLAudio sharedAudio] setLocalMuted:u.isSelfMuted || u.isMuted || u.isSuppressed deafened:u.isSelfDeafened || u.isDeafened];
            if (added) MLNotify(serverModel:userJoined:, serverModel:self userJoined:u); break;
        }
        case T::UserRemove: {
            MumbleTCP::UserRemove m; if (!m.ParseFromArray(data.bytes, (int)data.length) || !m.has_session()) return;
            MLUser *u = _users[@(m.session())], *actor = _users[@(m.actor())]; if (!u) return;
            [[MLAudio sharedAudio] setUserLocalMuted:YES session:u.session connection:_connection]; [_talkTimers[@(m.session())] invalidate]; [_talkTimers removeObjectForKey:@(m.session())];
            if (m.has_actor()) { NSString *r = MLString(m.reason()); if (m.ban()) MLNotify(serverModel:userBanned:byUser:forReason:, serverModel:self userBanned:u byUser:actor forReason:r); else MLNotify(serverModel:userKicked:byUser:forReason:, serverModel:self userKicked:u byUser:actor forReason:r); }
            else MLNotify(serverModel:userDisconnected:, serverModel:self userDisconnected:u);
            if (u.userHash.length && _usersByHash[u.userHash] == u) [_usersByHash removeObjectForKey:u.userHash];
            [u.channel.userStorage removeObject:u]; [u.channel invalidateSortedUsers]; [_users removeObjectForKey:@(m.session())]; MLNotify(serverModel:userLeft:, serverModel:self userLeft:u); break;
        }
        case T::ServerSync: {
            MumbleTCP::ServerSync m; if (!m.ParseFromArray(data.bytes, (int)data.length) || !m.has_session()) return;
            _connectedUser = _users[@(m.session())]; if (!_connectedUser) return;
            [_connection restoreSessionForUser:_connectedUser]; MLTextMessage *w = [MLTextMessage messageWithHTML:MLString(m.welcome_text())];
            MLAudio *audio = [MLAudio sharedAudio]; [audio setMainConnectionForAudio:_connection];
            for (MLUser *u in _users.allValues) { [audio setUserLocalMuted:u.isLocalMuted session:u.session connection:_connection]; [audio setUserVolume:u.localVolume session:u.session connection:_connection]; }
            [audio setLocalMuted:_connectedUser.isSelfMuted || _connectedUser.isMuted || _connectedUser.isSuppressed deafened:_connectedUser.isSelfDeafened || _connectedUser.isDeafened];
            MLNotify(serverModel:joinedServerAsUser:, serverModel:self joinedServerAsUser:self->_connectedUser);
            if (!_connection.isRestoringSession) MLNotify(serverModel:joinedServerAsUser:withWelcomeMessage:, serverModel:self joinedServerAsUser:self->_connectedUser withWelcomeMessage:w);
            [_connection didRestoreSession]; break;
        }
        case T::TextMessage: { MumbleTCP::TextMessage m; if (!m.ParseFromArray(data.bytes, (int)data.length)) return; MLUser *sender = m.has_actor() ? _users[@(m.actor())] : nil; MLTextMessage *t = [MLTextMessage messageWithHTML:MLString(m.message())]; MLNotify(serverModel:textMessageReceived:fromUser:, serverModel:self textMessageReceived:t fromUser:sender); break; }
        case T::PermissionDenied: {
            MumbleTCP::PermissionDenied m; if (!m.ParseFromArray(data.bytes, (int)data.length)) return; using D = MumbleTCP::PermissionDenied;
            switch (m.type()) {
                case D::Permission: { MLUser *tu = m.has_session() ? _users[@(m.session())] : nil; MLChannel *tc = m.has_channel_id() ? _channels[@(m.channel_id())] : nil; MLNotify(serverModel:permissionDenied:forUser:inChannel:, serverModel:self permissionDenied:(MLPermission)m.permission() forUser:tu inChannel:tc); break; }
                case D::SuperUser: MLNotify(serverModelModifySuperUserError:, serverModelModifySuperUserError:self); break;
                case D::ChannelName: MLNotify(serverModelInvalidChannelNameError:, serverModelInvalidChannelNameError:self); break;
                case D::TextTooLong: MLNotify(serverModelTextMessageTooLongError:, serverModelTextMessageTooLongError:self); break;
                case D::TemporaryChannel: MLNotify(serverModelTemporaryChannelError:, serverModelTemporaryChannelError:self); break;
                case D::MissingCertificate: { MLUser *tu = m.has_session() ? _users[@(m.session())] : nil; MLNotify(serverModel:missingCertificateErrorForUser:, serverModel:self missingCertificateErrorForUser:tu); break; }
                case D::UserName: { NSString *n = (m.has_name() && !m.name().empty()) ? MLString(m.name()) : nil; MLNotify(serverModel:invalidUsernameErrorForName:, serverModel:self invalidUsernameErrorForName:n); break; }
                case D::ChannelFull: MLNotify(serverModelChannelFullError:, serverModelChannelFullError:self); break;
                default: { NSString *r = (m.has_reason() && !m.reason().empty()) ? MLString(m.reason()) : nil; MLNotify(serverModel:permissionDeniedForReason:, serverModel:self permissionDeniedForReason:r); break; }
            } break;
        }
        default: break;
    }
}
- (void)userLocalMuteChanged:(MLUser *)u { NSAssert(NSThread.isMainThread, @"User mute settings run on the main thread"); if (_users[@(u.session)] == u) [[MLAudio sharedAudio] setUserLocalMuted:u.isLocalMuted session:u.session connection:_connection]; }
- (void)userLocalVolumeChanged:(MLUser *)u { NSAssert(NSThread.isMainThread, @"User volume settings run on the main thread"); if (_users[@(u.session)] == u) [[MLAudio sharedAudio] setUserVolume:u.localVolume session:u.session connection:_connection]; }
- (void)applyTalkState:(MLTalkState)s toUser:(MLUser *)u { if (u.talkState != s) { u.talkState = s; MLNotify(serverModel:userTalkStateChanged:, serverModel:self userTalkStateChanged:u); } }
- (void)scheduleTalkStopForUser:(MLUser *)user after:(NSTimeInterval)delay {
    NSNumber *s = @(user.session); if (NSTimer *t = _talkTimers[s]) { t.fireDate = [NSDate dateWithTimeIntervalSinceNow:delay]; t.tolerance = delay * 0.2; return; }
    __weak MLServerModel *weakSelf = self;
    NSTimer *t = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *exp) { MLServerModel *m = weakSelf; if (!m || m->_talkTimers[s] != exp) return; [m->_talkTimers removeObjectForKey:s]; if ([m userWithSession:user.session] == user) [m applyTalkState:MLTalkStatePassive toUser:user]; }];
    t.tolerance = delay * 0.2; _talkTimers[s] = t; [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
}
- (void)setTalkState:(MLTalkState)state forSession:(NSUInteger)session {
    NSAssert(NSThread.isMainThread, @"Speaking indicators run on the main thread"); MLUser *u = _users[@(session)]; if (!u) return; BOOL muted = MLUserIsMuted(u);
    if (state == MLTalkStatePassive && !muted) { if (u.talkState != MLTalkStatePassive) [self scheduleTalkStopForUser:u after:.3]; return; }
    [_talkTimers[@(session)] invalidate]; [_talkTimers removeObjectForKey:@(session)]; [self applyTalkState:muted ? MLTalkStatePassive : state toUser:u];
}
- (void)receivedVoiceForSession:(NSUInteger)session talkState:(MLTalkState)state hasAudio:(BOOL)hasAudio terminator:(BOOL)terminator {
    NSAssert(NSThread.isMainThread, @"Speaking indicators run on the main thread"); MLUser *u = _users[@(session)]; if (!u || MLUserIsMuted(u)) return;
    if (hasAudio) [self applyTalkState:state toUser:u]; if (u.talkState != MLTalkStatePassive) [self scheduleTalkStopForUser:u after:terminator ? .3 : .8];
}
- (void)joinChannel:(MLChannel *)ch { if (!_connectedUser || !ch) return; MumbleTCP::UserState m; m.set_session((uint32_t)_connectedUser.session); m.set_channel_id((uint32_t)ch.channelId); [_connection sendProto:m]; }
- (void)createChannelWithName:(NSString *)n parent:(MLChannel *)p temporary:(BOOL)t { MumbleTCP::ChannelState m; m.set_name(MLUTF8(n)); m.set_parent((uint32_t)p.channelId); m.set_temporary(t); [_connection sendProto:m]; }
- (void)sendTextMessage:(MLTextMessage *)text toTreeChannels:(NSArray *)trees andChannels:(NSArray *)channels andUsers:(NSArray *)users {
    MumbleTCP::TextMessage m; m.set_message(MLUTF8(text.HTMLString));
    for (MLChannel *c in trees) m.add_tree_id((uint32_t)c.channelId); for (MLChannel *c in channels) m.add_channel_id((uint32_t)c.channelId);
    for (MLUser *u in users) m.add_session((uint32_t)u.session); [_connection sendProto:m];
}
- (void)sendTextMessage:(MLTextMessage *)m toTree:(MLChannel *)c { [self sendTextMessage:m toTreeChannels:@[c] andChannels:@[] andUsers:@[]]; }
- (void)sendTextMessage:(MLTextMessage *)m toChannel:(MLChannel *)c { [self sendTextMessage:m toTreeChannels:@[] andChannels:@[c] andUsers:@[]]; }
- (void)sendTextMessage:(MLTextMessage *)m toUser:(MLUser *)u { [self sendTextMessage:m toTreeChannels:@[] andChannels:@[] andUsers:@[u]]; }
- (void)setAccessTokens:(NSArray *)tokens { [_connection updateAccessTokens:tokens]; } - (NSArray *)serverCertificates { return _connection.peerCertificates; }
- (void)setSelfMuted:(BOOL)muted andSelfDeafened:(BOOL)deafened { [_connection rememberSelfMuted:muted deafened:deafened]; MumbleTCP::UserState m; m.set_self_mute(muted || deafened); m.set_self_deaf(deafened); [_connection sendProto:m]; }
- (void)registerConnectedUser { if (!_connectedUser) return; MumbleTCP::UserState m; m.set_session((uint32_t)_connectedUser.session); m.set_user_id(0); [_connection sendProto:m]; }
- (void)requestMetadataForUser:(MLUser *)u { if (!u) return; MumbleTCP::RequestBlob r; if (u.commentHash.length && !u.comment.length) r.add_session_comment((uint32_t)u.session); if (u.textureHash.length && !u.texture.length) r.add_session_texture((uint32_t)u.session); if (r.session_comment_size() || r.session_texture_size()) [_connection sendProto:r]; }
@end
