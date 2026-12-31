// 自救神器 settings pane (PreferenceLoader bundle).
// Plain grouped table, system look, light/dark automatic. Writes the
// shared plist and posts the Darwin notification SpringBoard listens
// to, so changes apply immediately without a respring.
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import "ZJConfig.h"

@interface PSViewController : UIViewController
@end

@interface ZiJiuShenQiPrefsController : PSViewController
    <UITableViewDataSource, UITableViewDelegate>
@end

@implementation ZiJiuShenQiPrefsController {
    UITableView *_table;
    NSMutableDictionary *_prefs;
}

- (id)valueForKey:(NSString *)key default:(id)def {
    id v = _prefs[key];
    return v ?: def;
}

- (void)setValue:(id)value forKey:(NSString *)key {
    _prefs[key] = value;
    [_prefs writeToFile:kZJPrefsPath atomically:YES];
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)kZJChangedNotification, NULL, NULL, YES);
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"自救神器";
    _prefs = [ZJLoadPrefs() mutableCopy];
    _table = [[UITableView alloc] initWithFrame:self.view.bounds
                                          style:UITableViewStyleInsetGrouped];
    _table.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _table.dataSource = self;
    _table.delegate = self;
    [self.view addSubview:_table];
}

// Sections: 0 开关, 1 触发方式, 2 同时按住组合, 3 秒数, 4 连按
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return 5; }

- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s {
    return s == 2 ? 3 : s == 4 ? 2 : 1;
}

- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s {
    return @[@"插件", @"触发方式", @"同时按住的按键（可多选）",
             @"秒数（按住时长 / 连按时间窗）", @"连按"][s];
}

- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {
    if (s == 1) return @"同时按住：选中的键全部按下并保持到秒数触发；连按次数：选一个键，在秒数时间窗内按满次数触发。触发后进入安全模式。";
    return nil;
}

- (UITableViewCell *)switchCell:(NSString *)title key:(NSString *)key
                        default:(BOOL)def {
    UITableViewCell *cell =
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                               reuseIdentifier:nil];
    cell.textLabel.text = title;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = [[self valueForKey:key default:@(def)] boolValue];
    sw.accessibilityIdentifier = key;
    [sw addTarget:self action:@selector(switchChanged:)
        forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;
    return cell;
}

- (void)switchChanged:(UISwitch *)sw {
    NSString *key = sw.accessibilityIdentifier;
    // Hold combination must keep at least one key selected.
    if (!sw.on && ([key isEqualToString:kZJHoldLockKey] ||
                   [key isEqualToString:kZJHoldUpKey] ||
                   [key isEqualToString:kZJHoldDownKey])) {
        BOOL lock = [[self valueForKey:kZJHoldLockKey default:@NO] boolValue];
        BOOL up = [[self valueForKey:kZJHoldUpKey default:@YES] boolValue];
        BOOL down = [[self valueForKey:kZJHoldDownKey default:@YES] boolValue];
        if ([key isEqualToString:kZJHoldLockKey]) lock = NO;
        if ([key isEqualToString:kZJHoldUpKey]) up = NO;
        if ([key isEqualToString:kZJHoldDownKey]) down = NO;
        if (!lock && !up && !down) { sw.on = YES; return; }
    }
    [self setValue:@(sw.on) forKey:key];
}

- (UITableViewCell *)segmentCell:(NSArray *)items key:(NSString *)key
                         default:(NSInteger)def {
    UITableViewCell *cell =
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                               reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UISegmentedControl *seg =
        [[UISegmentedControl alloc] initWithItems:items];
    seg.selectedSegmentIndex =
        [[self valueForKey:key default:@(def)] integerValue];
    seg.accessibilityIdentifier = key;
    [seg addTarget:self action:@selector(segmentChanged:)
        forControlEvents:UIControlEventValueChanged];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:seg];
    [NSLayoutConstraint activateConstraints:@[
        [seg.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [seg.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [seg.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
    ]];
    return cell;
}

- (void)segmentChanged:(UISegmentedControl *)seg {
    [self setValue:@(seg.selectedSegmentIndex)
            forKey:seg.accessibilityIdentifier];
    [_table reloadData];
}

- (UITableViewCell *)sliderCell:(NSString *)key min:(double)min max:(double)max
                           step:(double)step default:(double)def
                         format:(NSString *)format {
    UITableViewCell *cell =
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                               reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    double value = [[self valueForKey:key default:@(def)] doubleValue];
    UILabel *label = [[UILabel alloc] init];
    label.text = [NSString stringWithFormat:format, value];
    label.font = [UIFont monospacedDigitSystemFontOfSize:15
                                                  weight:UIFontWeightRegular];
    label.accessibilityIdentifier = [key stringByAppendingString:@"Label"];
    UISlider *slider = [[UISlider alloc] init];
    slider.minimumValue = min;
    slider.maximumValue = max;
    slider.value = value;
    slider.accessibilityIdentifier = key;
    slider.accessibilityValue = format; // carries format + step via hint below
    slider.accessibilityHint = [NSString stringWithFormat:@"%f", step];
    [slider addTarget:self action:@selector(sliderChanged:)
        forControlEvents:UIControlEventValueChanged];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:slider];
    [cell.contentView addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [slider.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [slider.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [label.leadingAnchor constraintEqualToAnchor:slider.trailingAnchor constant:12],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [label.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
    ]];
    return cell;
}

- (void)sliderChanged:(UISlider *)slider {
    double step = [slider.accessibilityHint doubleValue];
    double value = round(slider.value / step) * step;
    slider.value = value;
    [self setValue:@(value) forKey:slider.accessibilityIdentifier];
    [_table reloadData];
}

- (UITableViewCell *)tableView:(UITableView *)t
         cellForRowAtIndexPath:(NSIndexPath *)ip {
    switch (ip.section) {
        case 0:
            return [self switchCell:@"启用自救神器" key:kZJEnabledKey default:YES];
        case 1:
            return [self segmentCell:@[@"同时按住", @"连按次数"]
                                 key:kZJModeKey default:0];
        case 2:
            if (ip.row == 0)
                return [self switchCell:@"锁屏键" key:kZJHoldLockKey default:NO];
            if (ip.row == 1)
                return [self switchCell:@"音量加" key:kZJHoldUpKey default:YES];
            return [self switchCell:@"音量减" key:kZJHoldDownKey default:YES];
        case 3:
            return [self sliderCell:kZJSecondsKey min:1 max:10 step:0.5
                            default:5 format:@"%.1f 秒"];
        default:
            if (ip.row == 0)
                return [self segmentCell:@[@"锁屏键", @"音量加", @"音量减"]
                                     key:kZJRepeatKeyKey default:0];
            return [self sliderCell:kZJRepeatCountKey min:2 max:10 step:1
                            default:5 format:@"%.0f 次"];
    }
}

- (CGFloat)tableView:(UITableView *)t heightForRowAtIndexPath:(NSIndexPath *)ip {
    return 48;
}

@end
