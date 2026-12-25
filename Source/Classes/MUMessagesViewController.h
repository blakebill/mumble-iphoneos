// Use of this source code is governed by the BSD-style license in LICENSE.
@interface MUMessagesViewController : UIViewController
- (id)initWithServerModel:(MLServerModel *)model;
- (void)clearAllMessages;
- (void)resetRecipientAfterReconnect;
- (void)setConnectionReconnecting:(BOOL)reconnecting;
- (void)startDirectMessageWithUser:(MLUser *)user;
- (BOOL)isComposerFirstResponder;
@end
