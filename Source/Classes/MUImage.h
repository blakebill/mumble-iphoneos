// Use of this source code is governed by the BSD-style license in LICENSE.
@interface MUImage : NSObject
+ (UIImage *) tableViewCellImageFromImage:(UIImage *)srcImage;
+ (UIImage *) symbolNamed:(NSString *)name pointSize:(CGFloat)pointSize;
+ (UIImage *)channelSymbolForCurrentChannel:(BOOL)current;
+ (UIImage *) userTalkSymbolForState:(NSInteger)talkState;
+ (UIColor *) userTalkColorForState:(NSInteger)talkState;
+ (UIImage *) imageFromMumbleTextureData:(NSData *)data;
@end
