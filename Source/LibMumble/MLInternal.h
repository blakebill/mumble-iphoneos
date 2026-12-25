#pragma once
#import "MLClient.h"
#include <mumble/Types.hpp>
#include <mumble/Pack.hpp>
#include <mumble/Message.hpp>
#include "MumbleTCP.pb.h"
#include <google/protobuf/message.h>
#include <string_view>

typedef struct evp_pkey_st EVP_PKEY;
EVP_PKEY *MLCreatePrivateKeyFromData(NSData *data);

inline NSString *MLString(std::string_view v) { return [[NSString alloc] initWithBytes:v.data() length:v.size() encoding:NSUTF8StringEncoding] ?: @""; }
inline std::string MLUTF8(NSString *v) { return v ? std::string(v.UTF8String ?: "") : std::string(); }
inline NSData *MLData(mumble::BufViewConst b) { return [NSData dataWithBytes:b.data() length:b.size()]; }
inline NSData *MLProtoData(const std::string &s) { return [NSData dataWithBytes:s.data() length:s.size()]; }
inline mumble::BufViewConst MLBytes(NSData *d) { return {reinterpret_cast<const std::byte *>(d.bytes), d.length}; }
inline NSString *MLNormalizeHostString(NSString *host) {
    NSString *t = [host stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return (t.length >= 2 && [t hasPrefix:@"["] && [t hasSuffix:@"]"]) ? [t substringWithRange:NSMakeRange(1, t.length - 2)] : t;
}

@interface MLConnection (Internal)
- (void)sendProto:(const google::protobuf::Message &)message;
- (void)restoreSessionForUser:(MLUser *)user;
- (void)didRestoreSession;
- (void)updateAccessTokens:(NSArray *)tokens;
- (void)rememberSelfMuted:(BOOL)muted deafened:(BOOL)deafened;
- (void)sendOpus:(NSData *)data sequence:(uint64_t)sequence terminator:(BOOL)terminator;
@end
@interface MLServerModel (Internal)
- (void)receiveType:(uint16_t)type data:(NSData *)data;
- (void)reset;
- (void)setTalkState:(MLTalkState)state forSession:(NSUInteger)session;
- (void)receivedVoiceForSession:(NSUInteger)session talkState:(MLTalkState)state hasAudio:(BOOL)hasAudio terminator:(BOOL)terminator;
- (void)userLocalMuteChanged:(MLUser *)user;
- (void)userLocalVolumeChanged:(MLUser *)user;
@end
@interface MLAudio (Internal)
- (void)receiveOpus:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence terminator:(BOOL)terminator;
- (void)receiveOpus:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence terminator:(BOOL)terminator fromConnection:(MLConnection *)connection;
- (void)setUserLocalMuted:(BOOL)muted session:(NSUInteger)session connection:(MLConnection *)connection;
- (void)setUserVolume:(float)volume session:(NSUInteger)session connection:(MLConnection *)connection;
- (void)setUserPositionX:(float)x y:(float)y z:(float)z active:(BOOL)active session:(NSUInteger)session connection:(MLConnection *)connection;
- (void)setLocalMuted:(BOOL)muted deafened:(BOOL)deafened;
- (void)setBandwidthLimit:(uint32_t)bandwidth;
- (void)setNetworkPacketLossPercent:(int)percent;
@end
@interface MLUser ()
@property(nonatomic,weak) MLServerModel *audioModel;
@end
@interface MLChannel ()
@property(nonatomic,strong) NSMutableArray<MLChannel *> *childStorage, *linkStorage;
@property(nonatomic,strong) NSMutableArray<MLUser *> *userStorage;
@end
