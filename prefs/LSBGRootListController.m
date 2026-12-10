// LSBGRootListController.m — 鹏鸿动态壁纸设置
#import "LSBGCommon.h"
#import "LSBGPickerController.h"
#import <math.h>

static NSArray *LSBGSceneLocations(void) {
    return @[LSBG_LOC_MSG, LSBG_LOC_OPT, LSBG_LOC_CLR,
             LSBG_LOC_LOCK, LSBG_LOC_HOME, LSBG_LOC_CC];
}

static NSArray *LSBGSceneTitles(void) {
    return @[@"消息背景", @"选项背景", @"清除背景",
             @"锁屏背景", @"主屏幕背景", @"控制中心背景"];
}

static UIColor *LSBGSageColor(void) {
    return [UIColor colorWithRed:0.48 green:0.63 blue:0.53 alpha:1.0];
}

static UIColor *LSBGBlueGrayColor(void) {
    return [UIColor colorWithRed:0.49 green:0.56 blue:0.63 alpha:1.0];
}

@interface LSBGRootListController : LSBGBaseListController
@property (nonatomic, strong) NSMutableDictionary *footerLabels;
@end

@implementation LSBGRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        LSBGMigrateIfNeeded();
        NSMutableArray *specifiers = [NSMutableArray array];

        [specifiers addObject:[self lsbgGroup:@"总开关" footer:nil]];
        [specifiers addObject:[self lsbgSwitch:@"启用全部背景"
                                            key:LSBG_KEY_MASTER_ENABLED
                                  defaultValue:@YES]];
        [specifiers addObject:[self lsbgLink:@"运行诊断"
                                  detailClass:@"LSBGDiagnosticController"]];
        [specifiers addObject:[self lsbgButton:@"管理全部素材"
                                        action:@selector(lsbgOpenMaterials:)]];

        NSArray *locations = LSBGSceneLocations();
        NSArray *titles = LSBGSceneTitles();
        for (NSUInteger i = 0; i < locations.count; i++) {
            NSString *loc = locations[i];
            NSString *prefix = loc;
            [specifiers addObject:[self lsbgGroup:titles[i] footer:nil]];
            [specifiers addObject:[self lsbgMasterAware:
                [self lsbgSwitch:@"启用此背景"
                             key:LSBGLocationKey(prefix, @"Enabled")
                   defaultValue:@NO]]];
            [specifiers addObject:[self lsbgMasterAware:
                [self lsbgButton:@"视频素材库"
                           action:[self pickerActionForLocation:loc]]]];
            [specifiers addObject:[self lsbgMasterAware:
                [self lsbgSwitch:@"播放声音"
                             key:LSBGLocationKey(prefix, @"Sound")
                   defaultValue:@NO]]];
            [specifiers addObject:[self lsbgMasterAware:
                [self lsbgSlider:@"音量"
                             key:LSBGLocationVolumeKey(prefix)
                            min:0.0f max:1.0f def:0.5f]]];
        }
        _specifiers = specifiers;
    }
    return _specifiers;
}

- (SEL)pickerActionForLocation:(NSString *)loc {
    if ([loc isEqualToString:LSBG_LOC_MSG]) return @selector(lsbgPickMsg:);
    if ([loc isEqualToString:LSBG_LOC_OPT]) return @selector(lsbgPickOpt:);
    if ([loc isEqualToString:LSBG_LOC_CLR]) return @selector(lsbgPickClr:);
    if ([loc isEqualToString:LSBG_LOC_LOCK]) return @selector(lsbgPickLock:);
    if ([loc isEqualToString:LSBG_LOC_HOME]) return @selector(lsbgPickHome:);
    return @selector(lsbgPickCC:);
}

- (UIView *)navigationTitleView {
    UILabel *title = [[UILabel alloc] init];
    title.text = @"鹏鸿动态壁纸";
    title.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
    title.textColor = [UIColor labelColor];
    title.textAlignment = NSTextAlignmentCenter;

    UILabel *subtitle = [[UILabel alloc] init];
    subtitle.text = @"总开关";
    subtitle.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightRegular];
    subtitle.textColor = [UIColor secondaryLabelColor];
    subtitle.textAlignment = NSTextAlignmentCenter;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, subtitle]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.distribution = UIStackViewDistributionFill;
    stack.spacing = 0.0;
    [stack sizeToFit];
    stack.isAccessibilityElement = YES;
    stack.accessibilityLabel = @"鹏鸿动态壁纸，总开关";
    return stack;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"鹏鸿动态壁纸";
    self.navigationItem.titleView = [self navigationTitleView];
    self.view.tintColor = LSBGSageColor();
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.footerLabels = [NSMutableDictionary dictionary];
    if ([self.view isKindOfClass:[UITableView class]]) {
        ((UITableView *)self.view).backgroundColor = [UIColor systemGroupedBackgroundColor];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _specifiers = nil;
    [self.footerLabels removeAllObjects];
    [self reloadSpecifiers];
}

#pragma mark - Grouped scene footers: selected filename and live volume percent

- (NSString *)footerTextForLocation:(NSString *)loc volume:(NSNumber *)volume {
    NSString *path = LSBGLocationCurrentPath(loc);
    NSString *filename = path.lastPathComponent;
    if (![filename isKindOfClass:[NSString class]] || !filename.length) filename = @"未选择素材";
    float v = volume ? [volume floatValue] : LSBGLocationVolume(loc);
    NSInteger percent = (NSInteger)lrintf(fminf(1.0f, fmaxf(0.0f, v)) * 100.0f);
    return [NSString stringWithFormat:@"当前素材：%@  ·  音量 %ld%%", filename, (long)percent];
}

