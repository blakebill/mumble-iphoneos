#import "MUInterface.h"
#import "MUAccessTokenViewController.h"
#import "MUDatabase.h"

@implementation MUAccessTokenViewController {
    MLServerModel *_model; NSMutableArray *_tokens; NSString *_tokenValue;
    NSInteger _editingRow; UITableViewCell *_editingCell; UITextField *_editingField;
}
- (id)initWithServerModel:(MLServerModel *)model {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _model = model; _editingRow = -1;
        _tokens = [[MUDatabase accessTokensForServerWithHostname:model.hostname port:model.port] mutableCopy] ?: [NSMutableArray array];
    }
    return self;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Access Tokens", nil));
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(addButtonClicked:)];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(doneButtonClicked:)];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated]; [self finishEditingToken]; [_model setAccessTokens:_tokens];
    [MUDatabase storeAccessTokens:_tokens forServerWithHostname:_model.hostname port:_model.port];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _tokens.count; }
- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip { return _editingRow == -1; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.row == _editingRow) return _editingCell;
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"AccessTokenCell", UITableViewCellStyleDefault); NSString *tok = _tokens[ip.row];
    cell.textLabel.textColor = tok.length ? UIColor.labelColor : UIColor.secondaryLabelColor;
    cell.textLabel.text = tok.length ? tok : NSLocalizedString(@"(Empty)", nil); cell.selectionStyle = UITableViewCellSelectionStyleNone; return cell;
}
- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip {
    if (style == UITableViewCellEditingStyleDelete) { [_tokens removeObjectAtIndex:ip.row]; [tv deleteRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationFade]; }
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip { if (_editingRow == -1) { [self editItemAtIndex:ip.row]; [tv reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone]; } }
- (void)editItemAtIndex:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)_tokens.count) return;
    _editingRow = row; _tokenValue = [_tokens[row] copy];
    _editingCell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"AccessTokenEditingCell"]; MUConfigureStandardCell(_editingCell);
    UITextField *f = [UITextField new]; f.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody]; f.adjustsFontForContentSizeCategory = YES;
    f.accessibilityLabel = NSLocalizedString(@"Access Token", nil); f.autocapitalizationType = UITextAutocapitalizationTypeNone; f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.text = _tokenValue; f.returnKeyType = UIReturnKeyDone;
    [f addTarget:self action:@selector(textFieldEndedEditing:) forControlEvents:UIControlEventEditingDidEnd];
    [f addTarget:self action:@selector(textFieldDidChange:) forControlEvents:UIControlEventEditingChanged];
    [f addTarget:self action:@selector(textFieldDidEndOnExit:) forControlEvents:UIControlEventEditingDidEndOnExit];
    _editingField = f; [_editingCell.contentView addSubview:f]; MUPinEdges(f, _editingCell.contentView.layoutMarginsGuide, UIEdgeInsetsZero);
    NSLayoutConstraint *h = [_editingCell.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52]; h.priority = UILayoutPriorityRequired - 1; h.active = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ if (self->_editingField == f && f.window) [f becomeFirstResponder]; });
}
- (void)addButtonClicked:(id)sender {
    if (_editingRow != -1) return;
    [self.tableView numberOfRowsInSection:0]; NSInteger row = _tokens.count; [_tokens addObject:@""];
    [self editItemAtIndex:row]; [self.tableView insertRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row inSection:0]] withRowAnimation:UITableViewRowAnimationBottom];
}
- (void)doneButtonClicked:(id)sender { [self finishEditingToken]; [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)textFieldEndedEditing:(UITextField *)s { if (s == _editingField) [self finishEditingToken]; }
- (void)textFieldDidChange:(UITextField *)s { if (s == _editingField) _tokenValue = [s.text copy]; }
- (void)textFieldDidEndOnExit:(UITextField *)s { if (s == _editingField) [self finishEditingToken]; }
- (void)finishEditingToken {
    if (_editingRow < 0) return;
    NSInteger row = _editingRow; UITextField *f = _editingField;
    if (row < (NSInteger)_tokens.count) _tokens[row] = f.text ?: _tokenValue ?: @"";
    _editingRow = -1; _editingField = nil; _tokenValue = nil; [f resignFirstResponder]; _editingCell = nil;
    if (row < [self.tableView numberOfRowsInSection:0]) [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row inSection:0]] withRowAnimation:UITableViewRowAnimationNone];
}
@end
