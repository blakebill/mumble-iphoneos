#import "MUInterface.h"
// Copyright 2009-2011 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#import "MUAudioQualityPreferencesViewController.h"
#import "MUApplicationDelegate.h"
#import "MUAudioQuality.h"
#include <math.h>

@implementation MUAudioQualityPreferencesViewController {
    NSTimer *_timer;
    NSArray<NSArray<NSString *> *> *_encoderRows;
}

- (id) init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void) viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    MUConfigureTable(self.tableView);
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.title = NSLocalizedString(@"Audio Quality", nil);
    self.tableView.backgroundView = nil;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    self.tableView.scrollEnabled = YES;
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        [weakSelf refreshEncoder];
    }];
    [self refreshEncoder];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_timer invalidate];
    _timer = nil;
}

- (NSInteger)encoderSection {
    return [MUSelectedQualityKind() isEqualToString:@"custom"] ? 2 : 1;
}

- (void)refreshEncoder {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *info = [MLAudio.sharedAudio copyAudioEncoderDebugInfo];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_timer) [self showEncoderInfo:info];
        });
    });
}

- (void)showEncoderInfo:(NSDictionary *)info {
    int bitrate = [info[@"bitrate"] intValue];
    unsigned limit = [info[@"serverLimit"] unsignedIntValue];
    NSMutableArray *rows = [NSMutableArray array];
    if ([info[@"connected"] boolValue] && bitrate > 0) {
        NSString *format = NSLocalizedString(@"%.1f kbit/s", nil);
        NSString *target = [info[@"serverLimited"] boolValue] ? NSLocalizedString(@"Limited by server", nil) : NSLocalizedString(@"Encoder target", nil);
        [rows addObject:@[target, [NSString stringWithFormat:format, bitrate / 1000.0]]];
        if (limit) [rows addObject:@[NSLocalizedString(@"Server limit", nil), [NSString stringWithFormat:format, limit / 1000.0]]];
        [rows addObject:@[@"VBR", [info[@"vbr"] boolValue] ? NSLocalizedString(@"On", nil) : NSLocalizedString(@"Off", nil)]];
    }
    if ([_encoderRows isEqualToArray:rows]) return;
    BOOL initial = _encoderRows == nil;
    BOOL visible = _encoderRows.count > 0;
    _encoderRows = rows;
    if (initial) {
        [self.tableView reloadData];
        return;
    }
    NSIndexSet *section = [NSIndexSet indexSetWithIndex:self.encoderSection];
    if (!visible && rows.count) [self.tableView insertSections:section withRowAnimation:UITableViewRowAnimationNone];
    else if (visible && !rows.count) [self.tableView deleteSections:section withRowAnimation:UITableViewRowAnimationNone];
    else if (visible) [self.tableView reloadSections:section withRowAnimation:UITableViewRowAnimationNone];
}

- (NSString *)summaryForKind:(NSString *)kind {
    MUAudioQuality quality = MUQualityForKind(kind);
    return [NSString stringWithFormat:NSLocalizedString(@"%d kbit/s · %d ms", nil), quality.bitrate / 1000, quality.frames * 10];
}

- (NSInteger) numberOfSectionsInTableView:(UITableView *)tableView {
    return self.encoderSection + (_encoderRows.count > 0);
}

- (NSInteger) tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == self.encoderSection) return _encoderRows.count;
    return section == 0 ? MUQualityKinds().count : 2;
}

