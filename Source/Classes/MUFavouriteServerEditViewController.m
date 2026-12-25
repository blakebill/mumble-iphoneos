#import "MUInterface.h"
#import "MUFavouriteServerEditViewController.h"
#import "MUDatabase.h"
#import "MUFavouriteServer.h"

@interface MUFavouriteServerEditViewController () {
    BOOL _editMode, _quickConnect; MUFavouriteServer *_favourite;
    UITableViewCell *_descriptionCell, *_addressCell, *_portCell, *_usernameCell, *_passwordCell, *_activeCell;
    UITextField *_descriptionField, *_addressField, *_portField, *_usernameField, *_passwordField;
}
@property(nonatomic, weak) id target;
@property(nonatomic, assign) SEL doneAction;
@end

@implementation MUFavouriteServerEditViewController
+ (void)configureTableViewConstraintWithCell:(UITableViewCell *)cell title:(NSString *)title andTextField:(UITextField *)field { MUConfigureFormCell(cell, title, field); }
- (id)initInEditMode:(BOOL)editMode withContentOfFavouriteServer:(MUFavouriteServer *)favServ {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _editMode = editMode; _favourite = favServ ? [favServ copy] : [MUFavouriteServer new];
        SEL b = @selector(textFieldBeganEditing:), e = @selector(textFieldEndedEditing:), c = @selector(textFieldDidChange:), x = @selector(textFieldDidEndOnExit:);
        _descriptionCell = MUMakeFormFieldCell(@"MUFavouriteServerDescription", UITableViewCellStyleDefault, NSLocalizedString(@"Description", nil), NSLocalizedString(@"Mumble Server", nil), _favourite.displayName, UIReturnKeyNext, &_descriptionField, self, b, e, c, x);
        _descriptionField.autocapitalizationType = UITextAutocapitalizationTypeWords;
        _addressCell = MUMakeFormFieldCell(@"MUFavouriteServerAddress", UITableViewCellStyleDefault, NSLocalizedString(@"Address", nil), NSLocalizedString(@"Hostname or IP address", nil), _favourite.hostName, UIReturnKeyNext, &_addressField, self, b, e, c, x);
        _addressField.keyboardType = UIKeyboardTypeURL;
        _portCell = MUMakeFormFieldCell(@"MUFavouriteServerPort", UITableViewCellStyleDefault, NSLocalizedString(@"Port", nil), @(64738).stringValue, _favourite.port ? [NSString stringWithFormat:@"%lu", (unsigned long)_favourite.port] : @"", UIReturnKeyNext, &_portField, self, b, e, c, x);
        _portField.adjustsFontSizeToFitWidth = YES; _portField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        _usernameCell = MUMakeFormFieldCell(@"MUFavouriteServerUsername", UITableViewCellStyleDefault, NSLocalizedString(@"Username", nil), [NSUserDefaults.standardUserDefaults objectForKey:@"DefaultUserName"], _favourite.userName, UIReturnKeyNext, &_usernameField, self, b, e, c, x);
        _passwordCell = MUMakeFormFieldCell(@"MUFavouriteServerPassword", UITableViewCellStyleDefault, NSLocalizedString(@"Password", nil), NSLocalizedString(@"Optional", nil), _favourite.password, UIReturnKeyDefault, &_passwordField, self, b, e, c, x);
        _passwordField.secureTextEntry = YES;
        for (UITextField *f in @[_addressField, _portField, _usernameField, _passwordField]) { f.autocapitalizationType = UITextAutocapitalizationTypeNone; f.autocorrectionType = UITextAutocorrectionTypeNo; }
    }
    return self;
}
- (id)init { return [self initInEditMode:NO withContentOfFavouriteServer:nil]; }
- (instancetype)initForQuickConnect { if ((self = [self initInEditMode:NO withContentOfFavouriteServer:nil])) _quickConnect = YES; return self; }
- (BOOL)hasValidServerInput {
    NSString *h = [_addressField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], *p = [_portField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    static NSCharacterSet *nd; static dispatch_once_t o; dispatch_once(&o, ^{ nd = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]; });
    return h.length > 0 && (!p.length || ([p rangeOfCharacterFromSet:nd].location == NSNotFound && p.length <= 5 && p.integerValue > 0 && p.integerValue <= 65535));
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    MUConfigureDetailTable(self, _quickConnect ? NSLocalizedString(@"Quick Connect", nil) : _editMode ? NSLocalizedString(@"Edit Favourite", nil) : NSLocalizedString(@"New Favourite", nil));
    self.tableView.estimatedRowHeight = 44;
    UIBarButtonItem *cancel = [[UIBarButtonItem alloc] initWithTitle:NSLocalizedString(@"Cancel", nil) style:UIBarButtonItemStylePlain target:self action:@selector(cancelClicked:)];
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithTitle:NSLocalizedString(@"Done", nil) style:UIBarButtonItemStyleDone target:self action:@selector(doneClicked:)];
    if (_quickConnect) { cancel.image = [UIImage systemImageNamed:@"xmark"]; done.title = NSLocalizedString(@"Connect", nil); done.image = [UIImage systemImageNamed:@"arrow.right"]; }
    done.enabled = [self hasValidServerInput]; self.navigationItem.leftBarButtonItem = cancel; self.navigationItem.rightBarButtonItem = done;
}
- (NSArray<UITableViewCell *> *)formCells { return _quickConnect ? @[_addressCell, _portCell, _usernameCell, _passwordCell] : @[_descriptionCell, _addressCell, _portCell, _usernameCell, _passwordCell]; }
- (NSArray<UITextField *> *)formFields { return _quickConnect ? @[_addressField, _portField, _usernameField, _passwordField] : @[_descriptionField, _addressField, _portField, _usernameField, _passwordField]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 ? self.formCells.count : 0; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip { return self.formCells[ip.row]; }
- (void)cancelClicked:(id)sender { [self.navigationController dismissViewControllerAnimated:YES completion:nil]; }
- (void)doneClicked:(id)sender {
    if (![self hasValidServerInput]) return;
    NSString *pt = [_portField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], *u = [_usernameField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _favourite.hostName = MUTrimmedHost(_addressField.text, NO); _favourite.port = pt.length ? (NSUInteger)pt.integerValue : 64738; _favourite.password = _passwordField.text;
    if (_quickConnect) _favourite.userName = u.length ? u : [NSUserDefaults.standardUserDefaults stringForKey:@"DefaultUserName"];
    else { NSString *d = [_descriptionField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; _favourite.displayName = d.length ? d : NSLocalizedString(@"Mumble Server", nil); _favourite.userName = u; }
    [self.view endEditing:YES]; self.navigationItem.rightBarButtonItem.enabled = NO;
    if (self.navigationController.presentingViewController) [self.navigationController dismissViewControllerAnimated:YES completion:^{ [self notifyDone]; }]; else [self notifyDone];
}
- (void)notifyDone { id t = self.target; SEL a = self.doneAction; if (a && [t respondsToSelector:a]) ((void (*)(id, SEL, id))[t methodForSelector:a])(t, a, self); }
- (MUFavouriteServer *)copyFavouriteFromContent { return [_favourite copy]; }
- (void)textFieldBeganEditing:(UITextField *)s { NSUInteger i = [self.formFields indexOfObject:s]; if (i != NSNotFound) _activeCell = self.formCells[i]; }
- (void)textFieldEndedEditing:(UITextField *)s {}
- (void)textFieldDidChange:(UITextField *)s {
    if (s == _descriptionField) _favourite.displayName = s.text; else if (s == _addressField) _favourite.hostName = s.text; else if (s == _portField) _favourite.port = s.text.integerValue; else if (s == _usernameField) _favourite.userName = s.text; else if (s == _passwordField) _favourite.password = s.text;
    self.navigationItem.rightBarButtonItem.enabled = [self hasValidServerInput];
}
- (void)textFieldDidEndOnExit:(UITextField *)s {
    NSArray<UITextField *> *fields = self.formFields; NSUInteger i = [fields indexOfObject:s];
    if (i != NSNotFound && i + 1 < fields.count) { [fields[i + 1] becomeFirstResponder]; _activeCell = self.formCells[i + 1]; } else { [s resignFirstResponder]; _activeCell = nil; }
    NSIndexPath *p = _activeCell ? [self.tableView indexPathForCell:_activeCell] : nil; if (p) [self.tableView scrollToRowAtIndexPath:p atScrollPosition:UITableViewScrollPositionBottom animated:YES];
}
@end