- (NSInteger)sceneIndexForSection:(NSInteger)section {
    NSInteger index = section - 1; // 第 0 组为总开关与工具
    return (index >= 0 && index < (NSInteger)LSBGSceneLocations().count) ? index : NSNotFound;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    NSInteger index = [self sceneIndexForSection:section];
    if (index == NSNotFound) return [super tableView:tableView heightForFooterInSection:section];
    NSString *loc = LSBGSceneLocations()[index];
    NSString *text = [self footerTextForLocation:loc volume:nil];
    UILabel *label = self.footerLabels[loc];
    UIFont *font = label.font ?: [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    CGFloat width = MAX(1.0, tableView.bounds.size.width - 36.0);
    CGRect bounds = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
                                      options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                   attributes:@{NSFontAttributeName: font}
                                      context:nil];
    return MAX(28.0, ceil(bounds.size.height) + 12.0);
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    NSInteger index = [self sceneIndexForSection:section];
    if (index == NSNotFound) return [super tableView:tableView viewForFooterInSection:section];
    NSString *loc = LSBGSceneLocations()[index];
    CGFloat height = [self tableView:tableView heightForFooterInSection:section];
    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tableView.bounds.size.width, height)];
    footer.backgroundColor = [UIColor clearColor];
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(18.0, 3.0,
        MAX(0.0, tableView.bounds.size.width - 36.0), MAX(0.0, height - 6.0))];
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 0;
    label.text = [self footerTextForLocation:loc volume:nil];
    [footer addSubview:label];
    self.footerLabels[loc] = label;
    return footer;
}

- (void)refreshFooterForLocation:(NSString *)loc volume:(NSNumber *)volume {
    UILabel *label = self.footerLabels[loc];
    if (label) label.text = [self footerTextForLocation:loc volume:volume];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    for (UIView *view in cell.contentView.subviews) {
        if (![view isKindOfClass:[UISwitch class]]) continue;
        UISwitch *toggle = (UISwitch *)view;
        toggle.onTintColor = LSBGSageColor();
        toggle.thumbTintColor = [UIColor whiteColor];
        toggle.tintColor = LSBGBlueGrayColor();
        toggle.backgroundColor = LSBGBlueGrayColor();
        toggle.layer.cornerRadius = CGRectGetHeight(toggle.bounds) / 2.0;
        toggle.clipsToBounds = YES;
    }
}

#pragma mark - Master switch state

- (PSSpecifier *)lsbgMasterAware:(PSSpecifier *)specifier {
    id value = LSBGGetPref(LSBG_KEY_MASTER_ENABLED);
    BOOL enabled = value ? [value boolValue] : YES;
    if (!enabled) [specifier setProperty:@NO forKey:@"enabled"];
    return specifier;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    @try {
        NSString *key = [specifier propertyForKey:@"key"];
        if (![key isKindOfClass:[NSString class]]) return;
        if ([key isEqualToString:LSBG_KEY_MASTER_ENABLED]) {
            [[self class] lsbgNotifyChanged];
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self) return;
                self->_specifiers = nil;
                [self reloadSpecifiers];
            });
            return;
        }
        for (NSString *loc in LSBGSceneLocations()) {
            if ([key isEqualToString:LSBGLocationVolumeKey(loc)]) {
                [self refreshFooterForLocation:loc
                                        volume:@(fminf(1.0f, fmaxf(0.0f, [value floatValue])))];
                break;
            }
        }
    } @catch (NSException *exception) {}
}

#pragma mark - Scene picker actions

- (void)lsbgPickMsg:(id)sender  { [self lsbgOpenPicker:LSBG_LOC_MSG]; }
- (void)lsbgPickOpt:(id)sender  { [self lsbgOpenPicker:LSBG_LOC_OPT]; }
- (void)lsbgPickClr:(id)sender  { [self lsbgOpenPicker:LSBG_LOC_CLR]; }
- (void)lsbgPickLock:(id)sender { [self lsbgOpenPicker:LSBG_LOC_LOCK]; }
- (void)lsbgPickHome:(id)sender { [self lsbgOpenPicker:LSBG_LOC_HOME]; }
- (void)lsbgPickCC:(id)sender   { [self lsbgOpenPicker:LSBG_LOC_CC]; }

- (void)lsbgOpenPicker:(NSString *)loc {
    @try {
        Class pickerClass = NSClassFromString(@"LSBGPickerController");
        LSBGPickerController *picker = pickerClass ? [[pickerClass alloc] initWithLocation:loc] : nil;
        if (!picker) {
            [self lsbgAlert:@"打不开" msg:@"素材选择页创建失败。"];
            return;
        }
        if (self.navigationController) {
            [self.navigationController pushViewController:picker animated:YES];
        } else {
            UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:picker];
            [self presentViewController:navigation animated:YES completion:nil];
        }
    } @catch (NSException *exception) {
        [self lsbgAlert:@"打不开" msg:exception.reason ?: @"未知错误"];
    }
}

- (void)lsbgOpenMaterials:(id)sender {
    @try {
        Class materialsClass = NSClassFromString(@"LSBGMaterialsController");
        UIViewController *materials = materialsClass ? [[materialsClass alloc] init] : nil;
        if (!materials) {
            [self lsbgAlert:@"打不开" msg:@"素材库页面创建失败。"];
            return;
        }
        if (self.navigationController) {
            [self.navigationController pushViewController:materials animated:YES];
        } else {
            UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:materials];
            [self presentViewController:navigation animated:YES completion:nil];
        }
    } @catch (NSException *exception) {
        [self lsbgAlert:@"打不开" msg:exception.reason ?: @"未知错误"];
    }
}

@end