- (UITableViewCell *) tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == self.encoderSection) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        MUConfigureStandardCell(cell);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = _encoderRows[indexPath.row][0];
        cell.detailTextLabel.text = _encoderRows[indexPath.row][1];
        return cell;
    }
    if (indexPath.section == 1) {
        MUAudioQuality quality = MUQualityForKind(@"custom");
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        MUConfigureStandardCell(cell);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UILabel *label = [[UILabel alloc] init];
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        label.adjustsFontForContentSizeCategory = YES;
        label.numberOfLines = 0;
        UIControl *control;
        if (indexPath.row == 0) {
            NSArray *rates = MUCustomBitrates(quality.frames);
            label.text = [NSString stringWithFormat:NSLocalizedString(@"Target bitrate: %d kbit/s", nil), quality.bitrate / 1000];
            label.tag = 141;
            UISlider *slider = [[UISlider alloc] init];
            slider.maximumValue = rates.count - 1;
            if (@available(iOS 26.0, *)) {
                slider.trackConfiguration = [UISliderTrackConfiguration configurationWithNumberOfTicks:rates.count];
            }
            slider.value = [rates indexOfObject:@(quality.bitrate / 1000)];
            slider.accessibilityLabel = NSLocalizedString(@"Target bitrate", nil);
            slider.accessibilityValue = label.text;
            [slider addTarget:self action:@selector(bitrateChanged:) forControlEvents:UIControlEventValueChanged];
            control = slider;
        } else {
            label.text = NSLocalizedString(@"Audio per packet", nil);
            NSMutableArray *titles = [NSMutableArray array];
            for (NSNumber *duration in @[@10, @20, @40, @60])
                [titles addObject:[NSString stringWithFormat:NSLocalizedString(@"%d ms", nil), duration.intValue]];
            UISegmentedControl *segments = [[UISegmentedControl alloc] initWithItems:titles];
            [segments setTitleTextAttributes:@{NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]} forState:UIControlStateNormal];
            segments.selectedSegmentIndex = [@[@1, @2, @4, @6] indexOfObject:@(quality.frames)];
            segments.accessibilityLabel = label.text;
            [segments addTarget:self action:@selector(durationChanged:) forControlEvents:UIControlEventValueChanged];
            control = segments;
        }
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label, control]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:stack];
        UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:margins.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor]
        ]];
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"MUAudioQualityPreferencesCell"];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"MUAudioQualityPreferencesCell"];
        MUConfigureStandardCell(cell);
    }
    NSString *kind = MUQualityKinds()[indexPath.row];
    cell.textLabel.text = MUQualityTitle(kind);
    cell.detailTextLabel.text = [self summaryForKind:kind];
    cell.detailTextLabel.numberOfLines = 0;
    cell.accessoryType = [kind isEqualToString:MUSelectedQualityKind()] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (NSString *) tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == self.encoderSection) return NSLocalizedString(@"Encoder", nil);
    return section == 0 ? NSLocalizedString(@"Quality Presets", nil) : NSLocalizedString(@"Custom", nil);
}

- (void)applyCustomBitrate:(int)bitrate {
    [NSUserDefaults.standardUserDefaults setInteger:bitrate forKey:@"AudioQualityCustomBitrate"];
    NSIndexPath *path = [NSIndexPath indexPathForRow:[MUQualityKinds() indexOfObject:@"custom"] inSection:0];
    [self.tableView cellForRowAtIndexPath:path].detailTextLabel.text = [self summaryForKind:@"custom"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
}

- (void)bitrateChanged:(UISlider *)slider {
    MUAudioQuality quality = MUQualityForKind(@"custom");
    NSArray<NSNumber *> *rates = MUCustomBitrates(quality.frames);
    NSInteger index = lroundf(slider.value);
    slider.value = index;
    int bitrate = rates[index].intValue * 1000;
    if (quality.bitrate == bitrate) return;
    [self applyCustomBitrate:bitrate];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]];
    UILabel *label = [cell.contentView viewWithTag:141];
    label.text = [NSString stringWithFormat:NSLocalizedString(@"Target bitrate: %d kbit/s", nil), bitrate / 1000];
    slider.accessibilityValue = label.text;
}

- (void)durationChanged:(UISegmentedControl *)segments {
    NSArray *durations = @[@1, @2, @4, @6];
    [NSUserDefaults.standardUserDefaults setInteger:[durations[segments.selectedSegmentIndex] intValue] forKey:@"AudioQualityCustomAudioPerPacket"];
    [self applyCustomBitrate:MUQualityForKind(@"custom").bitrate];
    [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:0 inSection:1]] withRowAnimation:UITableViewRowAnimationNone];
}

- (void) tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 0) return;
    NSString *kind = MUQualityKinds()[indexPath.row];
    NSString *previous = MUSelectedQualityKind();
    if ([previous isEqualToString:kind]) return;
    [NSUserDefaults.standardUserDefaults setObject:kind forKey:@"AudioQualityKind"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
    NSIndexPath *oldPath = [NSIndexPath indexPathForRow:[MUQualityKinds() indexOfObject:previous] inSection:0];
    [tableView cellForRowAtIndexPath:oldPath].accessoryType = UITableViewCellAccessoryNone;
    [tableView cellForRowAtIndexPath:indexPath].accessoryType = UITableViewCellAccessoryCheckmark;
    NSIndexSet *section = [NSIndexSet indexSetWithIndex:1];
    if ([kind isEqualToString:@"custom"]) [tableView insertSections:section withRowAnimation:UITableViewRowAnimationAutomatic];
    else if ([previous isEqualToString:@"custom"]) [tableView deleteSections:section withRowAnimation:UITableViewRowAnimationAutomatic];
}

@end
